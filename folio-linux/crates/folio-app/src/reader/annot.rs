//! Highlights and notes (spec 2.7): drawing, popover menus, keyboard
//! actions, the note editor, note tooltips and the sidebar list.

use super::layout::Rect;
use super::{Reader, State};
use adw::prelude::*;
use folio_core::geometry::PdfRect;
use folio_core::models::{Highlight, HighlightColor, Note, Quad};
use gtk::graphene;
use std::collections::HashMap;
use std::rc::Rc;

/// Bounding PDF rect of one quad ([TL, TR, BL, BR] points, spec 3.4).
pub fn quad_rect(q: &Quad) -> PdfRect {
    let xs = [q[0], q[2], q[4], q[6]];
    let ys = [q[1], q[3], q[5], q[7]];
    PdfRect {
        left: xs.iter().cloned().fold(f64::MAX, f64::min),
        right: xs.iter().cloned().fold(f64::MIN, f64::max),
        bottom: ys.iter().cloned().fold(f64::MAX, f64::min),
        top: ys.iter().cloned().fold(f64::MIN, f64::max),
    }
}

pub fn color_name(c: HighlightColor) -> &'static str {
    match c {
        HighlightColor::Yellow => "Yellow",
        HighlightColor::Green => "Green",
        HighlightColor::Blue => "Blue",
        HighlightColor::Pink => "Pink",
        HighlightColor::Purple => "Purple",
    }
}

fn rgba(c: HighlightColor, a: f32) -> gtk::gdk::RGBA {
    let (r, g, b) = c.rgb();
    gtk::gdk::RGBA::new(r as f32 / 255.0, g as f32 / 255.0, b as f32 / 255.0, a)
}

/// Fill color for a highlight (spec 2.7).
///
/// Light: Multiply at α 0.40. GSK's GL renderer (GTK 4.14) applies the top
/// layer's alpha twice in Multiply blends, so the fill is pre-mixed with white
/// and drawn opaque: `dst · (1 − α + α·c)` is exactly Multiply at α for any
/// backdrop, in every renderer (D27). Dark: Normal blend at α 0.35.
pub(super) fn fill_color(c: HighlightColor, dark: bool) -> gtk::gdk::RGBA {
    if dark {
        return rgba(c, 0.35);
    }
    let (r, g, b) = c.rgb();
    let mix = |v: u8| (1.0 - 0.40) + 0.40 * (v as f32 / 255.0);
    gtk::gdk::RGBA::new(mix(r), mix(g), mix(b), 1.0)
}

/// Continuation run with the new highlight's id (e.g. open the note editor).
pub type AfterHighlight = Box<dyn FnOnce(&Rc<Reader>, String)>;

fn grect(r: &Rect) -> graphene::Rect {
    graphene::Rect::new(r.x as f32, r.y as f32, r.w as f32, r.h as f32)
}

/// A round color button ("dot") for menus and filters.
pub fn color_dot(c: HighlightColor, size: i32) -> gtk::Button {
    let b = gtk::Button::builder()
        .width_request(size)
        .height_request(size)
        .valign(gtk::Align::Center)
        .halign(gtk::Align::Center)
        .tooltip_text(color_name(c))
        .css_classes(["folio-dot", &format!("folio-dot-{}", c.as_str())])
        .build();
    b.update_property(&[gtk::accessible::Property::Label(&format!(
        "Highlight {}",
        color_name(c).to_lowercase()
    ))]);
    b
}

/// Highlight state for the open book.
#[derive(Default)]
pub struct Annots {
    pub highlights: Vec<Highlight>,
    pub notes: HashMap<String, Note>,
    /// Highlight selected by a click (menu open / Delete key target).
    pub active: Option<String>,
    /// Sidebar color filter (None = all).
    pub filter: Option<HighlightColor>,
}

