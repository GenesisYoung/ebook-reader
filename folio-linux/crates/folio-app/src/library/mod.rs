//! Library view (spec 2.2): continue-reading row, grid/list of books, search, sort.
//!
//! "All Books" is a virtualized `GridView`/`ListView` over one `gio::ListStore`
//! so only visible cards exist; covers are decoded off the main thread at card
//! size into a bounded texture cache (1000-book libraries, PERF-8).

pub mod export;
pub mod import;
pub mod prefs;

use crate::window::Ctx;
use adw::prelude::*;
use folio_core::models::LibraryEntry;
use folio_core::progress::{self, ProgressLabel};
use folio_render::{Job, Priority};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::{Rc, Weak};

pub struct LibraryView {
    ctx: Weak<Ctx>,
    pub widget: adw::ToolbarView,
    search: gtk::SearchEntry,
    sort: gtk::DropDown,
    view_toggle: gtk::ToggleButton,
    recent: gtk::FlowBox,
    recent_box: gtk::Box,
    model: gio::ListStore,
    selection: gtk::NoSelection,
    grid: gtk::GridView,
    list: gtk::ListView,
    views: gtk::Stack,
    stack: gtk::Stack,
    pub progress_bar: gtk::ProgressBar,
    pub progress_box: gtk::Box,
    pub progress_cancel: gtk::Button,
    entries: RefCell<Vec<LibraryEntry>>,
    covers: RefCell<CoverCache>,
    ready_logged: Cell<bool>,
}

const SORTS: [&str; 5] = ["Recently Read", "Title", "Author", "Date Added", "Progress"];
const GRID_COVER: (i32, i32) = (150, 210);
const RECENT_COVER: (i32, i32) = (96, 136);
const LIST_COVER: (i32, i32) = (40, 56);

/// Card-sized cover textures, keyed by (book_id, pixel width). Bounded FIFO:
/// a 1000-book library never holds 1000 full-size textures.
#[derive(Default)]
struct CoverCache {
    map: HashMap<(String, i32), gtk::gdk::Texture>,
    order: std::collections::VecDeque<(String, i32)>,
    loading: HashMap<CoverKey, (Vec<glib::WeakRef<gtk::Picture>>, DecodeJob)>,
    /// Books whose missing cover was regenerated this session (once each):
    /// false while the render is in flight, true when finished.
    regenerated: HashMap<String, bool>,
    /// Requests held until the library's first frame is painted (PERF-8).
    deferred: Vec<((String, i32), PathBuf, i32, i32)>,
    first_frame: bool,
    decoder: Option<std::sync::mpsc::Sender<DecodeJob>>,
}

/// (book_id, pixel width).
type CoverKey = (String, i32);
type DecodeJob = (CoverKey, PathBuf, i32, i32);
type Decoded = ((String, i32), Option<(glib::Bytes, i32, i32, usize, bool)>);

/// One background thread decodes covers at card size, in request (display) order,
/// leaving the other core to the UI.
fn spawn_decoder(reply: async_channel::Sender<Decoded>) -> std::sync::mpsc::Sender<DecodeJob> {
    let (tx, rx) = std::sync::mpsc::channel::<DecodeJob>();
    std::thread::Builder::new()
        .name("folio-covers".into())
        .spawn(move || {
            let mut queue: Vec<DecodeJob> = Vec::new();
            loop {
                if queue.is_empty() {
                    match rx.recv() {
                        Ok(j) => queue.push(j),
                        Err(_) => return,
                    }
                }
                queue.extend(rx.try_iter());
                // Oldest first: requests arrive in display order.
                let (key, path, w, h) = queue.remove(0);
                let out = gtk::gdk_pixbuf::Pixbuf::from_file_at_scale(&path, w, h, true)
                    .ok()
                    .map(|pb| {
                        (
                            pb.read_pixel_bytes(),
                            pb.width(),
                            pb.height(),
                            pb.rowstride() as usize,
                            pb.has_alpha(),
                        )
                    });
                if reply.send_blocking((key, out)).is_err() {
                    return;
                }
            }
        })
        .expect("cover thread");
    tx
}

const COVER_CACHE_MAX: usize = 400;

impl CoverCache {
    fn insert(&mut self, k: (String, i32), t: gtk::gdk::Texture) {
        if self.map.insert(k.clone(), t).is_none() {
            self.order.push_back(k);
        }
        while self.order.len() > COVER_CACHE_MAX {
            if let Some(old) = self.order.pop_front() {
                self.map.remove(&old);
            }
        }
    }
    fn clear_book(&mut self, id: &str) {
        self.map.retain(|k, _| k.0 != id);
        self.order.retain(|k| k.0 != id);
    }
}

