//! Reader view: toolbar, sidebar, page canvas, and the per-book state.

mod annot;
pub mod canvas;
mod crop_edit;
mod draw;
mod input;
pub mod layout;
mod render;
mod search;
mod sidebar;

use crate::window::Ctx;
use adw::prelude::*;
use canvas::PageCanvas;
use folio_core::history::{History, Position};
use folio_core::models::*;
use folio_render::cache::{CacheKey, LruCache};
use folio_render::theme::PixelTheme;
use folio_render::{DocHandle, Job, Link, OpenError, OutlineItem, PageText, Priority};
use layout::{Layout, LayoutInput, Rect};
use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::rc::{Rc, Weak};
use std::time::Instant;

pub struct DocInfo {
    pub handle: DocHandle,
    pub page_count: usize,
    /// Display size (pt) after /Rotate, before crop.
    pub sizes: Vec<(f64, f64)>,
    pub labels: Vec<Option<String>>,
    pub outline: Vec<OutlineItem>,
    pub has_text: bool,
    pub is_scanned: bool,
}

impl DocInfo {
    pub fn label(&self, i: usize) -> String {
        self.labels
            .get(i)
            .cloned()
            .flatten()
            .unwrap_or_else(|| (i + 1).to_string())
    }
}

pub enum Msg {
    Opened {
        session: u64,
        info: DocInfo,
    },
    OpenFailed {
        session: u64,
        err: OpenError,
        path: PathBuf,
    },
    Rendered {
        session: u64,
        key: CacheKey,
        bmp: folio_render::Bitmap,
    },
    RenderFailed {
        session: u64,
        key: CacheKey,
    },
    Text {
        session: u64,
        page: usize,
        text: PageText,
        links: Vec<Link>,
    },
    SearchHits {
        session: u64,
        sid: u64,
        page: usize,
        matches: Vec<folio_render::Match>,
        geometry: folio_core::geometry::PageGeometry,
    },
    CropDone {
        session: u64,
        odd: Option<CropBox>,
        even: Option<CropBox>,
    },
    Thumb {
        session: u64,
        page: usize,
        bmp: folio_render::Bitmap,
    },
}

#[derive(Debug, Clone)]
pub struct Selection {
    pub page: usize,
    pub anchor: (f64, f64),
    pub head: (f64, f64),
    pub range: Option<(usize, usize)>,
    /// Set by double/triple click: `range` is final, not derived from points.
    pub fixed: bool,
}

pub struct State {
    pub session: u64,
    pub book: Option<Book>,
    pub path: Option<PathBuf>,
    pub password: Option<String>,
    pub doc: Option<DocInfo>,
    pub view: Option<ViewState>,
    pub layout: Layout,
    pub current: usize,
    pub history: History,
    pub cache: LruCache<CacheKey, gtk::gdk::Texture>,
    pub pending: HashSet<CacheKey>,
    pub failed: HashSet<usize>,
    pub texts: HashMap<usize, Rc<PageText>>,
    pub links: HashMap<usize, Rc<Vec<Link>>>,
    pub text_pending: HashSet<usize>,
    pub bookmarks: Vec<Bookmark>,
    pub annots: annot::Annots,
    pub search: search::SearchState,
    pub selection: Option<Selection>,
    pub pixel_theme: PixelTheme,
    pub preserve_images: bool,
    pub open_started: Option<Instant>,
    pub first_page_logged: bool,
    pub turn_started: Option<Instant>,
    pub turn_preview_logged: bool,
    pub save_gen: u64,
    pub overscroll: f64,
    pub hswipe: f64,
    pub zoom_base: Option<f64>,
    pub thumbs: HashMap<usize, gtk::gdk::Texture>,
    pub thumbs_pending: HashSet<usize>,
    pub last_vadj: f64,
}

impl State {
    fn new(limit_mb: u32) -> Self {
        State {
            session: 0,
            book: None,
            path: None,
            password: None,
            doc: None,
            view: None,
            layout: Layout::default(),
            current: 0,
            history: History::new(),
            cache: LruCache::new(limit_mb as usize * 1024 * 1024),
            pending: HashSet::new(),
            failed: HashSet::new(),
            texts: HashMap::new(),
            links: HashMap::new(),
            text_pending: HashSet::new(),
            bookmarks: Vec::new(),
            annots: annot::Annots::default(),
            search: search::SearchState::default(),
            selection: None,
            pixel_theme: PixelTheme::None,
            preserve_images: false,
            open_started: None,
            first_page_logged: false,
            turn_started: None,
            turn_preview_logged: false,
            save_gen: 0,
            overscroll: 0.0,
            hswipe: 0.0,
            zoom_base: None,
            thumbs: HashMap::new(),
            thumbs_pending: HashSet::new(),
            last_vadj: 0.0,
        }
    }

    /// Crop box for a page (None = uncropped).
    pub fn crop_for(&self, page: usize) -> Option<CropBox> {
        self.view.as_ref().and_then(|v| v.crop_for(page))
    }

    /// Page sizes after crop.
    pub fn cropped_sizes(&self) -> Vec<(f64, f64)> {
        let Some(d) = &self.doc else { return vec![] };
        d.sizes
            .iter()
            .enumerate()
            .map(|(i, &(w, h))| match self.crop_for(i) {
                Some(c) => (w * c.w, h * c.h),
                None => (w, h),
            })
            .collect()
    }
}