impl Annots {
    pub fn note(&self, highlight_id: &str) -> Option<&Note> {
        self.notes
            .get(highlight_id)
            .filter(|n| n.deleted_at.is_none() && !n.body.trim().is_empty())
    }
    pub fn get(&self, id: &str) -> Option<&Highlight> {
        self.highlights.iter().find(|h| h.id == id)
    }
    pub fn on_page(&self, p: usize) -> impl Iterator<Item = &Highlight> {
        self.highlights
            .iter()
            .filter(move |h| h.page_index as usize == p)
    }
}

impl Reader {
    // ------------------------------------------------------------------ data

    /// Reload highlights + notes for the open book from the database.
    pub fn reload_annotations(self: &Rc<Self>) {
        let Some(book) = self.state.borrow().book.as_ref().map(|b| b.id.clone()) else {
            return;
        };
        let r = self.clone();
        glib::spawn_future_local(async move {
            let b2 = book.clone();
            let (hl, notes) = r
                .ctx()
                .db
                .call(move |l| {
                    (
                        l.highlights(&b2, false).unwrap_or_default(),
                        l.notes(&b2).unwrap_or_default(),
                    )
                })
                .await;
            r.set_annotations(&book, hl, notes);
        });
    }

    pub fn set_annotations(&self, book: &str, mut hl: Vec<Highlight>, notes: Vec<Note>) {
        {
            let mut st = self.state.borrow_mut();
            if st.book.as_ref().map(|b| b.id.as_str()) != Some(book) {
                return;
            }
            hl.sort_by(|a, b| {
                a.page_index.cmp(&b.page_index).then(
                    folio_core::quads::first_quad_top(&b.quads)
                        .partial_cmp(&folio_core::quads::first_quad_top(&a.quads))
                        .unwrap_or(std::cmp::Ordering::Equal),
                )
            });
            st.annots.notes = notes
                .into_iter()
                .filter(|n| n.deleted_at.is_none())
                .map(|n| (n.highlight_id.clone(), n))
                .collect();
            if let Some(a) = st.annots.active.clone() {
                if !hl.iter().any(|h| h.id == a) {
                    st.annots.active = None;
                }
            }
            st.annots.highlights = hl;
        }
        self.request_highlight_text();
        self.sidebar_highlights();
        self.canvas.queue_draw();
    }

    /// Highlights need page geometry to be drawn: fetch text for visible pages that have any.
    pub fn request_highlight_text(&self) {
        let pages: Vec<usize> = {
            let st = self.state.borrow();
            let view = self.view_rect();
            st.layout
                .visible_pages(&view)
                .into_iter()
                .filter(|&p| st.annots.on_page(p).next().is_some() && !st.texts.contains_key(&p))
                .collect()
        };
        for p in pages {
            self.ensure_text(p);
        }
    }

    fn book_id(&self) -> Option<String> {
        self.state.borrow().book.as_ref().map(|b| b.id.clone())
    }

    /// Create a highlight from the current selection (default color if None).
    /// Returns via callback the new highlight id (for "add note").
    pub fn highlight_selection(
        self: &Rc<Self>,
        color: Option<HighlightColor>,
        then: Option<AfterHighlight>,
    ) {
        let (page, quads, text) = {
            let st = self.state.borrow();
            let Some(sel) = &st.selection else { return };
            let (Some((a, b)), Some(t)) = (sel.range, st.texts.get(&sel.page)) else {
                return;
            };
            let (quads, text) = folio_core::quads::selection(&t.chars[a..=b]);
            if quads.is_empty() || text.trim().is_empty() {
                return;
            }
            (sel.page, quads, text)
        };
        let Some(book) = self.book_id() else { return };
        let ctx = self.ctx();
        if ctx.db.read_only {
            ctx.toast("Library is read-only");
            return;
        }
        let color = color.unwrap_or_else(|| {
            HighlightColor::parse(&ctx.settings.borrow().default_highlight_color)
                .unwrap_or(HighlightColor::Yellow)
        });
        self.state.borrow_mut().selection = None;
        self.hide_annot_popover();
        let r = self.clone();
        glib::spawn_future_local(async move {
            let b2 = book.clone();
            let res = r
                .ctx()
                .db
                .call(move |l| {
                    let h = l.add_highlight(&b2, page, quads, &text, color);
                    (
                        h.map(|h| h.id).map_err(|e| e.to_string()),
                        l.highlights(&b2, false).unwrap_or_default(),
                        l.notes(&b2).unwrap_or_default(),
                    )
                })
                .await;
            let (id, hl, notes) = res;
            r.set_annotations(&book, hl, notes);
            match id {
                Ok(id) => {
                    if let Some(f) = then {
                        f(&r, id);
                    }
                }
                Err(e) => r.ctx().error_dialog("Could not save highlight", &e),
            }
        });
    }