#[derive(Clone, Copy, PartialEq)]
enum CardKind {
    Grid,
    Recent,
    List,
}

impl LibraryView {
    pub fn new(ctx: &Rc<Ctx>) -> Rc<Self> {
        let header = adw::HeaderBar::new();
        let search = gtk::SearchEntry::builder()
            .placeholder_text("Search title, author, file name")
            .width_chars(30)
            .build();
        header.set_title_widget(Some(&search));
        let open = gtk::Button::builder()
            .icon_name("document-open-symbolic")
            .tooltip_text("Open File (Ctrl+O)")
            .action_name("win.open")
            .build();
        open.update_property(&[gtk::accessible::Property::Label("Open file")]);
        let folder = gtk::Button::builder()
            .icon_name("folder-open-symbolic")
            .tooltip_text("Import Folder (Ctrl+Shift+O)")
            .action_name("win.import-folder")
            .build();
        folder.update_property(&[gtk::accessible::Property::Label("Import folder")]);
        header.pack_start(&open);
        header.pack_start(&folder);
        let sort = gtk::DropDown::from_strings(&SORTS);
        sort.set_tooltip_text(Some("Sort"));
        sort.update_property(&[gtk::accessible::Property::Label("Sort books")]);
        let view_toggle = gtk::ToggleButton::builder()
            .icon_name("view-list-symbolic")
            .tooltip_text("List View")
            .build();
        view_toggle.update_property(&[gtk::accessible::Property::Label("List view")]);
        let menu = gio::Menu::new();
        menu.append(Some("Preferences"), Some("win.preferences"));
        menu.append(Some("Keyboard Shortcuts"), Some("win.shortcuts"));
        let mb = gtk::MenuButton::builder()
            .icon_name("open-menu-symbolic")
            .menu_model(&menu)
            .tooltip_text("Main Menu")
            .build();
        header.pack_end(&mb);
        header.pack_end(&sort);
        header.pack_end(&view_toggle);

        let progress_bar = gtk::ProgressBar::builder()
            .show_text(true)
            .hexpand(true)
            .valign(gtk::Align::Center)
            .build();
        let progress_cancel = gtk::Button::with_label("Cancel");
        let progress_box = gtk::Box::builder()
            .spacing(12)
            .margin_start(12)
            .margin_end(12)
            .margin_top(6)
            .margin_bottom(6)
            .visible(false)
            .build();
        progress_box.append(&progress_bar);
        progress_box.append(&progress_cancel);

        let recent = gtk::FlowBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .homogeneous(true)
            .column_spacing(12)
            .min_children_per_line(6)
            .max_children_per_line(6)
            .activate_on_single_click(true)
            .halign(gtk::Align::Start)
            .build();
        let recent_box = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(6)
            .margin_start(24)
            .margin_end(24)
            .margin_top(12)
            .build();
        recent_box.append(
            &gtk::Label::builder()
                .label("Continue Reading")
                .xalign(0.0)
                .css_classes(["title-4"])
                .build(),
        );
        recent_box.append(&recent);
        let all_label = gtk::Label::builder()
            .label("All Books")
            .xalign(0.0)
            .margin_start(24)
            .margin_top(12)
            .margin_bottom(6)
            .css_classes(["title-4"])
            .build();

        let model = gio::ListStore::new::<glib::BoxedAnyObject>();
        // Only the visible view is attached to the model (see `set_list_mode`),
        // so the hidden one builds no cards.
        let selection = gtk::NoSelection::new(Some(model.clone()));
        let grid = gtk::GridView::builder()
            .model(&selection)
            .min_columns(2)
            .max_columns(12)
            .single_click_activate(true)
            .css_classes(["folio-library-grid"])
            .build();
        grid.update_property(&[gtk::accessible::Property::Label("All books")]);
        let list = gtk::ListView::builder()
            .single_click_activate(true)
            .show_separators(true)
            .css_classes(["folio-library-list"])
            .build();
        list.update_property(&[gtk::accessible::Property::Label("All books")]);
        let views = gtk::Stack::new();
        views.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&grid)
                .vexpand(true)
                .hscrollbar_policy(gtk::PolicyType::Never)
                .build(),
            Some("grid"),
        );
        views.add_named(
            &gtk::ScrolledWindow::builder()
                .child(&list)
                .vexpand(true)
                .hscrollbar_policy(gtk::PolicyType::Never)
                .build(),
            Some("list"),
        );
        let content = gtk::Box::new(gtk::Orientation::Vertical, 0);
        content.append(&recent_box);
        content.append(&all_label);
        content.append(&views);

        let empty = adw::StatusPage::builder()
            .icon_name("accessories-dictionary-symbolic")
            .title("Your library is empty")
            .description(
                "Open PDF files or import a folder. You can also drag files onto this window.",
            )
            .build();
        let eb = gtk::Button::builder()
            .label("Open PDF…")
            .halign(gtk::Align::Center)
            .action_name("win.open")
            .css_classes(["pill", "suggested-action"])
            .build();
        empty.set_child(Some(&eb));
        let no_match = adw::StatusPage::builder()
            .icon_name("system-search-symbolic")
            .title("No matching books")
            .build();
        let stack = gtk::Stack::new();
        stack.add_named(&content, Some("books"));
        stack.add_named(&empty, Some("empty"));
        stack.add_named(&no_match, Some("nomatch"));
        let body = gtk::Box::new(gtk::Orientation::Vertical, 0);
        body.append(&progress_box);
        body.append(&stack);
        let widget = adw::ToolbarView::new();
        widget.add_top_bar(&header);
        widget.set_content(Some(&body));

        let v = Rc::new(LibraryView {
            ctx: Rc::downgrade(ctx),
            widget,
            search,
            sort,
            view_toggle,
            recent,
            recent_box,
            model,
            selection,
            grid: grid.clone(),
            list: list.clone(),
            views,
            stack,
            progress_bar,
            progress_box,
            progress_cancel,
            entries: RefCell::new(Vec::new()),
            covers: RefCell::default(),
            ready_logged: Cell::new(false),
        });

        // Item factories: cards are (re)built on bind; only visible items exist.
        for (view, kind) in [
            (grid.upcast_ref::<gtk::Widget>(), CardKind::Grid),
            (list.upcast_ref::<gtk::Widget>(), CardKind::List),
        ] {
            let f = gtk::SignalListItemFactory::new();
            let w = Rc::downgrade(&v);
            f.connect_bind(move |_, item| {
                let Some(v) = w.upgrade() else { return };
                let item = item.downcast_ref::<gtk::ListItem>().unwrap();
                let Some(obj) = item.item().and_downcast::<glib::BoxedAnyObject>() else {
                    return;
                };
                let e = obj.borrow::<LibraryEntry>();
                item.set_child(Some(&v.card(&e, kind)));
                item.set_accessible_label(&card_label(&e));
            });
            f.connect_unbind(|_, item| {
                let item = item.downcast_ref::<gtk::ListItem>().unwrap();
                item.set_child(gtk::Widget::NONE);
            });
            if let Some(g) = view.downcast_ref::<gtk::GridView>() {
                g.set_factory(Some(&f));
            } else if let Some(l) = view.downcast_ref::<gtk::ListView>() {
                l.set_factory(Some(&f));
            }
        }
        let open_at = |v: &Rc<Self>, pos: u32| {
            let id = v
                .model
                .item(pos)
                .and_downcast::<glib::BoxedAnyObject>()
                .map(|o| o.borrow::<LibraryEntry>().book.id.clone());
            if let (Some(id), Some(ctx)) = (id, v.ctx.upgrade()) {
                ctx.reader().open_book_id(&id);
            }
        };
        let w = Rc::downgrade(&v);
        grid.connect_activate(move |_, pos| {
            if let Some(v) = w.upgrade() {
                open_at(&v, pos);
            }
        });
        let w = Rc::downgrade(&v);
        list.connect_activate(move |_, pos| {
            if let Some(v) = w.upgrade() {
                open_at(&v, pos);
            }
        });

        let w = Rc::downgrade(&v);
        v.search.connect_search_changed(move |_| {
            if let Some(v) = w.upgrade() {
                v.rebuild();
            }
        });
        let w = Rc::downgrade(&v);
        v.sort.connect_selected_notify(move |d| {
            if let Some(s) = crate::window::ui_settings() {
                let _ = s.set_uint("library-sort", d.selected());
            }
            if let Some(v) = w.upgrade() {
                v.rebuild();
            }
        });
        let w = Rc::downgrade(&v);
        v.view_toggle.connect_toggled(move |t| {
            let list = t.is_active();
            if let Some(s) = crate::window::ui_settings() {
                let _ = s.set_string("library-view", if list { "list" } else { "grid" });
            }
            t.set_icon_name(if list {
                "view-grid-symbolic"
            } else {
                "view-list-symbolic"
            });
            t.set_tooltip_text(Some(if list { "Grid View" } else { "List View" }));
            if let Some(v) = w.upgrade() {
                v.set_list_mode(list);
            }
        });
        if let Some(s) = crate::window::ui_settings() {
            v.sort.set_selected(s.uint("library-sort").min(4));
            v.view_toggle.set_active(s.string("library-view") == "list");
        }
        let w = Rc::downgrade(&v);
        v.recent.connect_child_activated(move |_, child| {
            let Some(v) = w.upgrade() else { return };
            if let Some(ctx) = v.ctx.upgrade() {
                ctx.reader().open_book_id(child.widget_name().as_str());
            }
        });
        v.refresh();
        v
    }

    fn set_list_mode(&self, list: bool) {
        if list {
            self.grid.set_model(gtk::SelectionModel::NONE);
            self.list.set_model(Some(&self.selection));
        } else {
            self.list.set_model(gtk::SelectionModel::NONE);
            self.grid.set_model(Some(&self.selection));
        }
        self.views
            .set_visible_child_name(if list { "list" } else { "grid" });
    }

    /// Reload from the database.
    pub fn refresh(self: &Rc<Self>) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let v = self.clone();
        glib::spawn_future_local(async move {
            let list = ctx
                .db
                .call(|l| {
                    let _ = l.refresh_missing();
                    l.library().unwrap_or_default()
                })
                .await;
            *v.entries.borrow_mut() = list;
            v.rebuild();
            v.log_ready_on_paint();
        });
    }

    /// PERF-8: process start → first painted frame of the populated library.
    /// Cover decoding starts after that frame.
    fn log_ready_on_paint(self: &Rc<Self>) {
        if self.ready_logged.replace(true) {
            self.start_covers();
            return;
        }
        let clock = self
            .widget
            .frame_clock()
            .filter(|_| self.widget.is_mapped());
        let Some(clock) = clock else {
            // Restored straight into a book: the library was not shown.
            self.start_covers();
            return;
        };
        let id: Rc<Cell<Option<glib::SignalHandlerId>>> = Rc::default();
        let id2 = id.clone();
        let w = Rc::downgrade(self);
        let h = clock.connect_after_paint(move |c| {
            crate::perf::log("library_ready", crate::perf::process_start());
            if let Some(v) = w.upgrade() {
                glib::idle_add_local_once(move || v.start_covers());
            }
            if let Some(h) = id2.take() {
                c.disconnect(h);
            }
        });
        id.set(Some(h));
        self.widget.queue_draw();
    }

    fn rebuild(self: &Rc<Self>) {
        let q = self.search.text().to_lowercase();
        let mut list: Vec<LibraryEntry> = self
            .entries
            .borrow()
            .iter()
            .filter(|e| q.is_empty() || matches_query(e, &q))
            .cloned()
            .collect();
        sort_entries(&mut list, self.sort.selected());
        let objs: Vec<glib::BoxedAnyObject> =
            list.into_iter().map(glib::BoxedAnyObject::new).collect();
        self.model.splice(0, self.model.n_items(), &objs);

        while let Some(c) = self.recent.first_child() {
            self.recent.remove(&c);
        }
        let entries = self.entries.borrow();
        let page = if entries.is_empty() {
            "empty"
        } else if objs.is_empty() {
            "nomatch"
        } else {
            "books"
        };
        self.stack.set_visible_child_name(page);
        let mut recent: Vec<&LibraryEntry> = entries
            .iter()
            .filter(|e| e.book.last_opened_at.is_some())
            .collect();
        recent.sort_by_key(|e| std::cmp::Reverse(e.book.last_opened_at));
        self.recent_box
            .set_visible(!recent.is_empty() && q.is_empty());
        for e in recent.into_iter().take(6) {
            let child = gtk::FlowBoxChild::builder()
                .child(&self.card(e, CardKind::Recent))
                .build();
            child.set_widget_name(&e.book.id);
            child.update_property(&[gtk::accessible::Property::Label(&card_label(e))]);
            self.recent.append(&child);
        }
    }

    /// Set `pic` to the book's cover at `size` (logical px), decoding off-thread.
    fn load_cover(self: &Rc<Self>, pic: &gtk::Picture, id: &str, size: (i32, i32)) {
        let sf = pic.scale_factor().max(1);
        let key = (id.to_string(), size.0 * sf);
        let mut c = self.covers.borrow_mut();
        if let Some(t) = c.map.get(&key) {
            pic.set_paintable(Some(t));
            return;
        }
        if let Some((waiters, _)) = c.loading.get_mut(&key) {
            waiters.push(pic.downgrade());
            return;
        }
        let job = (
            key.clone(),
            crate::paths::cover_path(id),
            size.0 * sf,
            size.1 * sf,
        );
        c.loading.insert(key, (vec![pic.downgrade()], job.clone()));
        if c.first_frame {
            drop(c);
            self.send_decode(job);
        } else {
            c.deferred.push(job);
        }
    }

    fn send_decode(self: &Rc<Self>, job: DecodeJob) {
        let mut c = self.covers.borrow_mut();
        if c.decoder.is_none() {
            let (tx, rx) = async_channel::unbounded::<Decoded>();
            c.decoder = Some(spawn_decoder(tx));
            let w = Rc::downgrade(self);
            glib::spawn_future_local(async move {
                while let Ok((key, out)) = rx.recv().await {
                    let Some(v) = w.upgrade() else { return };
                    v.cover_decoded(key, out);
                }
            });
        }
        if let Some(tx) = &c.decoder {
            let _ = tx.send(job);
        }
    }

    fn cover_decoded(
        self: &Rc<Self>,
        key: (String, i32),
        out: Option<(glib::Bytes, i32, i32, usize, bool)>,
    ) {
        let Some((bytes, w, h, stride, alpha)) = out else {
            self.regenerate_cover(key);
            return;
        };
        let waiters = self
            .covers
            .borrow_mut()
            .loading
            .remove(&key)
            .map(|(w, _)| w)
            .unwrap_or_default();
        let fmt = if alpha {
            gtk::gdk::MemoryFormat::R8g8b8a8
        } else {
            gtk::gdk::MemoryFormat::R8g8b8
        };
        let tex: gtk::gdk::Texture =
            gtk::gdk::MemoryTexture::new(w, h, fmt, &bytes, stride).upcast();
        for p in waiters.iter().filter_map(|p| p.upgrade()) {
            p.set_paintable(Some(&tex));
        }
        self.covers.borrow_mut().insert(key, tex);
    }

    /// The cover file is missing (cache cleared, import still running, …):
    /// render it again in the background (spec 2.2 step 7), once per book
    /// per session, then retry the decode.
    fn regenerate_cover(self: &Rc<Self>, key: (String, i32)) {
        let id = key.0.clone();
        let path = self
            .entries
            .borrow()
            .iter()
            .find(|e| e.book.id == id && !e.missing)
            .and_then(|e| e.path.clone());
        let state = self.covers.borrow().regenerated.get(&id).copied();
        match state {
            // In flight: this size is retried with the others when it finishes.
            Some(false) => return,
            // Already regenerated and still undecodable: give up.
            Some(true) => {
                self.covers.borrow_mut().loading.remove(&key);
                return;
            }
            None => {}
        }
        let (Some(path), Some(ctx)) = (path, self.ctx.upgrade()) else {
            self.covers.borrow_mut().loading.remove(&key);
            return;
        };
        self.covers
            .borrow_mut()
            .regenerated
            .insert(id.clone(), false);
        let cover = crate::paths::cover_path(&id);
        let (tx, rx) = async_channel::bounded::<bool>(1);
        ctx.render.submit(Job::new(Priority::Analysis, move |b| {
            // The import's own cover job may have written it meanwhile.
            let mut ok = cover.exists();
            if !ok {
                if let Ok(h) = b.open(std::path::Path::new(&path), None) {
                    if let Some(png) = folio_render::analysis::cover_png(b, h) {
                        let _ = std::fs::create_dir_all(cover.parent().unwrap());
                        ok = std::fs::write(&cover, png).is_ok();
                    }
                    b.close(h);
                }
            }
            let _ = tx.send_blocking(ok);
        }));
        let v = self.clone();
        glib::spawn_future_local(async move {
            let ok = rx.recv().await.unwrap_or(false);
            v.covers.borrow_mut().regenerated.insert(id.clone(), true);
            // Retry every size that was waiting for this book.
            let jobs: Vec<DecodeJob> = v
                .covers
                .borrow()
                .loading
                .iter()
                .filter(|(k, _)| k.0 == id)
                .map(|(_, (_, j))| j.clone())
                .collect();
            for j in jobs {
                if ok {
                    v.send_decode(j);
                } else {
                    v.covers.borrow_mut().loading.remove(&j.0);
                }
            }
        });
    }

    /// Forget decoded covers (e.g. after "Clear thumbnail cache").
    pub fn clear_cover_cache(&self) {
        let mut c = self.covers.borrow_mut();
        c.map.clear();
        c.order.clear();
        c.regenerated.clear();
    }

    /// After the first frame: release the deferred cover requests.
    fn start_covers(self: &Rc<Self>) {
        let jobs = {
            let mut c = self.covers.borrow_mut();
            if c.first_frame {
                return;
            }
            c.first_frame = true;
            std::mem::take(&mut c.deferred)
        };
        for j in jobs {
            self.send_decode(j);
        }
    }

    fn card(self: &Rc<Self>, e: &LibraryEntry, kind: CardKind) -> gtk::Widget {
        let size = match kind {
            CardKind::Grid => GRID_COVER,
            CardKind::Recent => RECENT_COVER,
            CardKind::List => LIST_COVER,
        };
        let pic = gtk::Picture::builder()
            .width_request(size.0)
            .height_request(size.1)
            .content_fit(gtk::ContentFit::Contain)
            .can_shrink(true)
            .build();
        pic.add_css_class("card");
        self.load_cover(&pic, &e.book.id, size);
        let overlay = gtk::Overlay::builder().child(&pic).build();
        if e.missing && kind != CardKind::List {
            overlay.add_overlay(
                &gtk::Label::builder()
                    .label("File missing")
                    .css_classes(["error", "caption-heading"])
                    .halign(gtk::Align::Center)
                    .valign(gtk::Align::End)
                    .margin_bottom(8)
                    .build(),
            );
        }
        let label = progress_text(e);
        let title = gtk::Label::builder()
            .label(&e.book.title)
            .ellipsize(gtk::pango::EllipsizeMode::End)
            .xalign(0.0)
            .css_classes(["heading"])
            .build();
        let author = gtk::Label::builder()
            .label(e.book.author.as_deref().unwrap_or(""))
            .ellipsize(gtk::pango::EllipsizeMode::End)
            .xalign(0.0)
            .css_classes(["dim-label", "caption"])
            .build();
        let pb = gtk::ProgressBar::builder()
            .fraction(e.fraction.unwrap_or(0.0))
            .valign(gtk::Align::Center)
            .build();
        let pct = gtk::Label::builder()
            .label(&label)
            .xalign(0.0)
            .css_classes(["caption", "numeric"])
            .build();
        let root: gtk::Box = match kind {
            CardKind::List => {
                let b = gtk::Box::builder()
                    .spacing(12)
                    .margin_start(18)
                    .margin_end(18)
                    .margin_top(6)
                    .margin_bottom(6)
                    .build();
                b.append(&overlay);
                let mid = gtk::Box::builder()
                    .orientation(gtk::Orientation::Vertical)
                    .spacing(2)
                    .hexpand(true)
                    .valign(gtk::Align::Center)
                    .build();
                mid.append(&title);
                mid.append(&author);
                if e.missing {
                    mid.append(
                        &gtk::Label::builder()
                            .label("File missing")
                            .xalign(0.0)
                            .css_classes(["error", "caption"])
                            .build(),
                    );
                }
                b.append(&mid);
                pb.set_width_request(120);
                b.append(&pb);
                pct.set_width_chars(8);
                pct.set_xalign(1.0);
                b.append(&pct);
                b
            }
            _ => {
                let b = gtk::Box::new(gtk::Orientation::Vertical, 4);
                b.set_width_request(size.0);
                b.set_margin_top(6);
                b.set_margin_bottom(6);
                b.set_halign(gtk::Align::Center);
                b.append(&overlay);
                title.set_max_width_chars(if kind == CardKind::Grid { 18 } else { 12 });
                author.set_max_width_chars(if kind == CardKind::Grid { 18 } else { 12 });
                if kind == CardKind::Grid {
                    title.set_wrap(true);
                    title.set_lines(2);
                    title.set_wrap_mode(gtk::pango::WrapMode::WordChar);
                }
                b.append(&title);
                b.append(&author);
                b.append(&pb);
                b.append(&pct);
                b
            }
        };
        root.set_tooltip_text(Some(&e.book.title));
        // Context menu: right click / long press (spec 2.1 P1: edit metadata, remove).
        let click = gtk::GestureClick::builder()
            .button(gtk::gdk::BUTTON_SECONDARY)
            .build();
        let w = Rc::downgrade(self);
        let (book, r2) = (e.book.clone(), root.clone());
        let path = e.path.clone();
        click.connect_pressed(move |g, _, x, y| {
            g.set_state(gtk::EventSequenceState::Claimed);
            if let Some(v) = w.upgrade() {
                v.card_menu(&r2, &book, path.clone(), x, y);
            }
        });
        root.add_controller(click);
        let press = gtk::GestureLongPress::new();
        let w = Rc::downgrade(self);
        let (book, r2) = (e.book.clone(), root.clone());
        let path = e.path.clone();
        press.connect_pressed(move |_, x, y| {
            if let Some(v) = w.upgrade() {
                v.card_menu(&r2, &book, path.clone(), x, y);
            }
        });
        root.add_controller(press);
        root.upcast()
    }

    fn card_menu(
        self: &Rc<Self>,
        anchor: &gtk::Box,
        book: &folio_core::models::Book,
        path: Option<String>,
        x: f64,
        y: f64,
    ) {
        let pop = gtk::Popover::builder().has_arrow(true).build();
        pop.set_parent(anchor);
        pop.set_pointing_to(Some(&gtk::gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
        let col = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let item = |label: &str| {
            let b = gtk::Button::builder()
                .label(label)
                .css_classes(["flat"])
                .build();
            if let Some(l) = b.child().and_downcast::<gtk::Label>() {
                l.set_xalign(0.0);
            }
            col.append(&b);
            b
        };
        let open = item("Open");
        let info = item("Edit Info…");
        let show = item("Show in Files");
        show.set_sensitive(
            path.as_deref()
                .is_some_and(|p| std::path::Path::new(p).exists()),
        );
        let remove = item("Remove from Library…");
        remove.add_css_class("error");
        pop.set_child(Some(&col));
        pop.connect_closed(|p| {
            let p = p.clone();
            glib::idle_add_local_once(move || p.unparent());
        });
        let (w, id, p2) = (Rc::downgrade(self), book.id.clone(), pop.clone());
        open.connect_clicked(move |_| {
            p2.popdown();
            if let Some(ctx) = w.upgrade().and_then(|v| v.ctx.upgrade()) {
                ctx.reader().open_book_id(&id);
            }
        });
        let (w, b, p2) = (Rc::downgrade(self), book.clone(), pop.clone());
        info.connect_clicked(move |_| {
            p2.popdown();
            if let Some(v) = w.upgrade() {
                v.edit_info(&b);
            }
        });
        let (w, p2) = (Rc::downgrade(self), pop.clone());
        show.connect_clicked(move |_| {
            p2.popdown();
            let (Some(v), Some(p)) = (w.upgrade(), path.as_ref()) else {
                return;
            };
            let Some(ctx) = v.ctx.upgrade() else { return };
            gtk::FileLauncher::new(Some(&gio::File::for_path(p))).open_containing_folder(
                Some(&ctx.window),
                gio::Cancellable::NONE,
                |_| {},
            );
        });
        let (w, b, p2) = (Rc::downgrade(self), book.clone(), pop.clone());
        remove.connect_clicked(move |_| {
            p2.popdown();
            if let Some(v) = w.upgrade() {
                v.confirm_remove(&b);
            }
        });
        pop.popup();
    }

    /// Edit title/author (spec 2.1 P1).
    fn edit_info(self: &Rc<Self>, book: &folio_core::models::Book) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let title = adw::EntryRow::builder()
            .title("Title")
            .text(&book.title)
            .activates_default(true)
            .build();
        let author = adw::EntryRow::builder()
            .title("Author")
            .text(book.author.as_deref().unwrap_or(""))
            .activates_default(true)
            .build();
        let list = gtk::ListBox::builder()
            .css_classes(["boxed-list"])
            .selection_mode(gtk::SelectionMode::None)
            .build();
        list.append(&title);
        list.append(&author);
        let d = adw::AlertDialog::builder()
            .heading("Edit Book Info")
            .extra_child(&list)
            .build();
        d.add_response("cancel", "Cancel");
        d.add_response("save", "Save");
        d.set_response_appearance("save", adw::ResponseAppearance::Suggested);
        d.set_default_response(Some("save"));
        d.set_close_response("cancel");
        let t2 = title.clone();
        let d2 = d.clone();
        title.connect_changed(move |_| {
            d2.set_response_enabled("save", !t2.text().trim().is_empty());
        });
        let focus = title.clone();
        let w = Rc::downgrade(self);
        let id = book.id.clone();
        d.connect_response(Some("save"), move |_, _| {
            let Some(v) = w.upgrade() else { return };
            let Some(ctx) = v.ctx.upgrade() else { return };
            let t = title.text().trim().to_string();
            let a = author.text().trim().to_string();
            let id = id.clone();
            let v2 = v.clone();
            glib::spawn_future_local(async move {
                let r = ctx
                    .db
                    .call(move |l| {
                        l.update_book_meta(&id, &t, (!a.is_empty()).then_some(a.as_str()))
                    })
                    .await;
                if let Err(e) = r {
                    ctx.toast(&format!("Could not save: {e}"));
                }
                v2.refresh();
            });
        });
        d.present(Some(&ctx.window));
        focus.grab_focus();
    }

    /// Remove from library: soft delete, file untouched, annotations kept (spec 3.3).
    fn confirm_remove(self: &Rc<Self>, book: &folio_core::models::Book) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let d = adw::AlertDialog::new(
            Some("Remove from Library?"),
            Some(&format!(
                "“{}” will be removed from the library. The file is not deleted, and its highlights and notes are kept if you import it again.",
                book.title
            )),
        );
        d.add_response("cancel", "Cancel");
        d.add_response("remove", "Remove");
        d.set_response_appearance("remove", adw::ResponseAppearance::Destructive);
        d.set_close_response("cancel");
        let w = Rc::downgrade(self);
        let (id, title) = (book.id.clone(), book.title.clone());
        d.connect_response(Some("remove"), move |_, _| {
            let Some(v) = w.upgrade() else { return };
            v.remove_book(id.clone(), title.clone());
        });
        d.present(Some(&ctx.window));
    }

    fn remove_book(self: &Rc<Self>, id: String, title: String) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let v = self.clone();
        glib::spawn_future_local(async move {
            let id2 = id.clone();
            if ctx
                .db
                .call(move |l| l.soft_delete_book(&id2))
                .await
                .is_err()
            {
                ctx.toast("Could not remove the book");
                return;
            }
            v.covers.borrow_mut().clear_book(&id);
            v.refresh();
            let t = adw::Toast::builder()
                .title(glib::markup_escape_text(&format!("Removed “{title}”")).as_str())
                .button_label("Undo")
                .timeout(6)
                .build();
            let (c2, v2) = (ctx.clone(), v.clone());
            t.connect_button_clicked(move |_| {
                let (id, c3, v3) = (id.clone(), c2.clone(), v2.clone());
                glib::spawn_future_local(async move {
                    let _ = c3.db.call(move |l| l.undelete_book(&id)).await;
                    v3.refresh();
                });
            });
            ctx.show_toast(t);
        });
    }
}

