//! Full-text search: streamed per page from the render thread (spec 2.6).

use super::{Msg, Reader};
use folio_core::geometry::PageGeometry;
use folio_render::{Job, Match, Priority, SearchQuery};
use gtk::prelude::*;
use std::collections::{BTreeMap, HashMap};
use std::rc::Rc;
use std::time::Instant;

#[derive(Default)]
pub struct SearchState {
    pub sid: u64,
    pub by_page: BTreeMap<usize, Vec<Match>>,
    pub geoms: HashMap<usize, PageGeometry>,
    pub scanned: usize,
    pub total: usize,
    pub current: Option<(usize, usize)>,
    pub started: Option<Instant>,
}

impl SearchState {
    pub fn count(&self) -> usize {
        self.by_page.values().map(|v| v.len()).sum()
    }
    fn flat(&self) -> Vec<(usize, usize)> {
        self.by_page
            .iter()
            .flat_map(|(&p, v)| (0..v.len()).map(move |i| (p, i)))
            .collect()
    }
}

pub fn connect(r: &Rc<Reader>) {
    let w = Rc::downgrade(r);
    r.search_entry.connect_search_changed(move |e| {
        if let Some(r) = w.upgrade() {
            r.start_search(e.text().as_str());
        }
    });
    let w = Rc::downgrade(r);
    r.search_entry.connect_activate(move |_| {
        if let Some(r) = w.upgrade() {
            r.search_step(1);
        }
    });
    // Shift+Return → previous
    let keys = gtk::EventControllerKey::new();
    let w = Rc::downgrade(r);
    keys.connect_key_pressed(move |_, k, _, m| {
        if (k == gtk::gdk::Key::Return || k == gtk::gdk::Key::KP_Enter)
            && m.contains(gtk::gdk::ModifierType::SHIFT_MASK)
        {
            if let Some(r) = w.upgrade() {
                r.search_step(-1);
            }
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    r.search_entry.add_controller(keys);
    let w = Rc::downgrade(r);
    r.search_bar.connect_search_mode_enabled_notify(move |b| {
        if let Some(r) = w.upgrade() {
            if b.is_search_mode() {
                r.split.set_show_sidebar(true);
                r.sidebar.stack.set_visible_child_name("search");
            } else {
                r.canvas.grab_focus();
            }
        }
    });
}

impl Reader {
    pub fn search_reset(&self) {
        let has_text = self
            .state
            .borrow()
            .doc
            .as_ref()
            .map(|d| d.has_text)
            .unwrap_or(true);
        self.sidebar.search_notice.set_visible(!has_text);
        self.sidebar
            .search_notice
            .set_label("This is a scanned book with no searchable text");
        self.search_status.set_label("");
        self.search_entry.set_text("");
    }

    pub fn start_search(&self, q: &str) {
        let ctx = self.ctx();
        ctx.render.cancel_priority(Priority::Search);
        while let Some(c) = self.sidebar.search_list.first_child() {
            self.sidebar.search_list.remove(&c);
        }
        let (sid, handle, n, cur, session) = {
            let mut st = self.state.borrow_mut();
            let Some(d) = &st.doc else { return };
            let (h, n) = (d.handle, d.page_count);
            st.search.sid += 1;
            let sid = st.search.sid;
            st.search = super::search::SearchState {
                sid,
                total: n,
                started: Some(Instant::now()),
                ..Default::default()
            };
            (sid, h, n, st.current, st.session)
        };
        self.canvas.queue_draw();
        if q.trim().is_empty() {
            self.search_status.set_label("");
            return;
        }
        let query = SearchQuery {
            text: q.to_string(),
            match_case: false,
            whole_word: false,
        };
        // One job per page, nearest-to-current first; visible renders always take precedence.
        for p in 0..n {
            let tx = self.tx.clone();
            let query = query.clone();
            let dist = ((p + n - cur) % n) as u32;
            ctx.render.submit(
                Job::new(Priority::Search, move |b| {
                    let matches = b.search_page(handle, p, &query);
                    let geometry = if matches.is_empty() {
                        PageGeometry::default()
                    } else {
                        b.page_geometry(handle, p)
                    };
                    let _ = tx.send_blocking(Msg::SearchHits {
                        session,
                        sid,
                        page: p,
                        matches,
                        geometry,
                    });
                })
                .distance(dist),
            );
        }
        self.search_status
            .set_label(&format!("Searching… 0 / {n} pages scanned"));
    }

    pub fn on_search_hits(
        &self,
        sid: u64,
        page: usize,
        matches: Vec<Match>,
        geometry: PageGeometry,
    ) {
        let (first, done, label) = {
            let mut st = self.state.borrow_mut();
            if st.search.sid != sid {
                return;
            }
            st.search.scanned += 1;
            let first = !matches.is_empty() && st.search.count() == 0;
            if !matches.is_empty() {
                st.search.geoms.insert(page, geometry);
                st.search.by_page.insert(page, matches);
            }
            if first {
                if let Some(t) = st.search.started {
                    crate::perf::log("search_first_result", t);
                }
            }
            let done = st.search.scanned >= st.search.total;
            (
                first,
                done,
                st.doc.as_ref().map(|d| d.label(page)).unwrap_or_default(),
            )
        };
        // Insert rows for this page in page order.
        let st = self.state.borrow();
        if let Some(ms) = st.search.by_page.get(&page) {
            let before: usize = st.search.by_page.range(..page).map(|(_, v)| v.len()).sum();
            for (i, m) in ms.iter().enumerate() {
                let markup = format!(
                    "{}<b>{}</b>{}",
                    glib::markup_escape_text(m.snippet.0.trim_start()),
                    glib::markup_escape_text(&m.snippet.1),
                    glib::markup_escape_text(m.snippet.2.trim_end())
                );
                let lbl = gtk::Label::builder()
                    .use_markup(true)
                    .label(&markup)
                    .wrap(true)
                    .xalign(0.0)
                    .lines(3)
                    .ellipsize(gtk::pango::EllipsizeMode::End)
                    .build();
                let vb = gtk::Box::new(gtk::Orientation::Vertical, 2);
                vb.append(
                    &gtk::Label::builder()
                        .label(format!("Page {label}"))
                        .xalign(0.0)
                        .css_classes(["caption", "dim-label"])
                        .build(),
                );
                vb.append(&lbl);
                vb.set_margin_top(4);
                vb.set_margin_bottom(4);
                self.sidebar.search_list.insert(
                    &gtk::ListBoxRow::builder().child(&vb).build(),
                    (before + i) as i32,
                );
            }
        }
        drop(st);
        if first {
            self.search_step(1);
        }
        self.update_search_status(done);
        self.canvas.queue_draw();
    }

    fn update_search_status(&self, done: bool) {
        let st = self.state.borrow();
        let n = st.search.count();
        let text = if !done && st.search.current.is_none() {
            format!(
                "Searching… {} / {} pages scanned",
                st.search.scanned, st.search.total
            )
        } else if n == 0 {
            if done {
                "No results".into()
            } else {
                format!(
                    "Searching… {} / {} pages scanned",
                    st.search.scanned, st.search.total
                )
            }
        } else {
            let flat = st.search.flat();
            let idx = st
                .search
                .current
                .and_then(|c| flat.iter().position(|&x| x == c))
                .map(|i| i + 1)
                .unwrap_or(0);
            if done {
                format!("{idx} of {n}")
            } else {
                format!(
                    "{idx} of {n}+ ({} / {})",
                    st.search.scanned, st.search.total
                )
            }
        };
        self.search_status.set_label(&text);
    }

    /// Next/previous result with wrap-around.
    pub fn search_step(&self, dir: i32) {
        let target = {
            let st = self.state.borrow();
            let flat = st.search.flat();
            if flat.is_empty() {
                return;
            }
            let i = match st
                .search
                .current
                .and_then(|c| flat.iter().position(|&x| x == c))
            {
                Some(i) => (i as i64 + dir as i64).rem_euclid(flat.len() as i64) as usize,
                None => {
                    let cur = st.current;
                    flat.iter().position(|&(p, _)| p >= cur).unwrap_or(0)
                }
            };
            flat[i]
        };
        self.jump_to_result(target);
    }

    pub fn search_activate_row(&self, row: usize) {
        let t = self.state.borrow().search.flat().get(row).copied();
        if let Some(t) = t {
            self.jump_to_result(t);
        }
    }

    fn jump_to_result(&self, (p, i): (usize, usize)) {
        let y = {
            let mut st = self.state.borrow_mut();
            st.search.current = Some((p, i));
            st.search
                .by_page
                .get(&p)
                .and_then(|v| v.get(i))
                .and_then(|m| m.rects.first())
                .map(|r| r.top)
        };
        self.go_to(p, y, true);
        // Scroll result into view: go_to positions at the result's top.
        let flat_idx = self
            .state
            .borrow()
            .search
            .flat()
            .iter()
            .position(|&x| x == (p, i));
        if let Some(row) = flat_idx.and_then(|k| self.sidebar.search_list.row_at_index(k as i32)) {
            self.sidebar.search_list.select_row(Some(&row));
        }
        let done = {
            let st = self.state.borrow();
            st.search.scanned >= st.search.total
        };
        self.update_search_status(done);
        self.canvas.queue_draw();
    }
}