    pub fn set_highlight_color(self: &Rc<Self>, id: &str, color: HighlightColor) {
        let Some(book) = self.book_id() else { return };
        let id = id.to_string();
        self.db_then_reload(book, move |l| l.set_highlight_color(&id, color));
    }

    pub fn delete_highlight(self: &Rc<Self>, id: &str) {
        let Some(book) = self.book_id() else { return };
        let id = id.to_string();
        if self.state.borrow().annots.active.as_deref() == Some(id.as_str()) {
            self.state.borrow_mut().annots.active = None;
        }
        self.hide_annot_popover();
        self.db_then_reload(book, move |l| l.delete_highlight(&id));
        self.ctx().toast("Highlight deleted");
    }

    fn db_then_reload(
        self: &Rc<Self>,
        book: String,
        f: impl FnOnce(&mut folio_core::db::Library) -> rusqlite::Result<()> + Send + 'static,
    ) {
        let ctx = self.ctx();
        if ctx.db.read_only {
            ctx.toast("Library is read-only");
            return;
        }
        let r = self.clone();
        glib::spawn_future_local(async move {
            let b2 = book.clone();
            let (res, hl, notes) = r
                .ctx()
                .db
                .call(move |l| {
                    let res = f(l).map_err(|e| e.to_string());
                    (
                        res,
                        l.highlights(&b2, false).unwrap_or_default(),
                        l.notes(&b2).unwrap_or_default(),
                    )
                })
                .await;
            if let Err(e) = res {
                r.ctx().error_dialog("Could not save", &e);
            }
            r.set_annotations(&book, hl, notes);
        });
    }

    // ------------------------------------------------------------------ hit testing

    /// Highlight under a document point (topmost = last drawn).
    pub fn highlight_at(&self, x: f64, y: f64) -> Option<String> {
        let st = self.state.borrow();
        let p = st.layout.page_at(x, y)?;
        let r = st.layout.rects.get(p).copied().flatten()?;
        st.annots
            .on_page(p)
            .filter(|h| {
                h.quads.iter().any(|q| {
                    self.pdf_to_doc(&st, p, &r, &quad_rect(q))
                        .is_some_and(|d| x >= d.x && x <= d.x + d.w && y >= d.y && y <= d.y + d.h)
                }) || self.note_marker_rect(&st, h, &r).is_some_and(|d| {
                    // Small target: accept a 4 px margin around the marker.
                    x >= d.x - 4.0 && x <= d.x + d.w + 4.0 && y >= d.y - 4.0 && y <= d.y + d.h + 4.0
                })
            })
            .last()
            .map(|h| h.id.clone())
    }

    /// Note marker in the page's right margin, level with the first quad.
    fn note_marker_rect(&self, st: &State, h: &Highlight, page: &Rect) -> Option<Rect> {
        st.annots.note(&h.id)?;
        let q = h.quads.first()?;
        let d = self.pdf_to_doc(st, h.page_index as usize, page, &quad_rect(q))?;
        Some(Rect {
            x: page.x + page.w - 22.0,
            y: d.y,
            w: 14.0,
            h: 12.0,
        })
    }