pub struct Reader {
    pub ctx: Weak<Ctx>,
    pub widget: adw::ToolbarView,
    pub split: adw::OverlaySplitView,
    pub scroller: gtk::ScrolledWindow,
    pub canvas: PageCanvas,
    pub page_button: gtk::MenuButton,
    pub page_entry: gtk::Entry,
    pub title: adw::WindowTitle,
    pub bookmark_button: gtk::ToggleButton,
    pub search_bar: gtk::SearchBar,
    pub search_entry: gtk::SearchEntry,
    pub search_status: gtk::Label,
    pub sidebar: sidebar::Sidebar,
    pub state: RefCell<State>,
    pub tx: async_channel::Sender<Msg>,
    pub reveal_timeout: RefCell<Option<glib::SourceId>>,
    pub focus_mode: Cell<bool>,
    /// Floating menu for selections and highlights (parented to the canvas).
    pub annot_popover: gtk::Popover,
    pub sel_menu_pending: Cell<bool>,
    /// Start of the paginated page-turn fade-in (spec 2.3.1, 2.11).
    pub fade_start: Cell<Option<Instant>>,
    /// Press count of the current primary click (1 single, 2 double, 3 triple).
    pub n_press: Cell<i32>,
}

impl Reader {
    pub fn new(ctx: &Rc<Ctx>) -> Rc<Self> {
        let (tx, rx) = async_channel::bounded::<Msg>(64);
        let canvas = PageCanvas::default();
        let scroller = gtk::ScrolledWindow::builder()
            .hexpand(true)
            .vexpand(true)
            .child(&canvas)
            .build();
        scroller.set_kinetic_scrolling(true);
        // The canvas is one huge focusable child: GtkViewport's scroll-to-focus
        // would jump to an arbitrary offset whenever it regains focus.
        if let Some(vp) = scroller.child().and_downcast::<gtk::Viewport>() {
            vp.set_scroll_to_focus(false);
        }

        let header = adw::HeaderBar::new();
        header.set_show_back_button(false); // we provide our own (saves progress first)
        let title = adw::WindowTitle::new("Folio", "");
        header.set_title_widget(Some(&title));
        let back = gtk::Button::builder()
            .icon_name("go-previous-symbolic")
            .tooltip_text("Back to Library (Ctrl+Shift+L)")
            .action_name("win.library")
            .build();
        back.update_property(&[gtk::accessible::Property::Label("Back to library")]);
        header.pack_start(&back);
        let sidebar_btn = gtk::Button::builder()
            .icon_name("sidebar-show-symbolic")
            .tooltip_text("Show/Hide Sidebar (F9)")
            .action_name("win.toggle-sidebar")
            .build();
        sidebar_btn.update_property(&[gtk::accessible::Property::Label("Toggle sidebar")]);
        header.pack_start(&sidebar_btn);

        // Page indicator + go to page popover (Ctrl+L)
        let page_entry = gtk::Entry::builder()
            .placeholder_text("Page number or label")
            .width_chars(14)
            .build();
        let pop_box = gtk::Box::new(gtk::Orientation::Vertical, 6);
        pop_box.append(&gtk::Label::new(Some("Go to page")));
        pop_box.append(&page_entry);
        let popover = gtk::Popover::builder().child(&pop_box).build();
        let page_button = gtk::MenuButton::builder()
            .label("–")
            .popover(&popover)
            .tooltip_text("Go to Page (Ctrl+L)")
            .build();
        page_button.update_property(&[gtk::accessible::Property::Label("Go to page")]);
        header.pack_start(&page_button);

        let menu = gio::Menu::new();
        let layout_sec = gio::Menu::new();
        layout_sec.append(Some("Single Page"), Some("win.layout-single"));
        layout_sec.append(Some("Two-Page Spread"), Some("win.layout-spread"));
        layout_sec.append(Some("Continuous"), Some("win.layout-continuous"));
        layout_sec.append(
            Some("Show Cover Separately"),
            Some("win.toggle-cover-offset"),
        );
        menu.append_section(None, &layout_sec);
        let zoom_sec = gio::Menu::new();
        zoom_sec.append(Some("Fit Width"), Some("win.fit-width"));
        zoom_sec.append(Some("Fit Page"), Some("win.fit-page"));
        zoom_sec.append(Some("Actual Size"), Some("win.zoom-reset"));
        zoom_sec.append(Some("Zoom In"), Some("win.zoom-in"));
        zoom_sec.append(Some("Zoom Out"), Some("win.zoom-out"));
        menu.append_section(None, &zoom_sec);
        let other = gio::Menu::new();
        other.append(Some("Auto Crop Margins"), Some("win.toggle-crop"));
        other.append(Some("Crop Margins Manually…"), Some("win.manual-crop"));
        other.append(Some("Cycle Theme"), Some("win.cycle-theme"));
        other.append(Some("Full Screen"), Some("win.fullscreen"));
        other.append(Some("Focus Mode"), Some("win.focus-mode"));
        other.append(
            Some("Export Annotations (Markdown)…"),
            Some("win.export-markdown"),
        );
        other.append(Some("Export Annotated PDF Copy…"), Some("win.export-pdf"));
        menu.append_section(None, &other);
        let app_sec = gio::Menu::new();
        app_sec.append(Some("Preferences"), Some("win.preferences"));
        app_sec.append(Some("Keyboard Shortcuts"), Some("win.shortcuts"));
        menu.append_section(None, &app_sec);
        let menu_btn = gtk::MenuButton::builder()
            .icon_name("open-menu-symbolic")
            .menu_model(&menu)
            .tooltip_text("View Options")
            .build();
        menu_btn.update_property(&[gtk::accessible::Property::Label("View options")]);
        header.pack_end(&menu_btn);
        let bookmark_button = gtk::ToggleButton::builder()
            .icon_name("user-bookmarks-symbolic")
            .tooltip_text("Add/Remove Bookmark (Ctrl+D)")
            .build();
        bookmark_button.update_property(&[gtk::accessible::Property::Label("Bookmark this page")]);
        header.pack_end(&bookmark_button);
        let search_btn = gtk::Button::builder()
            .icon_name("system-search-symbolic")
            .tooltip_text("Search (Ctrl+F)")
            .action_name("win.search")
            .build();
        search_btn.update_property(&[gtk::accessible::Property::Label("Search")]);
        header.pack_end(&search_btn);

        // Search bar
        let search_entry = gtk::SearchEntry::builder()
            .placeholder_text("Search in book")
            .hexpand(true)
            .build();
        search_entry.set_search_delay(300);
        let prev = gtk::Button::builder()
            .icon_name("go-up-symbolic")
            .tooltip_text("Previous Result (Ctrl+Shift+G)")
            .action_name("win.search-prev")
            .build();
        let next = gtk::Button::builder()
            .icon_name("go-down-symbolic")
            .tooltip_text("Next Result (Ctrl+G)")
            .action_name("win.search-next")
            .build();
        prev.update_property(&[gtk::accessible::Property::Label("Previous result")]);
        next.update_property(&[gtk::accessible::Property::Label("Next result")]);
        let search_status = gtk::Label::builder().css_classes(["dim-label"]).build();
        let sbox = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        sbox.set_width_request(420);
        sbox.append(&search_entry);
        sbox.append(&prev);
        sbox.append(&next);
        sbox.append(&search_status);
        let search_bar = gtk::SearchBar::builder()
            .child(&sbox)
            .show_close_button(true)
            .build();
        search_bar.connect_entry(&search_entry);

        let sidebar = sidebar::Sidebar::new();
        let split = adw::OverlaySplitView::builder()
            .sidebar(&sidebar.widget)
            .content(&scroller)
            .show_sidebar(false)
            .min_sidebar_width(220.0)
            .build();
        let toolbar = adw::ToolbarView::new();
        toolbar.add_top_bar(&header);
        toolbar.add_top_bar(&search_bar);
        toolbar.set_content(Some(&split));

        let settings = ctx.settings.borrow().clone();
        let annot_popover = gtk::Popover::builder()
            .has_arrow(true)
            .autohide(true)
            .position(gtk::PositionType::Top)
            .build();
        annot_popover.set_parent(&canvas);
        let reader = Rc::new(Reader {
            ctx: Rc::downgrade(ctx),
            widget: toolbar,
            split,
            scroller,
            canvas,
            page_button,
            page_entry,
            title,
            bookmark_button,
            search_bar,
            search_entry,
            search_status,
            sidebar,
            state: RefCell::new(State::new(settings.cache_limit_mb)),
            tx,
            reveal_timeout: RefCell::new(None),
            focus_mode: Cell::new(false),
            annot_popover,
            sel_menu_pending: Cell::new(false),
            fade_start: Cell::new(None),
            n_press: Cell::new(1),
        });

        // Message pump from render thread.
        let w = Rc::downgrade(&reader);
        glib::spawn_future_local(async move {
            while let Ok(m) = rx.recv().await {
                let Some(r) = w.upgrade() else { break };
                r.handle(m);
            }
        });
        let w = Rc::downgrade(&reader);
        reader.canvas.set_draw_func(move |s| {
            if let Some(r) = w.upgrade() {
                r.draw(s);
            }
        });
        input::install(&reader);
        sidebar::connect(&reader);
        search::connect(&reader);
        // Memory pressure → shrink cache to 25% (spec 2.10 #9).
        let w = Rc::downgrade(&reader);
        gio::MemoryMonitor::dup_default().connect_low_memory_warning(move |_, _| {
            if let Some(r) = w.upgrade() {
                let vis = r.visible_keys();
                r.state
                    .borrow_mut()
                    .cache
                    .shrink_to_fraction(0.25, &|k| vis.contains(k));
            }
        });
        reader
    }

