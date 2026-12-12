//! Sidebar: table of contents, thumbnails, bookmarks, search results (spec 2.5 / 2.6 / 2.7).

use super::{Msg, Reader};
use adw::prelude::*;
use folio_render::{Job, OutlineItem, Priority, RenderRequest};
use std::rc::Rc;

pub const THUMB_W: f64 = 120.0;

/// (row, page, depth, path, disclosure button if the entry has children)
type OutlineRow = (
    gtk::ListBoxRow,
    usize,
    usize,
    Vec<usize>,
    Option<gtk::Button>,
);

pub struct Sidebar {
    pub widget: gtk::Box,
    pub stack: adw::ViewStack,
    pub outline_list: gtk::ListBox,
    pub outline_stack: gtk::Stack,
    pub thumbs_view: gtk::ListView,
    pub thumbs_model: gtk::StringList,
    pub thumbs_sel: gtk::SingleSelection,
    pub bookmarks_list: gtk::ListBox,
    pub highlights_list: gtk::ListBox,
    pub highlight_ids: std::cell::RefCell<Vec<String>>,
    /// Color filter toggles: index 0 = All, 1..=5 = HighlightColor::ALL.
    pub filter_buttons: Vec<gtk::ToggleButton>,
    pub search_list: gtk::ListBox,
    pub search_notice: gtk::Label,
    rows: std::cell::RefCell<Vec<OutlineRow>>,
    /// Outline paths the user collapsed (spec 2.5: expandable/collapsible tree).
    collapsed: std::cell::RefCell<std::collections::HashSet<Vec<usize>>>,
    thumb_pictures: std::cell::RefCell<std::collections::HashMap<u32, gtk::Picture>>,
}

/// Chapter for a page: the last outline entry (depth-first) whose page ≤ current.
pub fn chapter_for(items: &[OutlineItem], page: usize) -> Option<&OutlineItem> {
    let mut best = None;
    fn walk<'a>(items: &'a [OutlineItem], page: usize, best: &mut Option<&'a OutlineItem>) {
        for it in items {
            if let Some(p) = it.page {
                if p <= page {
                    *best = Some(it);
                }
            }
            walk(&it.children, page, best);
        }
    }
    walk(items, page, &mut best);
    best
}