    // ------------------------------------------------------------------ drawing

    pub fn page_has_light_highlights(&self, st: &State, p: usize, dark: bool) -> bool {
        !dark && st.annots.on_page(p).next().is_some()
    }

    /// Highlight fills. In light/sepia themes this is drawn as the top child of
    /// a Multiply blend node over the page (spec 2.7: multiply, alpha 0.40);
    /// in the dark theme it is drawn normally at alpha 0.35.
    pub fn draw_highlight_fills(
        &self,
        s: &gtk::Snapshot,
        st: &State,
        p: usize,
        r: &Rect,
        dark: bool,
    ) {
        for h in st.annots.on_page(p) {
            let col = fill_color(h.color, dark);
            for q in &h.quads {
                if let Some(d) = self.pdf_to_doc(st, p, r, &quad_rect(q)) {
                    s.append_color(&col, &grect(&d));
                }
            }
        }
    }

    /// Outline of the active highlight and note markers (drawn normally, on top).
    pub fn draw_highlight_marks(&self, s: &gtk::Snapshot, st: &State, p: usize, r: &Rect) {
        let accent = gtk::gdk::RGBA::new(0.21, 0.52, 0.89, 1.0);
        for h in st.annots.on_page(p) {
            if st.annots.active.as_deref() == Some(h.id.as_str()) {
                for q in &h.quads {
                    if let Some(d) = self.pdf_to_doc(st, p, r, &quad_rect(q)) {
                        let rr = gtk::gsk::RoundedRect::from_rect(grect(&d), 1.0);
                        s.append_border(&rr, &[1.5; 4], &[accent; 4]);
                    }
                }
            }
            if let Some(m) = self.note_marker_rect(st, h, r) {
                let rr = gtk::gsk::RoundedRect::from_rect(grect(&m), 2.0);
                s.push_rounded_clip(&rr);
                s.append_color(&rgba(h.color, 1.0), &grect(&m));
                s.pop();
                let dark_edge = gtk::gdk::RGBA::new(0.0, 0.0, 0.0, 0.45);
                s.append_border(&rr, &[1.0; 4], &[dark_edge; 4]);
                // three "text lines" inside the marker
                for i in 0..3 {
                    let line = Rect {
                        x: m.x + 3.0,
                        y: m.y + 3.0 + i as f64 * 2.5,
                        w: m.w - 6.0,
                        h: 1.0,
                    };
                    s.append_color(&gtk::gdk::RGBA::new(0.0, 0.0, 0.0, 0.55), &grect(&line));
                }
            }
        }
    }

    /// Tooltip text for a document point: the note of a highlight (preview).
    pub fn note_tooltip(&self, x: f64, y: f64) -> Option<String> {
        let id = self.highlight_at(x, y)?;
        let st = self.state.borrow();
        let n = st.annots.note(&id)?;
        let mut t: String = n.body.chars().take(400).collect();
        if n.body.chars().count() > 400 {
            t.push('…');
        }
        Some(t)
    }

    // ------------------------------------------------------------------ popovers

    pub fn hide_annot_popover(&self) {
        self.annot_popover.popdown();
    }

    fn show_popover_at(&self, content: &gtk::Widget, x: f64, y: f64) {
        let p = &self.annot_popover;
        p.set_child(Some(content));
        p.set_pointing_to(Some(&gtk::gdk::Rectangle::new(
            x.round() as i32,
            y.round() as i32,
            1,
            1,
        )));
        p.popup();
        // The canvas is not re-allocated by popup(), so lay the popover out now.
        p.present();
        let p2 = p.clone();
        glib::timeout_add_local_once(std::time::Duration::from_millis(500), move || {
            tracing::debug!(
                visible = p2.is_visible(),
                mapped = p2.is_mapped(),
                w = p2.width(),
                h = p2.height(),
                "popover later"
            );
        });
    }