    pub fn ctx(&self) -> Rc<Ctx> {
        self.ctx.upgrade().expect("ctx")
    }

    pub fn is_open(&self) -> bool {
        self.state.borrow().doc.is_some()
    }

    // ------------------------------------------------------------------ open/close

    /// Open a library book by id (resolving its file location).
    pub fn open_book_id(self: &Rc<Self>, id: &str) {
        let id = id.to_string();
        let r = self.clone();
        glib::spawn_future_local(async move {
            let ctx = r.ctx();
            let info = ctx
                .db
                .call(move |l| {
                    let book = l.book(&id).ok().flatten()?;
                    let locs = l.locations(&id).unwrap_or_default();
                    let mut found = None;
                    for loc in &locs {
                        let exists = std::path::Path::new(&loc.path).exists();
                        if exists != !loc.is_missing {
                            let _ = l.set_location_missing(loc.id, !exists);
                        }
                        if exists && found.is_none() {
                            found = Some(PathBuf::from(&loc.path));
                        }
                    }
                    Some((book, found))
                })
                .await;
            match info {
                Some((book, Some(path))) => r.open(book, path),
                Some((book, None)) => crate::library::import::locate(&ctx, book),
                None => {}
            }
        });
    }

    /// Open a book file (already in the library).
    pub fn open(self: &Rc<Self>, book: Book, path: PathBuf) {
        self.close_book(false);
        let ctx = self.ctx();
        let session = {
            let mut st = self.state.borrow_mut();
            st.session += 1;
            st.book = Some(book.clone());
            st.path = Some(path.clone());
            st.open_started = Some(Instant::now());
            st.first_page_logged = false;
            st.session
        };
        self.title.set_title(&book.title);
        self.title
            .set_subtitle(book.author.as_deref().unwrap_or(""));
        ctx.reader_page.set_title(&book.title);
        ctx.show_reader();
        let pw = ctx
            .handoff_password
            .take()
            .filter(|(id, _)| *id == book.id)
            .map(|(_, pw)| pw);
        if pw.is_some() {
            self.state.borrow_mut().password = pw.clone();
        }
        self.submit_open(session, path, pw);
    }

