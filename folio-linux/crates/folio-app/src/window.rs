//! Main window: NavigationView (library ↔ reader), shared app context.

use crate::db::Db;
use crate::library::LibraryView;
use crate::reader::Reader;
use adw::prelude::*;
use folio_core::settings::Settings;
use folio_render::pdfium_backend::PdfiumBackend;
use folio_render::{PdfBackend, RenderHandle, RenderThread};
use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;

pub struct Ctx {
    pub window: adw::ApplicationWindow,
    pub nav: adw::NavigationView,
    pub toasts: adw::ToastOverlay,
    pub db: Db,
    pub render: RenderHandle,
    _render_thread: RenderThread,
    pub settings: RefCell<Settings>,
    pub library: RefCell<Option<Rc<LibraryView>>>,
    pub reader: RefCell<Option<Rc<Reader>>>,
    pub library_page: adw::NavigationPage,
    pub reader_page: adw::NavigationPage,
    last_toast: RefCell<Option<adw::Toast>>,
    /// One-shot hand-off of a password the user just typed during import to
    /// the open that immediately follows (book_id, password). Never persisted
    /// (spec 2.12: "the password is not saved"); consumed by the next open.
    pub handoff_password: RefCell<Option<(String, String)>>,
}

impl Ctx {
    pub fn new(app: &adw::Application) -> anyhow::Result<Rc<Self>> {
        let db = Db::open()?;
        let rt = RenderThread::spawn(|| {
            PdfiumBackend::new().map(|b| Box::new(b) as Box<dyn PdfBackend>)
        })
        .map_err(|e| anyhow::anyhow!(e))?;
        let window = adw::ApplicationWindow::builder()
            .application(app)
            .title("Folio")
            .default_width(1100)
            .default_height(780)
            .build();
        restore_geometry(&window);
        let nav = adw::NavigationView::new();
        let toasts = adw::ToastOverlay::new();
        toasts.set_child(Some(&nav));
        window.set_content(Some(&toasts));
        let library_page = adw::NavigationPage::builder()
            .title("Library")
            .tag("library")
            .build();
        let reader_page = adw::NavigationPage::builder()
            .title("Folio")
            .tag("reader")
            .build();
        nav.add(&library_page);

        let settings = futures_block(&db, |l| l.settings().unwrap_or_default());
        let ctx = Rc::new(Ctx {
            window,
            nav,
            toasts,
            render: rt.handle(),
            _render_thread: rt,
            db,
            settings: RefCell::new(settings),
            library: RefCell::new(None),
            reader: RefCell::new(None),
            library_page,
            reader_page,
            last_toast: RefCell::new(None),
            handoff_password: RefCell::new(None),
        });
        let lib = LibraryView::new(&ctx);
        ctx.library_page.set_child(Some(&lib.widget));
        *ctx.library.borrow_mut() = Some(lib);
        let reader = Reader::new(&ctx);
        ctx.reader_page.set_child(Some(&reader.widget));
        *ctx.reader.borrow_mut() = Some(reader);
        crate::actions::install(&ctx);
        ctx.apply_theme();
        if let Some(e) = &ctx.db.migration_error {
            ctx.toast(&format!(
                "Database upgrade failed; running read-only (backup saved). {e}"
            ));
        }
        // Drag and drop of PDF files onto the window (spec 2.2).
        let drop = gtk::DropTarget::new(gdk_file_list_type(), gtk::gdk::DragAction::COPY);
        let w = Rc::downgrade(&ctx);
        drop.connect_drop(move |_, value, _, _| {
            let (Some(ctx), Ok(list)) = (w.upgrade(), value.get::<gtk::gdk::FileList>()) else {
                return false;
            };
            let paths: Vec<PathBuf> = list.files().iter().filter_map(|f| f.path()).collect();
            ctx.import_paths(paths, false);
            true
        });
        ctx.window.add_controller(drop);
        // Save progress on focus loss / close (spec 2.5).
        let w = Rc::downgrade(&ctx);
        ctx.window.connect_is_active_notify(move |win| {
            if !win.is_active() {
                if let Some(r) = w.upgrade().and_then(|c| c.reader.borrow().clone()) {
                    r.save_progress_now();
                }
            }
        });
        let w = Rc::downgrade(&ctx);
        ctx.window.connect_close_request(move |win| {
            save_geometry(win);
            if let Some(c) = w.upgrade() {
                if let Some(r) = c.reader.borrow().clone() {
                    r.close_book(true);
                }
                // Barrier: wait for queued DB writes (progress) before exit.
                c.db.exec_blocking(|_| {});
            }
            glib::Propagation::Proceed
        });
        let w = Rc::downgrade(&ctx);
        adw::StyleManager::default().connect_dark_notify(move |_| {
            if let Some(c) = w.upgrade() {
                c.apply_theme();
            }
        });
        ctx.restore_session();
        Ok(ctx)
    }