    /// Floating menu after a text selection: 5 colors, Copy, Add Note.
    pub fn show_selection_menu(self: &Rc<Self>, x: f64, y: f64) {
        let bx = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        for c in HighlightColor::ALL {
            let b = color_dot(c, 22);
            let w = Rc::downgrade(self);
            b.connect_clicked(move |_| {
                if let Some(r) = w.upgrade() {
                    r.highlight_selection(Some(c), None);
                }
            });
            bx.append(&b);
        }
        bx.append(&gtk::Separator::new(gtk::Orientation::Vertical));
        let copy = gtk::Button::builder()
            .label("Copy")
            .css_classes(["flat"])
            .tooltip_text("Copy (Ctrl+C)")
            .build();
        let w = Rc::downgrade(self);
        copy.connect_clicked(move |_| {
            if let Some(r) = w.upgrade() {
                if let Some(t) = r.selected_text() {
                    r.ctx().window.clipboard().set_text(&t);
                }
                r.hide_annot_popover();
            }
        });
        let note = gtk::Button::builder()
            .label("Add Note")
            .css_classes(["flat"])
            .tooltip_text("Add Note (Ctrl+Shift+N)")
            .build();
        let w = Rc::downgrade(self);
        note.connect_clicked(move |_| {
            if let Some(r) = w.upgrade() {
                r.add_note_to_selection();
            }
        });
        bx.append(&copy);
        bx.append(&note);
        self.show_popover_at(bx.upcast_ref(), x, y);
    }

    /// Menu for an existing highlight: change color, edit note, copy, delete.
    pub fn show_highlight_menu(self: &Rc<Self>, id: &str, x: f64, y: f64) {
        let Some((color, text, has_note)) = ({
            let st = self.state.borrow();
            st.annots.get(id).map(|h| {
                (
                    h.color,
                    h.selected_text.clone(),
                    st.annots.note(id).is_some(),
                )
            })
        }) else {
            return;
        };
        self.state.borrow_mut().annots.active = Some(id.to_string());
        self.canvas.queue_draw();
        let v = gtk::Box::new(gtk::Orientation::Vertical, 6);
        let dots = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        for c in HighlightColor::ALL {
            let b = color_dot(c, 22);
            if c == color {
                b.add_css_class("folio-dot-current");
            }
            let w = Rc::downgrade(self);
            let id = id.to_string();
            b.connect_clicked(move |_| {
                if let Some(r) = w.upgrade() {
                    r.set_highlight_color(&id, c);
                    r.hide_annot_popover();
                }
            });
            dots.append(&b);
        }
        v.append(&dots);
        let row = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        let mk = |label: &str, tip: &str| {
            gtk::Button::builder()
                .label(label)
                .tooltip_text(tip)
                .css_classes(["flat"])
                .build()
        };
        let note = mk(
            if has_note { "Edit Note" } else { "Add Note" },
            "Ctrl+Shift+N",
        );
        let copy = mk("Copy Text", "Copy the highlighted text");
        let del = mk("Delete", "Delete highlight (Delete)");
        del.add_css_class("error");
        let w = Rc::downgrade(self);
        let id2 = id.to_string();
        note.connect_clicked(move |_| {
            if let Some(r) = w.upgrade() {
                r.hide_annot_popover();
                r.edit_note(&id2);
            }
        });
        let w = Rc::downgrade(self);
        copy.connect_clicked(move |_| {
            if let Some(r) = w.upgrade() {
                r.ctx().window.clipboard().set_text(&text);
                r.hide_annot_popover();
                r.ctx().toast("Copied");
            }
        });
        let w = Rc::downgrade(self);
        let id3 = id.to_string();
        del.connect_clicked(move |_| {
            if let Some(r) = w.upgrade() {
                r.delete_highlight(&id3);
            }
        });
        row.append(&note);
        row.append(&copy);
        row.append(&del);
        v.append(&row);
        self.show_popover_at(v.upcast_ref(), x, y);
    }