    fn submit_open(&self, session: u64, path: PathBuf, password: Option<String>) {
        let tx = self.tx.clone();
        self.ctx()
            .render
            .submit(Job::new(Priority::Visible, move |b| {
                match b.open(&path, password.as_deref()) {
                    Ok(h) => {
                        let n = b.page_count(h);
                        let sizes = (0..n)
                            .map(|i| {
                                let g = b.page_size(h, i);
                                (g.width, g.height)
                            })
                            .collect();
                        let info = DocInfo {
                            handle: h,
                            page_count: n,
                            sizes,
                            labels: b.page_labels(h),
                            outline: b.outline(h),
                            has_text: folio_render::analysis::has_text_layer(b, h),
                            is_scanned: false,
                        };
                        let _ = tx.send_blocking(Msg::Opened { session, info });
                    }
                    Err(err) => {
                        let _ = tx.send_blocking(Msg::OpenFailed { session, err, path });
                    }
                }
            }));
    }

    fn on_opened(self: &Rc<Self>, mut info: DocInfo) {
        let ctx = self.ctx();
        let (book, path) = {
            let st = self.state.borrow();
            (st.book.clone().unwrap(), st.path.clone().unwrap())
        };
        info.is_scanned = book.is_scanned;
        let id = book.id.clone();
        let id2 = id.clone();
        let r = self.clone();
        let size = std::fs::metadata(&path).map(|m| m.len()).unwrap_or(0);
        let _ = size;
        glib::spawn_future_local(async move {
            let ctx = r.ctx();
            let b2 = book.clone();
            let (view, progress, bookmarks, highlights, notes) = ctx
                .db
                .call(move |l| {
                    let _ = l.touch_opened(&id2);
                    let _ = l.set_setting_raw(
                        "last_session_book",
                        &serde_json::to_string(&id2).unwrap(),
                    );
                    (
                        l.view_state_or_default(&b2).ok(),
                        l.progress(&id2).ok().flatten(),
                        l.bookmarks(&id2, false).unwrap_or_default(),
                        l.highlights(&id2, false).unwrap_or_default(),
                        l.notes(&id2).unwrap_or_default(),
                    )
                })
                .await;
            let pos = progress
                .map(|p| Position {
                    page_index: p.page_index as usize,
                    offset_in_page: p.offset_in_page,
                })
                .unwrap_or(Position {
                    page_index: 0,
                    offset_in_page: 0.0,
                });
            {
                let mut st = r.state.borrow_mut();
                if st.book.as_ref().map(|b| b.id.as_str()) != Some(id.as_str()) {
                    return; // another book opened meanwhile
                }
                st.view = view;
                st.bookmarks = bookmarks;
                st.doc = Some(info);
                st.current = pos.page_index.min(st.doc.as_ref().unwrap().page_count - 1);
            }
            r.refresh_theme_state();
            r.relayout();
            r.restore_position(pos);
            r.sidebar_populate();
            r.set_annotations(&id, highlights, notes);
            r.search_reset();
            r.update_page_indicator();
            r.maybe_start_autocrop();
            r.canvas.grab_focus();
        });
        let _ = ctx;
    }

    fn on_open_failed(self: &Rc<Self>, err: OpenError, path: PathBuf) {
        let ctx = self.ctx();
        let session = self.state.borrow().session;
        match err {
            OpenError::PasswordRequired | OpenError::WrongPassword => {
                let wrong = matches!(err, OpenError::WrongPassword);
                let r = self.clone();
                let p2 = path.clone();
                crate::library::import::ask_password(&ctx, &p2, wrong, move |pw| match pw {
                    Some(pw) => {
                        r.state.borrow_mut().password = Some(pw.clone());
                        r.submit_open(session, path.clone(), Some(pw));
                    }
                    None => r.ctx().show_library(),
                });
            }
            e => {
                ctx.error_dialog("Unable to open this PDF", &e.to_string());
                ctx.show_library();
            }
        }
    }

    /// Close the current book (save progress; release render resources).
    pub fn close_book(&self, save: bool) {
        if save {
            self.save_progress_now();
        }
        let mut st = self.state.borrow_mut();
        if let Some(d) = st.doc.take() {
            let h = d.handle;
            if let Some(ctx) = self.ctx.upgrade() {
                ctx.render
                    .submit(Job::new(Priority::Visible, move |b| b.close(h)));
                ctx.render.cancel_priority(Priority::Search);
            }
        }
        st.session += 1;
        st.book = None;
        st.view = None;
        st.history.clear();
        st.cache.clear();
        st.pending.clear();
        st.failed.clear();
        st.texts.clear();
        st.links.clear();
        st.text_pending.clear();
        st.selection = None;
        st.annots = annot::Annots::default();
        st.thumbs.clear();
        st.thumbs_pending.clear();
        st.search = search::SearchState::default();
        st.password = None;
        drop(st);
        self.annot_popover.popdown();
        self.sidebar.clear();
    }

    // ------------------------------------------------------------------ messages

    fn handle(self: &Rc<Self>, m: Msg) {
        let session = self.state.borrow().session;
        match m {
            Msg::Opened { session: s, info } if s == session => self.on_opened(info),
            Msg::OpenFailed {
                session: s,
                err,
                path,
            } if s == session => self.on_open_failed(err, path),
            Msg::Rendered {
                session: s,
                key,
                bmp,
            } if s == session => self.on_rendered(key, bmp),
            Msg::RenderFailed { session: s, key } if s == session => {
                let mut st = self.state.borrow_mut();
                st.pending.remove(&key);
                if key.quality == 1 {
                    st.failed.insert(key.page);
                }
                drop(st);
                self.canvas.queue_draw();
            }
            Msg::Text {
                session: s,
                page,
                text,
                links,
            } if s == session => {
                let mut st = self.state.borrow_mut();
                st.text_pending.remove(&page);
                st.texts.insert(page, Rc::new(text));
                st.links.insert(page, Rc::new(links));
                drop(st);
                self.selection_text_arrived(page);
            }
            Msg::SearchHits {
                session: s,
                sid,
                page,
                matches,
                geometry,
            } if s == session => self.on_search_hits(sid, page, matches, geometry),
            Msg::CropDone {
                session: s,
                odd,
                even,
            } if s == session => self.on_crop_done(odd, even),
            Msg::Thumb {
                session: s,
                page,
                bmp,
            } if s == session => self.on_thumb(page, bmp),
            _ => {} // stale session
        }
    }