impl Sidebar {
    pub fn new() -> Self {
        let stack = adw::ViewStack::new();
        let outline_list = gtk::ListBox::builder()
            .css_classes(["navigation-sidebar"])
            .build();
        let outline_empty = adw::StatusPage::builder()
            .title("This book has no table of contents")
            .icon_name("view-list-symbolic")
            .build();
        outline_empty.add_css_class("compact");
        let outline_stack = gtk::Stack::new();
        outline_stack.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&outline_list)
                .vexpand(true)
                .build(),
            Some("list"),
        );
        outline_stack.add_named(&outline_empty, Some("empty"));
        stack.add_titled_with_icon(
            &outline_stack,
            Some("outline"),
            "Contents",
            "view-list-symbolic",
        );

        let thumbs_model = gtk::StringList::new(&[]);
        let thumbs_sel = gtk::SingleSelection::new(Some(thumbs_model.clone()));
        let factory = gtk::SignalListItemFactory::new();
        let thumbs_view = gtk::ListView::builder()
            .model(&thumbs_sel)
            .factory(&factory)
            .single_click_activate(true)
            .build();
        thumbs_view.add_css_class("navigation-sidebar");
        stack.add_titled_with_icon(
            &gtk::ScrolledWindow::builder()
                .child(&thumbs_view)
                .vexpand(true)
                .build(),
            Some("thumbnails"),
            "Pages",
            "view-grid-symbolic",
        );

        let bookmarks_list = gtk::ListBox::builder()
            .css_classes(["navigation-sidebar"])
            .build();
        bookmarks_list.set_placeholder(Some(
            &gtk::Label::builder()
                .label("No bookmarks yet.\nPress Ctrl+D to add one.")
                .css_classes(["dim-label"])
                .margin_top(24)
                .justify(gtk::Justification::Center)
                .build(),
        ));
        // Annotations pane: "Bookmarks / Highlights" tabs (spec 2.7).
        let highlights_list = gtk::ListBox::builder()
            .css_classes(["navigation-sidebar"])
            .build();
        highlights_list.set_placeholder(Some(
            &gtk::Label::builder()
                .label("No highlights.\nSelect text and pick a color.")
                .css_classes(["dim-label"])
                .margin_top(24)
                .justify(gtk::Justification::Center)
                .build(),
        ));
        let filter_box = gtk::Box::builder()
            .spacing(6)
            .margin_start(8)
            .margin_end(8)
            .margin_top(6)
            .margin_bottom(6)
            .halign(gtk::Align::Center)
            .build();
        let all = gtk::ToggleButton::builder()
            .label("All")
            .active(true)
            .css_classes(["flat", "caption"])
            .tooltip_text("Show all colors")
            .build();
        filter_box.append(&all);
        let mut filter_buttons = vec![all.clone()];
        for c in folio_core::models::HighlightColor::ALL {
            let t = gtk::ToggleButton::builder()
                .width_request(18)
                .height_request(18)
                .valign(gtk::Align::Center)
                .tooltip_text(format!(
                    "Only {}",
                    super::annot::color_name(c).to_lowercase()
                ))
                .css_classes(["folio-dot", &format!("folio-dot-{}", c.as_str())])
                .group(&all)
                .build();
            t.update_property(&[gtk::accessible::Property::Label(&format!(
                "Filter: {}",
                super::annot::color_name(c)
            ))]);
            filter_box.append(&t);
            filter_buttons.push(t);
        }
        let hl_box = gtk::Box::new(gtk::Orientation::Vertical, 0);
        hl_box.append(&filter_box);
        hl_box.append(
            &gtk::ScrolledWindow::builder()
                .child(&highlights_list)
                .vexpand(true)
                .build(),
        );
        let annot_stack = gtk::Stack::new();
        annot_stack.add_titled(
            &gtk::ScrolledWindow::builder()
                .child(&bookmarks_list)
                .vexpand(true)
                .build(),
            Some("bookmarks"),
            "Bookmarks",
        );
        annot_stack.add_titled(&hl_box, Some("highlights"), "Highlights");
        let annot_switcher = gtk::StackSwitcher::builder()
            .stack(&annot_stack)
            .halign(gtk::Align::Center)
            .margin_top(6)
            .build();
        let annot_box = gtk::Box::new(gtk::Orientation::Vertical, 0);
        annot_box.append(&annot_switcher);
        annot_box.append(&annot_stack);
        stack.add_titled_with_icon(
            &annot_box,
            Some("annotations"),
            "Notes",
            "user-bookmarks-symbolic",
        );

        let search_box = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let search_notice = gtk::Label::builder()
            .wrap(true)
            .visible(false)
            .margin_top(12)
            .margin_start(12)
            .margin_end(12)
            .css_classes(["dim-label"])
            .build();
        let search_list = gtk::ListBox::builder()
            .css_classes(["navigation-sidebar"])
            .build();
        search_box.append(&search_notice);
        search_box.append(
            &gtk::ScrolledWindow::builder()
                .child(&search_list)
                .vexpand(true)
                .build(),
        );
        stack.add_titled_with_icon(
            &search_box,
            Some("search"),
            "Search",
            "system-search-symbolic",
        );

        let switcher = adw::ViewSwitcher::builder()
            .stack(&stack)
            .policy(adw::ViewSwitcherPolicy::Narrow)
            .build();
        let widget = gtk::Box::new(gtk::Orientation::Vertical, 0);
        widget.append(&switcher);
        widget.append(&stack);
        Sidebar {
            widget,
            stack,
            outline_list,
            outline_stack,
            thumbs_view,
            thumbs_model,
            thumbs_sel,
            bookmarks_list,
            highlights_list,
            highlight_ids: Default::default(),
            filter_buttons,
            search_list,
            search_notice,
            rows: Default::default(),
            collapsed: Default::default(),
            thumb_pictures: Default::default(),
        }
    }

    pub fn clear(&self) {
        while let Some(c) = self.outline_list.first_child() {
            self.outline_list.remove(&c);
        }
        self.rows.borrow_mut().clear();
        self.collapsed.borrow_mut().clear();
        self.thumbs_model
            .splice(0, self.thumbs_model.n_items(), &[]);
        self.thumb_pictures.borrow_mut().clear();
        while let Some(c) = self.bookmarks_list.first_child() {
            self.bookmarks_list.remove(&c);
        }
        while let Some(c) = self.highlights_list.first_child() {
            self.highlights_list.remove(&c);
        }
        self.highlight_ids.borrow_mut().clear();
        while let Some(c) = self.search_list.first_child() {
            self.search_list.remove(&c);
        }
    }

    pub fn thumbs_refresh(&self) {
        // Thumbnails apply crop but not theme (P0); nothing to do on theme change.
    }
}