    // ------------------------------------------------------------------ notes

    /// Ctrl+Shift+N / "Add Note": on a selection, highlight it in the default
    /// color first; on an active highlight, edit its note.
    pub fn add_note_to_selection(self: &Rc<Self>) {
        let has_sel = self
            .state
            .borrow()
            .selection
            .as_ref()
            .is_some_and(|s| s.range.is_some());
        if has_sel {
            self.highlight_selection(None, Some(Box::new(|r, id| r.edit_note(&id))));
        } else if let Some(id) = self.state.borrow().annots.active.clone() {
            self.edit_note(&id);
        }
    }

    /// Note editor (plain text, multi-line, ≤ 10,000 characters).
    pub fn edit_note(self: &Rc<Self>, id: &str) {
        let Some(book) = self.book_id() else { return };
        let (quote, body) = {
            let st = self.state.borrow();
            let Some(h) = st.annots.get(id) else { return };
            (
                h.selected_text.clone(),
                st.annots.note(id).map(|n| n.body.clone()),
            )
        };
        let existing = body.is_some();
        let buffer = gtk::TextBuffer::new(None);
        buffer.set_text(body.as_deref().unwrap_or(""));
        let view = gtk::TextView::builder()
            .buffer(&buffer)
            .wrap_mode(gtk::WrapMode::WordChar)
            .accepts_tab(false)
            .top_margin(8)
            .bottom_margin(8)
            .left_margin(8)
            .right_margin(8)
            .build();
        view.update_property(&[gtk::accessible::Property::Label("Note text")]);
        let sw = gtk::ScrolledWindow::builder()
            .child(&view)
            .min_content_height(160)
            .min_content_width(380)
            .css_classes(["card"])
            .build();
        let count = gtk::Label::builder()
            .xalign(1.0)
            .css_classes(["dim-label", "caption", "numeric"])
            .build();
        let upd = {
            let count = count.clone();
            move |b: &gtk::TextBuffer| {
                let n = b.char_count();
                count.set_label(&format!("{n} / 10000"));
                if n > 10_000 {
                    count.add_css_class("error");
                } else {
                    count.remove_css_class("error");
                }
            }
        };
        upd(&buffer);
        buffer.connect_changed(upd);
        let bx = gtk::Box::new(gtk::Orientation::Vertical, 6);
        bx.append(&sw);
        bx.append(&count);
        let mut q: String = quote.chars().take(160).collect();
        if quote.chars().count() > 160 {
            q.push('…');
        }
        let d = adw::AlertDialog::builder()
            .heading(if existing { "Edit Note" } else { "Add Note" })
            .body(format!("“{q}”"))
            .extra_child(&bx)
            .build();
        d.add_response("cancel", "Cancel");
        if existing {
            d.add_response("delete", "Delete Note");
            d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
        }
        d.add_response("save", "Save");
        d.set_response_appearance("save", adw::ResponseAppearance::Suggested);
        d.set_default_response(Some("save"));
        d.set_close_response("cancel");
        let w = Rc::downgrade(self);
        let id = id.to_string();
        d.connect_response(None, move |_, resp| {
            let Some(r) = w.upgrade() else { return };
            let body = match resp {
                "save" => buffer
                    .text(&buffer.start_iter(), &buffer.end_iter(), false)
                    .to_string(),
                "delete" => String::new(),
                _ => {
                    r.canvas.grab_focus();
                    return;
                }
            };
            let id = id.clone();
            let b2 = book.clone();
            r.db_then_reload(book.clone(), move |l| l.set_note(&id, &b2, &body));
            r.canvas.grab_focus();
        });
        d.present(Some(&self.ctx().window));
        view.grab_focus();
    }

    // ------------------------------------------------------------------ sidebar