    /// Show a transient message; a newer toast replaces the previous one
    /// instead of queueing behind it (e.g. repeated theme cycling).
    pub fn toast(&self, msg: &str) {
        self.show_toast(
            adw::Toast::builder()
                .title(glib::markup_escape_text(msg).as_str())
                .timeout(4)
                .build(),
        );
    }

    /// Show a prepared toast (e.g. with an Undo button), replacing the previous one.
    pub fn show_toast(&self, t: adw::Toast) {
        if let Some(old) = self.last_toast.replace(Some(t.clone())) {
            old.dismiss();
        }
        self.toasts.add_toast(t);
    }

    pub fn error_dialog(&self, heading: &str, body: &str) {
        let d = adw::AlertDialog::new(Some(heading), Some(body));
        d.add_response("ok", "OK");
        d.present(Some(&self.window));
    }

    pub fn reader(&self) -> Rc<Reader> {
        self.reader.borrow().clone().unwrap()
    }
    pub fn library(&self) -> Rc<LibraryView> {
        self.library.borrow().clone().unwrap()
    }

    pub fn show_library(&self) {
        self.reader().close_book(true);
        self.nav.pop_to_tag("library");
        self.library().refresh();
    }

    pub fn show_reader(&self) {
        if self.nav.visible_page().and_then(|p| p.tag()).as_deref() != Some("reader") {
            self.nav.push(&self.reader_page);
        }
    }

    /// Effective theme name: light / sepia / dark.
    pub fn effective_theme(&self) -> &'static str {
        match self.settings.borrow().theme.as_str() {
            "light" => "light",
            "sepia" => "sepia",
            "dark" => "dark",
            _ => {
                if adw::StyleManager::default().is_dark() {
                    "dark"
                } else {
                    "light"
                }
            }
        }
    }

    pub fn apply_theme(&self) {
        let theme = self.settings.borrow().theme.clone();
        let sm = adw::StyleManager::default();
        sm.set_color_scheme(match theme.as_str() {
            "light" | "sepia" => adw::ColorScheme::ForceLight,
            "dark" => adw::ColorScheme::ForceDark,
            _ => adw::ColorScheme::Default,
        });
        let eff = self.effective_theme();
        for c in ["folio-light", "folio-sepia", "folio-dark"] {
            self.window.remove_css_class(c);
        }
        self.window.add_css_class(&format!("folio-{eff}"));
        if let Some(r) = self.reader.borrow().clone() {
            r.theme_changed();
        }
    }

    pub fn save_settings(&self) {
        let s = self.settings.borrow().clone();
        self.db.exec(move |l| l.save_settings(&s));
    }

    /// Open paths from the command line / Open dialog: import, then open the last one.
    pub fn open_paths(self: &Rc<Self>, paths: Vec<PathBuf>) {
        self.import_paths(paths, true);
    }

    pub fn import_paths(self: &Rc<Self>, paths: Vec<PathBuf>, open_last: bool) {
        crate::library::import::start(self, paths, open_last);
    }

    fn restore_session(self: &Rc<Self>) {
        if !self.settings.borrow().restore_session || std::env::var("FOLIO_TEST_IMPORT").is_ok() {
            return;
        }
        let ctx = self.clone();
        glib::spawn_future_local(async move {
            let last: Option<String> = ctx
                .db
                .call(|l| {
                    l.get_setting_raw("last_session_book")
                        .ok()
                        .flatten()
                        .and_then(|v| serde_json::from_str(&v).ok())
                })
                .await;
            if let Some(id) = last.filter(|s: &String| !s.is_empty()) {
                ctx.reader().open_book_id(&id);
            }
        });
    }
}

fn gdk_file_list_type() -> glib::Type {
    gtk::gdk::FileList::static_type()
}

/// Synchronous DB read during startup.
fn futures_block<R: Send + 'static>(
    db: &Db,
    f: impl FnOnce(&mut folio_core::db::Library) -> R + Send + 'static,
) -> R {
    let ctx = glib::MainContext::default();
    ctx.block_on(db.call(f))
}

/// Device-local UI state (window geometry, library view/sort) lives in
/// GSettings; installed schema only: running from `cargo run` without the
/// compiled schema simply skips it.
pub fn ui_settings() -> Option<gio::Settings> {
    let src = gio::SettingsSchemaSource::default()?;
    src.lookup(crate::application::APP_ID, true)?;
    Some(gio::Settings::new(crate::application::APP_ID))
}

fn restore_geometry(win: &adw::ApplicationWindow) {
    if let Some(s) = ui_settings() {
        win.set_default_size(
            s.int("window-width").max(360),
            s.int("window-height").max(360),
        );
        if s.boolean("window-maximized") {
            win.maximize();
        }
    }
}

fn save_geometry(win: &adw::ApplicationWindow) {
    if let Some(s) = ui_settings() {
        let (w, h) = win.default_size();
        let _ = s.set_int("window-width", w);
        let _ = s.set_int("window-height", h);
        let _ = s.set_boolean("window-maximized", win.is_maximized());
    }
}