pub fn connect(r: &Rc<Reader>) {
    // Switching panes (tab click or shortcut): reveal the current chapter/page.
    let w = Rc::downgrade(r);
    r.sidebar.stack.connect_visible_child_name_notify(move |_| {
        let w = w.clone();
        glib::idle_add_local_once(move || {
            if let Some(r) = w.upgrade() {
                r.sidebar_track_current();
            }
        });
    });
    // Outline keyboard: Left collapses (or moves to the parent), Right expands.
    let keys = gtk::EventControllerKey::new();
    let w = Rc::downgrade(r);
    keys.connect_key_pressed(move |_, key, _, _| {
        let Some(r) = w.upgrade() else {
            return glib::Propagation::Proceed;
        };
        let expand = match key {
            gtk::gdk::Key::Left | gtk::gdk::Key::KP_Left => false,
            gtk::gdk::Key::Right | gtk::gdk::Key::KP_Right => true,
            _ => return glib::Propagation::Proceed,
        };
        let Some(focused) = r
            .sidebar
            .outline_list
            .focus_child()
            .and_downcast::<gtk::ListBoxRow>()
        else {
            return glib::Propagation::Proceed;
        };
        let found = r
            .sidebar
            .rows
            .borrow()
            .iter()
            .find(|x| x.0 == focused)
            .map(|x| (x.3.clone(), x.4.is_some()));
        let Some((path, has_children)) = found else {
            return glib::Propagation::Proceed;
        };
        let collapsed = r.sidebar.collapsed.borrow().contains(&path);
        if has_children && (expand == collapsed) {
            r.outline_toggle(&path, Some(expand));
        } else if !expand && path.len() > 1 {
            let parent = r
                .sidebar
                .rows
                .borrow()
                .iter()
                .find(|x| x.3 == path[..path.len() - 1])
                .map(|x| x.0.clone());
            if let Some(p) = parent {
                p.grab_focus();
            }
        }
        glib::Propagation::Stop
    });
    r.sidebar.outline_list.add_controller(keys);
    // Outline activation
    let w = Rc::downgrade(r);
    r.sidebar.outline_list.connect_row_activated(move |_, row| {
        let Some(r) = w.upgrade() else { return };
        let idx = row.index() as usize;
        let target = r
            .sidebar
            .rows
            .borrow()
            .iter()
            .find(|x| x.0.index() as usize == idx)
            .map(|x| x.3.clone());
        if let Some(path) = target {
            let item = {
                let st = r.state.borrow();
                let mut items = &st.doc.as_ref().unwrap().outline;
                let mut found: Option<OutlineItem> = None;
                for &i in &path {
                    found = items.get(i).cloned();
                    match items.get(i) {
                        Some(it) => items = &it.children,
                        None => break,
                    }
                }
                found
            };
            if let Some(OutlineItem {
                page: Some(p), y, ..
            }) = item
            {
                r.go_to(p, y, true);
            }
        }
    });
    // Thumbnail factory
    let factory = r
        .sidebar
        .thumbs_view
        .factory()
        .unwrap()
        .downcast::<gtk::SignalListItemFactory>()
        .unwrap();
    factory.connect_setup(|_, item| {
        let item = item.downcast_ref::<gtk::ListItem>().unwrap();
        let b = gtk::Box::new(gtk::Orientation::Vertical, 4);
        let pic = gtk::Picture::builder()
            .width_request(THUMB_W as i32)
            .height_request((THUMB_W * 1.41) as i32)
            .content_fit(gtk::ContentFit::Contain)
            .build();
        pic.add_css_class("card");
        let label = gtk::Label::new(None);
        label.add_css_class("caption");
        b.append(&pic);
        b.append(&label);
        b.set_margin_top(6);
        b.set_margin_bottom(6);
        item.set_child(Some(&b));
    });
    let w = Rc::downgrade(r);
    factory.connect_bind(move |_, item| {
        let Some(r) = w.upgrade() else { return };
        let item = item.downcast_ref::<gtk::ListItem>().unwrap();
        let page = item.position() as usize;
        let b = item.child().unwrap().downcast::<gtk::Box>().unwrap();
        let pic = b.first_child().unwrap().downcast::<gtk::Picture>().unwrap();
        let label = b.last_child().unwrap().downcast::<gtk::Label>().unwrap();
        let st = r.state.borrow();
        let Some(d) = &st.doc else { return };
        label.set_label(&d.label(page));
        pic.update_property(&[gtk::accessible::Property::Label(&format!(
            "Page {}",
            d.label(page)
        ))]);
        match st.thumbs.get(&page) {
            Some(t) => pic.set_paintable(Some(t)),
            None => pic.set_paintable(gtk::gdk::Paintable::NONE),
        }
        drop(st);
        r.sidebar
            .thumb_pictures
            .borrow_mut()
            .insert(page as u32, pic);
        r.request_thumb(page);
    });
    let w = Rc::downgrade(r);
    factory.connect_unbind(move |_, item| {
        if let Some(r) = w.upgrade() {
            let item = item.downcast_ref::<gtk::ListItem>().unwrap();
            r.sidebar
                .thumb_pictures
                .borrow_mut()
                .remove(&item.position());
        }
    });
    let w = Rc::downgrade(r);
    r.sidebar.thumbs_view.connect_activate(move |_, pos| {
        if let Some(r) = w.upgrade() {
            r.go_to(pos as usize, None, true);
        }
    });
    // Bookmarks
    let w = Rc::downgrade(r);
    r.sidebar
        .bookmarks_list
        .connect_row_activated(move |_, row| {
            let Some(r) = w.upgrade() else { return };
            let p = r
                .state
                .borrow()
                .bookmarks
                .get(row.index() as usize)
                .map(|b| b.page_index as usize);
            if let Some(p) = p {
                r.go_to(p, None, true);
            }
        });
    // Highlights: jump on activation; color filter.
    let w = Rc::downgrade(r);
    r.sidebar
        .highlights_list
        .connect_row_activated(move |_, row| {
            let Some(r) = w.upgrade() else { return };
            let id = r
                .sidebar
                .highlight_ids
                .borrow()
                .get(row.index() as usize)
                .cloned();
            if let Some(id) = id {
                r.jump_to_highlight(&id);
            }
        });
    for (i, b) in r.sidebar.filter_buttons.iter().enumerate() {
        let w = Rc::downgrade(r);
        b.connect_toggled(move |b| {
            if !b.is_active() {
                return;
            }
            if let Some(r) = w.upgrade() {
                r.state.borrow_mut().annots.filter = if i == 0 {
                    None
                } else {
                    Some(folio_core::models::HighlightColor::ALL[i - 1])
                };
                r.sidebar_highlights();
            }
        });
    }
    let w = Rc::downgrade(r);
    r.sidebar.search_list.connect_row_activated(move |_, row| {
        if let Some(r) = w.upgrade() {
            r.search_activate_row(row.index() as usize);
        }
    });
}