    pub fn sidebar_highlights(&self) {
        let list = &self.sidebar.highlights_list;
        while let Some(c) = list.first_child() {
            list.remove(&c);
        }
        let st = self.state.borrow();
        let Some(d) = &st.doc else { return };
        let mut ids = Vec::new();
        for h in &st.annots.highlights {
            if st.annots.filter.is_some_and(|f| f != h.color) {
                continue;
            }
            let row = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            row.set_margin_top(6);
            row.set_margin_bottom(6);
            let bar = gtk::Box::builder()
                .width_request(4)
                .css_classes(["folio-bar", &format!("folio-dot-{}", h.color.as_str())])
                .build();
            row.append(&bar);
            let v = gtk::Box::new(gtk::Orientation::Vertical, 2);
            v.set_hexpand(true);
            v.append(
                &gtk::Label::builder()
                    .label(format!("Page {}", d.label(h.page_index as usize)))
                    .xalign(0.0)
                    .css_classes(["caption-heading", "dim-label"])
                    .build(),
            );
            v.append(
                &gtk::Label::builder()
                    .label(h.selected_text.replace('\n', " "))
                    .xalign(0.0)
                    .wrap(true)
                    .wrap_mode(gtk::pango::WrapMode::WordChar)
                    .lines(3)
                    .ellipsize(gtk::pango::EllipsizeMode::End)
                    .max_width_chars(30)
                    .build(),
            );
            if let Some(n) = st.annots.note(&h.id) {
                v.append(
                    &gtk::Label::builder()
                        .label(&n.body)
                        .xalign(0.0)
                        .wrap(true)
                        .wrap_mode(gtk::pango::WrapMode::WordChar)
                        .lines(3)
                        .ellipsize(gtk::pango::EllipsizeMode::End)
                        .max_width_chars(30)
                        .css_classes(["dim-label", "caption"])
                        .build(),
                );
            }
            row.append(&v);
            let r = gtk::ListBoxRow::builder().child(&row).build();
            r.update_property(&[gtk::accessible::Property::Label(&format!(
                "{} highlight, page {}: {}",
                color_name(h.color),
                d.label(h.page_index as usize),
                h.selected_text
            ))]);
            list.append(&r);
            ids.push(h.id.clone());
        }
        drop(st);
        *self.sidebar.highlight_ids.borrow_mut() = ids;
    }

    /// Sidebar row → jump to the highlight (pushed onto history).
    pub fn jump_to_highlight(&self, id: &str) {
        let target = {
            let st = self.state.borrow();
            st.annots.get(id).map(|h| {
                (
                    h.page_index as usize,
                    folio_core::quads::first_quad_top(&h.quads),
                )
            })
        };
        if let Some((p, top)) = target {
            self.state.borrow_mut().annots.active = Some(id.to_string());
            self.go_to(p, Some(top + 24.0), true);
            self.canvas.queue_draw();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Opaque pre-mixed fill multiplied onto white equals the spec's
    /// Multiply-at-0.40 result, e.g. yellow #FFD60A → (255, 239, 157).
    #[test]
    fn premixed_multiply_matches_spec() {
        let c = fill_color(HighlightColor::Yellow, false);
        let px = |v: f32| (v * 255.0).round() as u8;
        assert_eq!((px(c.red()), px(c.green()), px(c.blue())), (255, 239, 157));
        assert_eq!(c.alpha(), 1.0);
        let g = fill_color(HighlightColor::Green, false);
        assert_eq!((px(g.red()), px(g.green()), px(g.blue())), (172, 237, 188));
        let d = fill_color(HighlightColor::Blue, true);
        assert!((d.alpha() - 0.35).abs() < 1e-6);
    }

    #[test]
    fn quad_rect_spans_points() {
        // [TL, TR, BL, BR] flattened as x,y pairs.
        let q: Quad = [10.0, 50.0, 90.0, 50.0, 10.0, 40.0, 90.0, 40.0];
        let r = quad_rect(&q);
        assert_eq!((r.left, r.bottom, r.right, r.top), (10.0, 40.0, 90.0, 50.0));
    }
}
