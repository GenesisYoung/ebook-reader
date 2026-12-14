//! Application: single instance, HANDLES_OPEN, accelerators (spec 2.8 / 5.9 / 5.10).

use crate::window::Ctx;
use adw::prelude::*;
use std::cell::RefCell;
use std::rc::Rc;

pub const APP_ID: &str = "dev.genesisyoung.Folio";

pub struct FolioApplication {
    app: adw::Application,
}

/// (action, accelerators) — Linux column of spec 2.8.
pub const ACCELS: &[(&str, &[&str])] = &[
    ("app.quit", &["<Ctrl>q"]),
    ("win.open", &["<Ctrl>o"]),
    ("win.import-folder", &["<Ctrl><Shift>o"]),
    ("win.library", &["<Ctrl><Shift>l"]),
    ("win.close", &["<Ctrl>w"]),
    ("win.preferences", &["<Ctrl>comma"]),
    ("win.shortcuts", &["<Ctrl>question"]),
    ("win.export-markdown", &["<Ctrl><Shift>e"]),
    ("win.first-page", &["<Ctrl>Home"]),
    ("win.last-page", &["<Ctrl>End"]),
    ("win.go-to-page", &["<Ctrl>l"]),
    ("win.back", &["<Alt>Left"]),
    ("win.forward", &["<Alt>Right"]),
    ("win.layout-single", &["<Ctrl>1"]),
    ("win.layout-spread", &["<Ctrl>2"]),
    ("win.layout-continuous", &["<Ctrl>3"]),
    ("win.toggle-cover-offset", &["<Ctrl><Alt>2"]),
    (
        "win.zoom-in",
        &["<Ctrl>plus", "<Ctrl>equal", "<Ctrl>KP_Add"],
    ),
    ("win.zoom-out", &["<Ctrl>minus", "<Ctrl>KP_Subtract"]),
    ("win.zoom-reset", &["<Ctrl>0"]),
    ("win.fit-width", &["<Ctrl>8"]),
    ("win.fit-page", &["<Ctrl>9"]),
    ("win.toggle-crop", &["<Ctrl><Alt>c"]),
    ("win.rotate-left", &["<Ctrl>Left"]),
    ("win.rotate-right", &["<Ctrl>Right"]),
    ("win.fullscreen", &["F11"]),
    ("win.focus-mode", &["<Shift>F11"]),
    ("win.cycle-theme", &["<Ctrl><Shift>t"]),
    ("win.toggle-sidebar", &["F9"]),
    ("win.sidebar-outline", &["<Ctrl><Alt>1"]),
    ("win.sidebar-thumbnails", &["<Ctrl><Alt>3"]),
    ("win.sidebar-annotations", &["<Ctrl><Alt>4"]),
    ("win.search", &["<Ctrl>f"]),
    ("win.search-next", &["<Ctrl>g"]),
    ("win.search-prev", &["<Ctrl><Shift>g"]),
    ("win.copy", &["<Ctrl>c"]),
    ("win.bookmark", &["<Ctrl>d"]),
    ("win.highlight", &["<Ctrl><Shift>h"]),
    ("win.add-note", &["<Ctrl><Shift>n"]),
];

impl FolioApplication {
    pub fn new() -> Self {
        let app = adw::Application::builder()
            .application_id(APP_ID)
            .flags(gio::ApplicationFlags::HANDLES_OPEN)
            .build();
        let ctx: Rc<RefCell<Option<Rc<Ctx>>>> = Rc::default();

        app.connect_startup(|app| {
            let css = gtk::CssProvider::new();
            css.load_from_string(include_str!("style.css"));
            if let Some(d) = gtk::gdk::Display::default() {
                gtk::style_context_add_provider_for_display(
                    &d,
                    &css,
                    gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
                );
            }
            for (action, accels) in ACCELS {
                app.set_accels_for_action(action, accels);
            }
            let quit = gio::SimpleAction::new("quit", None);
            let a = app.clone();
            quit.connect_activate(move |_, _| {
                for w in a.windows() {
                    w.close();
                }
            });
            app.add_action(&quit);
        });

        let c = ctx.clone();
        app.connect_activate(move |app| {
            let Some(ctx) = ensure_window(app, &c) else {
                return;
            };
            ctx.window.present();
            if let Ok(p) = std::env::var("FOLIO_TEST_IMPORT") {
                ctx.open_paths(vec![std::path::PathBuf::from(p)]);
            }
        });

        let c = ctx.clone();
        app.connect_open(move |app, files, _| {
            let Some(ctx) = ensure_window(app, &c) else {
                return;
            };
            ctx.window.present();
            let paths = files.iter().filter_map(|f| f.path()).collect();
            ctx.open_paths(paths);
        });
        FolioApplication { app }
    }

    pub fn run(&self) -> glib::ExitCode {
        self.app.run()
    }
}

fn ensure_window(app: &adw::Application, slot: &Rc<RefCell<Option<Rc<Ctx>>>>) -> Option<Rc<Ctx>> {
    if let Some(c) = slot.borrow().as_ref() {
        return Some(c.clone());
    }
    match Ctx::new(app) {
        Ok(ctx) => {
            *slot.borrow_mut() = Some(ctx.clone());
            Some(ctx)
        }
        Err(e) => {
            // e.g. libpdfium.so missing: show a clear error (spec 5.2).
            tracing::error!("startup failed: {e:#}");
            let w = adw::ApplicationWindow::builder()
                .application(app)
                .default_width(560)
                .default_height(320)
                .title("Folio")
                .build();
            let page = adw::StatusPage::builder()
                .icon_name("dialog-error-symbolic")
                .title("Folio cannot start")
                .description(glib::markup_escape_text(&format!("{e:#}")).as_str())
                .build();
            w.set_content(Some(&page));
            w.present();
            None
        }
    }
}