impl Reader {
    pub fn sidebar_populate(&self) {
        self.sidebar.clear();
        let st = self.state.borrow();
        let Some(d) = &st.doc else { return };
        if d.outline.is_empty() {
            self.sidebar.outline_stack.set_visible_child_name("empty");
        } else {
            self.sidebar.outline_stack.set_visible_child_name("list");
            let mut rows: Vec<OutlineRow> = Vec::new();
            fn add(
                list: &gtk::ListBox,
                items: &[OutlineItem],
                depth: usize,
                path: &mut Vec<usize>,
                rows: &mut Vec<OutlineRow>,
                d: &super::DocInfo,
            ) {
                for (i, it) in items.iter().enumerate() {
                    path.push(i);
                    let hb = gtk::Box::new(gtk::Orientation::Horizontal, 4);
                    hb.set_margin_start(2 + depth as i32 * 16);
                    let disclosure = (!it.children.is_empty()).then(|| {
                        let b = gtk::Button::builder()
                            .icon_name("pan-down-symbolic")
                            .css_classes(["flat", "circular", "folio-disclosure"])
                            .valign(gtk::Align::Center)
                            .focus_on_click(false)
                            .tooltip_text("Collapse")
                            .build();
                        b.update_property(&[gtk::accessible::Property::Label(&format!(
                            "Collapse {}",
                            it.title
                        ))]);
                        b
                    });
                    match &disclosure {
                        Some(b) => hb.append(b),
                        None => hb.append(&gtk::Box::builder().width_request(24).build()),
                    }
                    let t = gtk::Label::builder()
                        .label(&it.title)
                        .xalign(0.0)
                        .hexpand(true)
                        .ellipsize(gtk::pango::EllipsizeMode::End)
                        .build();
                    hb.append(&t);
                    if let Some(p) = it.page {
                        hb.append(
                            &gtk::Label::builder()
                                .label(d.label(p))
                                .css_classes(["dim-label", "numeric"])
                                .build(),
                        );
                    }
                    let row = gtk::ListBoxRow::builder().child(&hb).build();
                    row.set_tooltip_text(Some(&it.title));
                    if disclosure.is_some() {
                        row.update_state(&[gtk::accessible::State::Expanded(Some(true))]);
                    }
                    list.append(&row);
                    rows.push((
                        row,
                        it.page.unwrap_or(usize::MAX),
                        depth,
                        path.clone(),
                        disclosure,
                    ));
                    add(list, &it.children, depth + 1, path, rows, d);
                    path.pop();
                }
            }
            add(
                &self.sidebar.outline_list,
                &d.outline,
                0,
                &mut Vec::new(),
                &mut rows,
                d,
            );
            let weak = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
            for (_, _, _, path, disc) in &rows {
                if let Some(b) = disc {
                    let (w, path) = (weak.clone(), path.clone());
                    b.connect_clicked(move |_| {
                        if let Some(r) = w.as_ref().and_then(|w| w.upgrade()) {
                            r.outline_toggle(&path, None);
                        }
                    });
                }
            }
            *self.sidebar.rows.borrow_mut() = rows;
        }
        let items: Vec<String> = (0..d.page_count).map(|i| i.to_string()).collect();
        let refs: Vec<&str> = items.iter().map(|s| s.as_str()).collect();
        drop(st);
        self.sidebar.thumbs_model.splice(0, 0, &refs);
        self.sidebar_bookmarks();
        self.sidebar_track_current();
    }