    // ------------------------------------------------------------------ layout & position

    pub fn viewport(&self) -> (f64, f64) {
        let w = self.scroller.width() as f64;
        let h = self.scroller.height() as f64;
        (
            if w > 1.0 { w } else { 900.0 },
            if h > 1.0 { h } else { 700.0 },
        )
    }

    pub fn view_rect(&self) -> Rect {
        let (w, h) = self.viewport();
        Rect {
            x: self.scroller.hadjustment().value(),
            y: self.scroller.vadjustment().value(),
            w,
            h,
        }
    }

    /// Recompute layout (keeps scroll values; callers restore position).
    pub fn relayout(&self) {
        let mut st = self.state.borrow_mut();
        let Some(view) = st.view.clone() else { return };
        let sizes = st.cropped_sizes();
        let gap = self.ctx().settings.borrow().page_gap_pt as f64;
        let inp = LayoutInput {
            sizes: &sizes,
            mode: view.layout_mode,
            cover_offset: view.cover_offset,
            zoom_mode: view.zoom_mode,
            zoom_scale: view.zoom_scale,
            viewport: self.viewport(),
            gap,
            current: st.current,
        };
        st.layout = layout::compute(&inp);
        let (w, h) = (st.layout.width, st.layout.height);
        drop(st);
        self.canvas.set_doc_size(w, h);
        self.canvas
            .update_property(&[gtk::accessible::Property::Label(&self.page_label_text())]);
    }

    /// Reading position: page containing the viewport top + offset of the top within it.
    pub fn position(&self) -> Position {
        let st = self.state.borrow();
        let mode = st.view.as_ref().map(|v| v.layout_mode).unwrap_or_default();
        if mode != LayoutMode::Continuous {
            return Position {
                page_index: st.current,
                offset_in_page: 0.0,
            };
        }
        let top = self.scroller.vadjustment().value();
        let p = st.layout.page_at_y(top).unwrap_or(0);
        let off = st
            .layout
            .rects
            .get(p)
            .copied()
            .flatten()
            .map(|r| ((top - r.y) / r.h).clamp(0.0, 0.9999))
            .unwrap_or(0.0);
        Position {
            page_index: p,
            offset_in_page: off,
        }
    }

    pub fn restore_position(&self, pos: Position) {
        let mode = self
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        if mode != LayoutMode::Continuous {
            self.state.borrow_mut().current = pos.page_index;
            self.relayout();
            self.set_scroll(None, Some(0.0));
        } else {
            let r = self
                .state
                .borrow()
                .layout
                .rects
                .get(pos.page_index)
                .copied()
                .flatten();
            if let Some(r) = r {
                self.set_scroll(None, Some(r.y + pos.offset_in_page * r.h));
            }
        }
        self.after_viewport_change();
    }

    /// Set scroll values after the canvas got its new size.
    pub fn set_scroll(&self, x: Option<f64>, y: Option<f64>) {
        let (w, h) = {
            let st = self.state.borrow();
            (st.layout.width, st.layout.height)
        };
        let (vw, vh) = self.viewport();
        let ha = self.scroller.hadjustment();
        let va = self.scroller.vadjustment();
        // Adjustments only learn the new upper bound after allocation; set it now.
        if ha.upper() < w {
            ha.set_upper(w);
        }
        if va.upper() < h {
            va.set_upper(h);
        }
        if let Some(x) = x {
            ha.set_value(x.clamp(0.0, (w - vw).max(0.0)));
        } else if ha.value() > (w - vw).max(0.0) {
            ha.set_value((w - vw).max(0.0));
        }
        if let Some(y) = y {
            va.set_value(y.clamp(0.0, (h - vh).max(0.0)));
        }
    }

    /// Called on every scroll/resize/zoom/mode change.
    pub fn after_viewport_change(&self) {
        {
            let mut st = self.state.borrow_mut();
            if st.doc.is_none() {
                return;
            }
            let mode = st.view.as_ref().map(|v| v.layout_mode).unwrap_or_default();
            if mode == LayoutMode::Continuous {
                let vr = self.view_rect();
                if let Some(p) = st.layout.page_at_y(vr.y + vr.h / 2.0) {
                    st.current = p;
                }
            }
        }
        self.request_visible();
        self.request_highlight_text();
        self.update_page_indicator();
        self.schedule_save();
        self.canvas.queue_draw();
    }

    pub fn page_label_text(&self) -> String {
        let st = self.state.borrow();
        match &st.doc {
            Some(d) => format!("Page {} of {}", st.current + 1, d.page_count),
            None => String::new(),
        }
    }

    pub fn update_page_indicator(&self) {
        let st = self.state.borrow();
        let Some(d) = &st.doc else { return };
        let label = d.label(st.current);
        let text = if d.labels.get(st.current).cloned().flatten().is_some() {
            format!("{label} ({} / {})", st.current + 1, d.page_count)
        } else {
            format!("{} / {}", st.current + 1, d.page_count)
        };
        self.page_button.set_label(&text);
        let bookmarked = st
            .bookmarks
            .iter()
            .any(|b| b.page_index as usize == self.bookmark_target_locked(&st));
        drop(st);
        self.bookmark_button.set_active(bookmarked);
        self.canvas
            .update_property(&[gtk::accessible::Property::Label(&self.page_label_text())]);
        self.sidebar_track_current();
    }