fn matches_query(e: &LibraryEntry, q: &str) -> bool {
    e.book.title.to_lowercase().contains(q)
        || e.book
            .author
            .as_deref()
            .unwrap_or("")
            .to_lowercase()
            .contains(q)
        || e.path
            .as_deref()
            .and_then(|p| std::path::Path::new(p).file_name())
            .map(|f| f.to_string_lossy().to_lowercase().contains(q))
            .unwrap_or(false)
}

fn progress_text(e: &LibraryEntry) -> String {
    match progress::label(e.fraction) {
        ProgressLabel::Unread => "Unread".to_string(),
        ProgressLabel::Finished => "Finished".to_string(),
        ProgressLabel::Percent(p) => format!("{p}%"),
    }
}

fn card_label(e: &LibraryEntry) -> String {
    let mut s = e.book.title.clone();
    if let Some(a) = e.book.author.as_deref().filter(|a| !a.is_empty()) {
        s.push_str(", ");
        s.push_str(a);
    }
    s.push_str(", ");
    s.push_str(&progress_text(e));
    if e.missing {
        s.push_str(", file missing");
    }
    s
}

/// Sort rules (spec 2.2).
pub fn sort_entries(list: &mut [LibraryEntry], mode: u32) {
    use std::cmp::Ordering;
    let coll = |a: &str, b: &str| glib::CollationKey::from(a).cmp(&glib::CollationKey::from(b));
    match mode {
        1 => list.sort_by_cached_key(|e| glib::CollationKey::from(e.book.title.as_str())),
        2 => list.sort_by(|a, b| match (&a.book.author, &b.book.author) {
            (Some(x), Some(y)) if !x.is_empty() && !y.is_empty() => coll(x, y),
            (Some(x), _) if !x.is_empty() => Ordering::Less,
            (_, Some(y)) if !y.is_empty() => Ordering::Greater,
            _ => coll(&a.book.title, &b.book.title),
        }),
        3 => list.sort_by_key(|e| std::cmp::Reverse(e.book.added_at)),
        4 => list.sort_by(|a, b| {
            b.fraction
                .unwrap_or(0.0)
                .partial_cmp(&a.fraction.unwrap_or(0.0))
                .unwrap_or(Ordering::Equal)
        }),
        _ => list.sort_by(
            |a, b| match (a.book.last_opened_at, b.book.last_opened_at) {
                (Some(x), Some(y)) => y.cmp(&x),
                (Some(_), None) => Ordering::Less,
                (None, Some(_)) => Ordering::Greater,
                (None, None) => b.book.added_at.cmp(&a.book.added_at),
            },
        ),
    }
}