    pub fn sidebar_bookmarks(&self) {
        while let Some(c) = self.sidebar.bookmarks_list.first_child() {
            self.sidebar.bookmarks_list.remove(&c);
        }
        let st = self.state.borrow();
        let Some(d) = &st.doc else { return };
        for b in &st.bookmarks {
            let row = adw::ActionRow::builder()
                .title(glib::markup_escape_text(&b.title).as_str())
                .subtitle(format!("Page {}", d.label(b.page_index as usize)))
                .activatable(true)
                .build();
            let del = gtk::Button::builder()
                .icon_name("user-trash-symbolic")
                .valign(gtk::Align::Center)
                .css_classes(["flat"])
                .tooltip_text("Remove Bookmark")
                .build();
            let id = b.id.clone();
            let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
            del.connect_clicked(move |_| {
                let Some(r) = w.as_ref().and_then(|w| w.upgrade()) else {
                    return;
                };
                let id = id.clone();
                let r2 = r.clone();
                glib::spawn_future_local(async move {
                    let ctx = r2.ctx();
                    let book = r2
                        .state
                        .borrow()
                        .book
                        .as_ref()
                        .map(|b| b.id.clone())
                        .unwrap_or_default();
                    let list = ctx
                        .db
                        .call(move |l| {
                            let _ = l.delete_bookmark(&id);
                            l.bookmarks(&book, false).unwrap_or_default()
                        })
                        .await;
                    r2.state.borrow_mut().bookmarks = list;
                    r2.sidebar_bookmarks();
                    r2.update_page_indicator();
                    r2.canvas.queue_draw();
                });
            });
            let edit = gtk::Button::builder()
                .icon_name("document-edit-symbolic")
                .valign(gtk::Align::Center)
                .css_classes(["flat"])
                .tooltip_text("Rename Bookmark")
                .build();
            let (id, title) = (b.id.clone(), b.title.clone());
            let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
            edit.connect_clicked(move |_| {
                if let Some(r) = w.as_ref().and_then(|w| w.upgrade()) {
                    r.rename_bookmark_dialog(&id, &title);
                }
            });
            row.add_suffix(&edit);
            row.add_suffix(&del);
            self.sidebar.bookmarks_list.append(&row);
        }
    }