    // ------------------------------------------------------------------ progress

    pub fn schedule_save(&self) {
        let gen = {
            let mut st = self.state.borrow_mut();
            st.save_gen += 1;
            st.save_gen
        };
        let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
        glib::timeout_add_local_once(std::time::Duration::from_secs(1), move || {
            if let Some(r) = w.and_then(|w| w.upgrade()) {
                if r.state.borrow().save_gen == gen {
                    r.save_progress_now();
                }
            }
        });
    }

    pub fn save_progress_now(&self) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let pos = self.position();
        let st = self.state.borrow();
        let (Some(book), Some(doc), Some(view)) = (&st.book, &st.doc, &st.view) else {
            return;
        };
        let n = doc.page_count;
        let vr = self.view_rect();
        let last_visible = match view.layout_mode {
            LayoutMode::Continuous => vr.y + vr.h >= st.layout.height - 2.0,
            _ => st.layout.rects.get(n - 1).copied().flatten().is_some(),
        };
        let fraction =
            folio_core::progress::fraction(pos.page_index, pos.offset_in_page, n, last_visible);
        let id = book.id.clone();
        let mut v = view.clone();
        v.updated_at = folio_core::now_ms();
        drop(st);
        ctx.db.exec(move |l| {
            l.save_progress(&id, pos.page_index, pos.offset_in_page, fraction)?;
            l.put_view_state(&v)
        });
    }

    // ------------------------------------------------------------------ navigation

    fn push_history(&self) {
        let pos = self.position();
        self.state.borrow_mut().history.push_jump(pos);
    }

    /// Jump to a page (optionally to a PDF y coordinate), pushing history.
    pub fn go_to(&self, page: usize, pdf_y: Option<f64>, push: bool) {
        let Some(n) = self.state.borrow().doc.as_ref().map(|d| d.page_count) else {
            return;
        };
        let page = page.min(n - 1);
        if push {
            self.push_history();
        }
        let mode = self
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        if mode != LayoutMode::Continuous {
            self.turn_to(page);
            return;
        }
        let (rect, off) = {
            let st = self.state.borrow();
            let r = st.layout.rects[page];
            let off = pdf_y
                .map(|y| self.pdf_y_to_fraction(&st, page, y))
                .unwrap_or(0.0);
            (r, off)
        };
        if let Some(r) = rect {
            self.set_scroll(
                None,
                Some(r.y + off * r.h - if pdf_y.is_some() { 8.0 } else { 0.0 }),
            );
        }
        self.after_viewport_change();
    }

    fn pdf_y_to_fraction(&self, st: &State, page: usize, y: f64) -> f64 {
        let geo = st
            .texts
            .get(&page)
            .map(|t| t.geometry)
            .or_else(|| st.search.geoms.get(&page).copied());
        let (w, h) = st.doc.as_ref().unwrap().sizes[page];
        let dy = match geo {
            Some(g) if g.crop_box.is_some() => g.pdf_to_display(g.crop_box.unwrap().left, y).1,
            _ => h - y, // approximation until page geometry is known
        };
        let _ = w;
        let c = st.crop_for(page).unwrap_or(CropBox::FULL);
        (((dy / h) - c.y) / c.h).clamp(0.0, 1.0)
    }

    /// Paginated modes: show a page (its spread).
    pub fn turn_to(&self, page: usize) {
        let mut st = self.state.borrow_mut();
        let Some(n) = st.doc.as_ref().map(|d| d.page_count) else {
            return;
        };
        let page = page.min(n - 1);
        let mode = st.view.as_ref().map(|v| v.layout_mode).unwrap_or_default();
        let before = st.current;
        st.current = if mode == LayoutMode::Spread {
            let sp = layout::spreads(n, st.view.as_ref().unwrap().cover_offset);
            sp[layout::spread_index_of(&sp, page)].pages[0]
        } else {
            page
        };
        st.turn_started = Some(Instant::now());
        st.turn_preview_logged = false;
        st.overscroll = 0.0;
        st.selection = None;
        let changed = st.current != before;
        drop(st);
        if changed {
            self.start_turn_fade();
        }
        self.relayout();
        self.set_scroll(None, Some(0.0));
        self.after_viewport_change();
        self.log_turn_if_cached();
    }

    /// Fade-in of at most 150 ms on a paginated page turn (spec 2.3.1), off
    /// when `page_turn_animation` is off or the system asks for reduced
    /// motion (`gtk-enable-animations = false`, spec 2.12).
    fn start_turn_fade(&self) {
        let enabled = self.ctx().settings.borrow().page_turn_animation
            && gtk::Settings::default().is_none_or(|s| s.is_gtk_enable_animations());
        if !enabled {
            self.fade_start.set(None);
            return;
        }
        let first = self.fade_start.replace(Some(Instant::now())).is_none();
        if first {
            let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
            self.canvas.add_tick_callback(move |c, _| {
                let Some(r) = w.as_ref().and_then(|w| w.upgrade()) else {
                    return glib::ControlFlow::Break;
                };
                c.queue_draw();
                if r.turn_fade_alpha().is_none() {
                    r.fade_start.set(None);
                    return glib::ControlFlow::Break;
                }
                glib::ControlFlow::Continue
            });
        }
    }

    /// Current page opacity during a turn fade, or None when not fading.
    pub fn turn_fade_alpha(&self) -> Option<f32> {
        const FADE_MS: f64 = 120.0;
        let t = self.fade_start.get()?.elapsed().as_secs_f64() * 1000.0 / FADE_MS;
        if t >= 1.0 {
            return None;
        }
        // Ease-out from 35 % opacity.
        let e = 1.0 - (1.0 - t).powi(2);
        Some((0.35 + 0.65 * e) as f32)
    }

    /// PERF-4: when the target page is already rendered (prefetched), no
    /// render result arrives; measure until the next frame is painted.
    fn log_turn_if_cached(&self) {
        let hit = {
            let st = self.state.borrow();
            st.turn_started.is_some()
                && self
                    .visible_keys()
                    .iter()
                    .filter(|k| k.quality == 1)
                    .all(|k| st.cache.contains(k))
        };
        tracing::debug!(
            hit,
            page = self.state.borrow().current,
            sync_ms = self
                .state
                .borrow()
                .turn_started
                .map(|t| t.elapsed().as_secs_f64() * 1000.0),
            "page turn"
        );
        if !hit {
            return;
        }
        let Some(t) = self.state.borrow_mut().turn_started.take() else {
            return;
        };
        let Some(clock) = self.canvas.frame_clock() else {
            return;
        };
        let id: Rc<std::cell::Cell<Option<glib::SignalHandlerId>>> = Rc::default();
        let id2 = id.clone();
        let handler = clock.connect_after_paint(move |c| {
            crate::perf::log("page_turn", t);
            if let Some(h) = id2.take() {
                c.disconnect(h);
            }
        });
        id.set(Some(handler));
    }

    pub fn next_page(&self, dir: i32) {
        let st = self.state.borrow();
        let Some(d) = &st.doc else { return };
        let n = d.page_count;
        let view = st.view.clone().unwrap();
        let cur = st.current;
        drop(st);
        match view.layout_mode {
            LayoutMode::Spread => {
                let sp = layout::spreads(n, view.cover_offset);
                let i = layout::spread_index_of(&sp, cur) as i64 + dir as i64;
                if i >= 0 && (i as usize) < sp.len() {
                    self.turn_to(sp[i as usize].pages[0]);
                }
            }
            _ => {
                let p = cur as i64 + dir as i64;
                if p >= 0 && (p as usize) < n {
                    if view.layout_mode == LayoutMode::Continuous {
                        self.go_to(p as usize, None, false);
                    } else {
                        self.turn_to(p as usize);
                    }
                }
            }
        }
    }

    /// "Next screen": 90% viewport in continuous mode; a page/spread otherwise.
    pub fn next_screen(&self, dir: i32) {
        let mode = self
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        if mode == LayoutMode::Continuous {
            let (_, vh) = self.viewport();
            self.scroll_by(dir as f64 * vh * 0.9);
        } else {
            self.next_page(dir);
        }
    }

    pub fn scroll_by(&self, dy: f64) {
        let va = self.scroller.vadjustment();
        va.set_value((va.value() + dy).clamp(0.0, (va.upper() - va.page_size()).max(0.0)));
    }

    pub fn first_last(&self, last: bool) {
        let n = self
            .state
            .borrow()
            .doc
            .as_ref()
            .map(|d| d.page_count)
            .unwrap_or(0);
        if n == 0 {
            return;
        }
        let mode = self
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        if last && mode == LayoutMode::Continuous {
            self.push_history();
            let h = self.state.borrow().layout.height;
            self.set_scroll(None, Some(h));
            self.after_viewport_change();
        } else {
            self.go_to(if last { n - 1 } else { 0 }, None, true);
        }
    }

    pub fn history_nav(&self, forward: bool) {
        let cur = self.position();
        let target = {
            let mut st = self.state.borrow_mut();
            if forward {
                st.history.forward(cur)
            } else {
                st.history.back(cur)
            }
        };
        if let Some(p) = target {
            let mode = self
                .state
                .borrow()
                .view
                .as_ref()
                .map(|v| v.layout_mode)
                .unwrap_or_default();
            if mode == LayoutMode::Continuous {
                self.restore_position(p);
            } else {
                self.turn_to(p.page_index);
            }
        }
    }

    /// Go to page from user input: exact label match first, then number (spec 2.5).
    pub fn go_to_input(&self, input: &str) -> bool {
        let input = input.trim();
        let target = {
            let st = self.state.borrow();
            let Some(d) = &st.doc else { return false };
            let by_label = d.labels.iter().position(|l| l.as_deref() == Some(input));
            by_label.or_else(|| {
                input
                    .parse::<usize>()
                    .ok()
                    .filter(|&n| n >= 1 && n <= d.page_count)
                    .map(|n| n - 1)
            })
        };
        match target {
            Some(p) => {
                self.go_to(p, None, true);
                true
            }
            None => false,
        }
    }

    // ------------------------------------------------------------------ view changes

    pub fn modify_view(&self, f: impl FnOnce(&mut ViewState)) {
        if !self.is_open() {
            return;
        }
        let pos = self.position();
        {
            let mut st = self.state.borrow_mut();
            let Some(v) = st.view.as_mut() else { return };
            f(v);
            v.updated_at = folio_core::now_ms();
            st.selection = None;
        }
        self.relayout();
        self.restore_position(pos);
        self.schedule_save();
    }

    pub fn set_layout_mode(&self, m: LayoutMode) {
        self.modify_view(|v| v.layout_mode = m);
    }

    pub fn set_zoom(&self, mode: ZoomMode, scale: Option<f64>, anchor: Option<(f64, f64)>) {
        if !self.is_open() {
            return;
        }
        // Anchor: viewport-relative point; keep the content under it fixed (spec 2.3.2).
        let (vw, vh) = self.viewport();
        let (ax, ay) = anchor.unwrap_or((vw / 2.0, vh / 2.0));
        let vr = self.view_rect();
        let (dx, dy) = (vr.x + ax, vr.y + ay);
        let anchor_page = {
            let st = self.state.borrow();
            st.layout
                .page_at(dx, dy)
                .or_else(|| st.layout.page_at_y(dy))
                .and_then(|p| st.layout.rects[p].map(|r| (p, (dx - r.x) / r.w, (dy - r.y) / r.h)))
        };
        {
            let mut st = self.state.borrow_mut();
            let cur_scale = st.layout.scale;
            let v = st.view.as_mut().unwrap();
            v.zoom_mode = mode;
            if mode == ZoomMode::Custom {
                v.zoom_scale = scale
                    .unwrap_or(cur_scale)
                    .clamp(layout::MIN_ZOOM, layout::MAX_ZOOM);
            }
            v.updated_at = folio_core::now_ms();
        }
        self.relayout();
        if let Some((p, fx, fy)) = anchor_page {
            let r = self.state.borrow().layout.rects[p];
            if let Some(r) = r {
                self.set_scroll(Some(r.x + fx * r.w - ax), Some(r.y + fy * r.h - ay));
            }
        }
        self.after_viewport_change();
    }

    pub fn zoom_step(&self, inc: bool) {
        let s = self.state.borrow().layout.scale;
        let ns = if inc {
            layout::zoom_in(s)
        } else {
            layout::zoom_out(s)
        };
        self.set_zoom(ZoomMode::Custom, Some(ns), None);
    }

    pub fn toggle_crop(self: &Rc<Self>) {
        let now = self.state.borrow().view.as_ref().map(|v| v.crop_mode);
        match now {
            Some(CropMode::None) => {
                self.modify_view(|v| v.crop_mode = CropMode::Auto);
                self.maybe_start_autocrop();
            }
            Some(_) => self.modify_view(|v| v.crop_mode = CropMode::None),
            None => {}
        }
    }

    fn maybe_start_autocrop(self: &Rc<Self>) {
        let (need, handle, n, session) = {
            let st = self.state.borrow();
            let Some(v) = &st.view else { return };
            let Some(d) = &st.doc else { return };
            (
                v.crop_mode == CropMode::Auto && v.crop_odd.is_none() && v.crop_even.is_none(),
                d.handle,
                d.page_count,
                st.session,
            )
        };
        if !need {
            return;
        }
        let ac = std::sync::Arc::new(std::sync::Mutex::new(
            folio_render::analysis::AutoCrop::new(n),
        ));
        submit_crop_step(
            self.ctx().render.clone(),
            self.tx.clone(),
            ac,
            handle,
            session,
        );
    }

    fn on_crop_done(&self, odd: Option<CropBox>, even: Option<CropBox>) {
        if odd.is_none() && even.is_none() {
            return;
        }
        // Switch smoothly keeping the reading position (spec 2.3.3 step 9).
        self.modify_view(|v| {
            v.crop_odd = odd;
            v.crop_even = even;
        });
        self.save_progress_now();
    }

    pub fn theme_changed(&self) {
        self.refresh_theme_state();
        self.request_visible();
        self.canvas.queue_draw();
        self.sidebar.thumbs_refresh();
    }

    fn refresh_theme_state(&self) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let s = ctx.settings.borrow().clone();
        let eff = ctx.effective_theme();
        let mut st = self.state.borrow_mut();
        st.pixel_theme = match eff {
            "sepia" => PixelTheme::Sepia,
            "dark" => match s.dark_page_mode.as_str() {
                "dim" => PixelTheme::Dim,
                "off" => PixelTheme::None,
                _ => PixelTheme::Invert,
            },
            _ => PixelTheme::None,
        };
        let scanned = st.book.as_ref().is_some_and(|b| b.is_scanned);
        st.preserve_images =
            st.pixel_theme == PixelTheme::Invert && s.dark_preserve_images && !scanned;
    }

    // ------------------------------------------------------------------ bookmarks

    fn bookmark_target_locked(&self, st: &State) -> usize {
        // Spread: left page (or right if the left is empty) (spec 2.7).
        let mut pages: Vec<usize> = st
            .layout
            .rects
            .iter()
            .enumerate()
            .filter(|(_, r)| r.is_some())
            .map(|(i, _)| i)
            .collect();
        if st.view.as_ref().map(|v| v.layout_mode) == Some(LayoutMode::Spread) && !pages.is_empty()
        {
            pages.sort();
            return pages[0];
        }
        st.current
    }

    pub fn toggle_bookmark(self: &Rc<Self>) {
        let (id, page, title) = {
            let st = self.state.borrow();
            let (Some(b), Some(d)) = (&st.book, &st.doc) else {
                return;
            };
            let page = self.bookmark_target_locked(&st);
            let chapter = sidebar::chapter_for(&d.outline, page).map(|o| o.title.clone());
            (
                b.id.clone(),
                page,
                chapter.unwrap_or_else(|| format!("Page {}", d.label(page))),
            )
        };
        let r = self.clone();
        glib::spawn_future_local(async move {
            let ctx = r.ctx();
            if ctx.db.read_only {
                ctx.toast("Library is read-only");
                return;
            }
            let id2 = id.clone();
            let list = ctx
                .db
                .call(move |l| {
                    let _ = l.toggle_bookmark(&id2, page, &title);
                    l.bookmarks(&id2, false).unwrap_or_default()
                })
                .await;
            if r.state.borrow().book.as_ref().map(|b| b.id.as_str()) == Some(id.as_str()) {
                r.state.borrow_mut().bookmarks = list;
                r.sidebar_bookmarks();
                r.update_page_indicator();
                r.canvas.queue_draw();
            }
        });
    }
}

fn submit_crop_step(
    render: folio_render::RenderHandle,
    tx: async_channel::Sender<Msg>,
    ac: std::sync::Arc<std::sync::Mutex<folio_render::analysis::AutoCrop>>,
    handle: DocHandle,
    session: u64,
) {
    let r2 = render.clone();
    render.submit(Job::new(Priority::Analysis, move |b| {
        let done = ac.lock().unwrap().step(b, handle);
        match done {
            Some((odd, even)) => {
                let _ = tx.send_blocking(Msg::CropDone { session, odd, even });
            }
            None => submit_crop_step(r2, tx, ac, handle, session),
        }
    }));
}