    pub fn reload_bookmarks(self: &Rc<Self>) {
        let Some(book) = self.state.borrow().book.as_ref().map(|b| b.id.clone()) else {
            return;
        };
        let r = self.clone();
        glib::spawn_future_local(async move {
            let list = r
                .ctx()
                .db
                .call(move |l| l.bookmarks(&book, false).unwrap_or_default())
                .await;
            r.state.borrow_mut().bookmarks = list;
            r.sidebar_bookmarks();
            r.update_page_indicator();
            r.canvas.queue_draw();
        });
    }

    pub fn rename_bookmark_dialog(self: &Rc<Self>, id: &str, title: &str) {
        let entry = gtk::Entry::builder()
            .text(title)
            .activates_default(true)
            .build();
        let d = adw::AlertDialog::builder()
            .heading("Rename Bookmark")
            .extra_child(&entry)
            .build();
        d.add_response("cancel", "Cancel");
        d.add_response("save", "Rename");
        d.set_response_appearance("save", adw::ResponseAppearance::Suggested);
        d.set_default_response(Some("save"));
        d.set_close_response("cancel");
        let w = Rc::downgrade(self);
        let id = id.to_string();
        d.connect_response(Some("save"), move |_, _| {
            let Some(r) = w.upgrade() else { return };
            let t = entry.text().trim().to_string();
            if t.is_empty() {
                return;
            }
            let Some(book) = r.state.borrow().book.as_ref().map(|b| b.id.clone()) else {
                return;
            };
            let id = id.clone();
            let r2 = r.clone();
            glib::spawn_future_local(async move {
                let list = r2
                    .ctx()
                    .db
                    .call(move |l| {
                        let _ = l.rename_bookmark(&id, &t);
                        l.bookmarks(&book, false).unwrap_or_default()
                    })
                    .await;
                r2.state.borrow_mut().bookmarks = list;
                r2.sidebar_bookmarks();
            });
        });
        d.present(Some(&self.ctx().window));
    }

    /// Collapse/expand an outline entry (`expand`: None = toggle).
    pub fn outline_toggle(&self, path: &[usize], expand: Option<bool>) {
        {
            let mut c = self.sidebar.collapsed.borrow_mut();
            let now_collapsed = c.contains(path);
            let collapse = match expand {
                Some(e) => !e,
                None => !now_collapsed,
            };
            if collapse {
                c.insert(path.to_vec());
            } else {
                c.remove(path);
            }
        }
        let collapsed = self.sidebar.collapsed.borrow();
        for (row, _, _, p, disc) in self.sidebar.rows.borrow().iter() {
            let hidden = (1..p.len()).any(|n| collapsed.contains(&p[..n]));
            row.set_visible(!hidden);
            if let Some(b) = disc {
                let is_collapsed = collapsed.contains(p);
                b.set_icon_name(if is_collapsed {
                    "pan-end-symbolic"
                } else {
                    "pan-down-symbolic"
                });
                b.set_tooltip_text(Some(if is_collapsed { "Expand" } else { "Collapse" }));
                row.update_state(&[gtk::accessible::State::Expanded(Some(!is_collapsed))]);
            }
        }
        drop(collapsed);
        self.sidebar_track_current();
    }

    /// Highlight the current chapter and current thumbnail.
    pub fn sidebar_track_current(&self) {
        let cur = self.state.borrow().current;
        let rows = self.sidebar.rows.borrow();
        let collapsed = self.sidebar.collapsed.borrow();
        // Current chapter; if its row is inside a collapsed entry, the
        // nearest visible ancestor is highlighted instead.
        let best = rows
            .iter()
            .rfind(|(_, p, _, _, _)| *p != usize::MAX && *p <= cur)
            .map(|x| {
                let hidden_at = (1..x.3.len()).find(|n| collapsed.contains(&x.3[..*n]));
                match hidden_at {
                    Some(n) => rows
                        .iter()
                        .find(|r| r.3 == x.3[..n])
                        .map(|r| r.0.clone())
                        .unwrap_or_else(|| x.0.clone()),
                    None => x.0.clone(),
                }
            });
        drop(collapsed);
        match best {
            Some(row) => self.sidebar.outline_list.select_row(Some(&row)),
            None => self.sidebar.outline_list.unselect_all(),
        }
        drop(rows);
        if self.sidebar.thumbs_model.n_items() > cur as u32 {
            if self.sidebar.thumbs_sel.selected() != cur as u32 {
                self.sidebar.thumbs_sel.set_selected(cur as u32);
            }
            // Scroll even if the selection was already set while the pane
            // was hidden, so switching to Pages shows the current page.
            if self.split.shows_sidebar()
                && self.sidebar.stack.visible_child_name().as_deref() == Some("thumbnails")
            {
                self.sidebar
                    .thumbs_view
                    .scroll_to(cur as u32, gtk::ListScrollFlags::NONE, None);
            }
        }
    }

    pub fn request_thumb(&self, page: usize) {
        let mut st = self.state.borrow_mut();
        if st.thumbs.contains_key(&page) || st.thumbs_pending.contains(&page) {
            return;
        }
        let Some(d) = &st.doc else { return };
        let (w0, h0) = st.cropped_sizes()[page];
        let s = self.surface_scale();
        let w = (THUMB_W * s).ceil() as u32;
        let h = ((h0 / w0) * w as f64).ceil().max(1.0) as u32;
        let req = RenderRequest {
            page,
            width: w,
            height: h,
            crop: st.crop_for(page),
            theme: folio_render::theme::PixelTheme::None,
            preserve_images: false,
            grayscale: false,
        };
        let handle = d.handle;
        let session = st.session;
        st.thumbs_pending.insert(page);
        let tx = self.tx.clone();
        let generation = self.ctx().render.generation();
        drop(st);
        self.ctx().render.submit(
            Job::new(Priority::Thumbnail, move |b| {
                if let Ok(bmp) = b.render(handle, &req) {
                    let _ = tx.send_blocking(Msg::Thumb { session, page, bmp });
                }
            })
            .distance(page as u32)
            .generation(generation),
        );
        // Cancelled thumbnails can be re-requested on next bind.
        let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
        glib::timeout_add_local_once(std::time::Duration::from_secs(2), move || {
            if let Some(r) = w.and_then(|w| w.upgrade()) {
                r.state.borrow_mut().thumbs_pending.remove(&page);
            }
        });
    }

    pub fn on_thumb(&self, page: usize, bmp: folio_render::Bitmap) {
        let bytes = glib::Bytes::from_owned(bmp.data);
        let tex: gtk::gdk::Texture = gtk::gdk::MemoryTexture::new(
            bmp.width as i32,
            bmp.height as i32,
            gtk::gdk::MemoryFormat::B8g8r8a8Premultiplied,
            &bytes,
            bmp.stride as usize,
        )
        .upcast();
        {
            let mut st = self.state.borrow_mut();
            st.thumbs_pending.remove(&page);
            if st.thumbs.len() > 400 {
                let cur = st.current;
                st.thumbs.retain(|&p, _| p.abs_diff(cur) < 150);
            }
            st.thumbs.insert(page, tex.clone());
        }
        if let Some(pic) = self.sidebar.thumb_pictures.borrow().get(&(page as u32)) {
            pic.set_paintable(Some(&tex));
        }
    }
}
