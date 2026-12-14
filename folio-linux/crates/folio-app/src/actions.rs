//! Window actions (spec 5.9): every command is a gio::SimpleAction.

use crate::window::Ctx;
use adw::prelude::*;
use folio_core::models::{LayoutMode, ZoomMode};
use std::rc::Rc;

fn add(ctx: &Rc<Ctx>, name: &str, f: impl Fn(&Rc<Ctx>) + 'static) {
    let a = gio::SimpleAction::new(name, None);
    let w = Rc::downgrade(ctx);
    a.connect_activate(move |_, _| {
        if let Some(c) = w.upgrade() {
            f(&c);
        }
    });
    ctx.window.add_action(&a);
}

/// Reader actions only act when a book is open.
fn add_r(ctx: &Rc<Ctx>, name: &str, f: impl Fn(&Rc<crate::reader::Reader>) + 'static) {
    add(ctx, name, move |c| {
        let r = c.reader();
        if r.is_open() {
            f(&r);
        }
    });
}

pub fn install(ctx: &Rc<Ctx>) {
    add(ctx, "open", |c| {
        crate::library::import::open_dialog(c, false)
    });
    add(ctx, "import-folder", |c| {
        crate::library::import::open_dialog(c, true)
    });
    add(ctx, "library", |c| c.show_library());
    add(ctx, "close", |c| {
        if c.reader().is_open() {
            c.show_library();
        } else {
            c.window.close();
        }
    });
    add(ctx, "preferences", crate::library::prefs::show);
    add(ctx, "shortcuts", show_shortcuts);
    add_r(ctx, "export-markdown", |r| {
        crate::library::export::markdown(&r.ctx())
    });
    add_r(ctx, "export-pdf", |r| {
        crate::library::export::annotated_pdf(&r.ctx())
    });
    add_r(ctx, "first-page", |r| r.first_last(false));
    add_r(ctx, "last-page", |r| r.first_last(true));
    add_r(ctx, "go-to-page", |r| {
        r.page_button.popup();
        r.page_entry.grab_focus();
    });
    add_r(ctx, "back", |r| r.history_nav(false));
    add_r(ctx, "forward", |r| r.history_nav(true));
    add_r(ctx, "layout-single", |r| {
        r.set_layout_mode(LayoutMode::Single)
    });
    add_r(ctx, "layout-spread", |r| {
        r.set_layout_mode(LayoutMode::Spread)
    });
    add_r(ctx, "layout-continuous", |r| {
        r.set_layout_mode(LayoutMode::Continuous)
    });
    add_r(ctx, "toggle-cover-offset", |r| {
        r.modify_view(|v| v.cover_offset = !v.cover_offset)
    });
    add_r(ctx, "zoom-in", |r| r.zoom_step(true));
    add_r(ctx, "zoom-out", |r| r.zoom_step(false));
    add_r(ctx, "zoom-reset", |r| {
        r.set_zoom(ZoomMode::Custom, Some(1.0), None)
    });
    add_r(ctx, "fit-width", |r| {
        r.set_zoom(ZoomMode::FitWidth, None, None)
    });
    add_r(ctx, "fit-page", |r| {
        r.set_zoom(ZoomMode::FitPage, None, None)
    });
    add_r(ctx, "toggle-crop", |r| r.toggle_crop());
    add_r(ctx, "manual-crop", |r| r.manual_crop_dialog());
    add_r(ctx, "rotate-left", |r| {
        r.ctx()
            .toast("Page rotation is not available yet (planned for M3)")
    });
    add_r(ctx, "rotate-right", |r| {
        r.ctx()
            .toast("Page rotation is not available yet (planned for M3)")
    });
    add(ctx, "fullscreen", |c| {
        let r = c.reader();
        r.set_fullscreen(!c.window.is_fullscreen());
    });
    add_r(ctx, "focus-mode", |r| r.set_focus_mode(!r.focus_mode.get()));
    add(ctx, "cycle-theme", |c| {
        let next = match c.effective_theme() {
            "light" => "sepia",
            "sepia" => "dark",
            _ => "light",
        };
        c.settings.borrow_mut().theme = next.into();
        c.save_settings();
        c.apply_theme();
        c.toast(&format!("Theme: {}", next[..1].to_uppercase() + &next[1..]));
    });
    add_r(ctx, "toggle-sidebar", |r| {
        r.split.set_show_sidebar(!r.split.shows_sidebar())
    });
    for (name, page) in [
        ("sidebar-outline", "outline"),
        ("sidebar-thumbnails", "thumbnails"),
        ("sidebar-annotations", "annotations"),
    ] {
        add_r(ctx, name, move |r| {
            r.split.set_show_sidebar(true);
            r.sidebar.stack.set_visible_child_name(page);
            r.sidebar_track_current();
        });
    }
    add_r(ctx, "search", |r| {
        r.search_bar.set_search_mode(true);
        r.search_entry.grab_focus();
    });
    add_r(ctx, "search-next", |r| r.search_step(1));
    add_r(ctx, "search-prev", |r| r.search_step(-1));
    add(ctx, "copy", |c| {
        // Let focused text widgets copy normally.
        if let Some(f) = gtk::prelude::GtkWindowExt::focus(&c.window) {
            if f.is::<gtk::Text>() || f.is::<gtk::TextView>() || f.is::<gtk::Label>() {
                let _ = f.activate_action("clipboard.copy", None);
                return;
            }
        }
        let r = c.reader();
        if let Some(t) = r.selected_text() {
            c.window.clipboard().set_text(&t);
        }
    });
    add_r(ctx, "bookmark", |r| r.toggle_bookmark());
    add_r(ctx, "highlight", |r| r.highlight_selection(None, None));
    add_r(ctx, "add-note", |r| r.add_note_to_selection());
    let esc = gio::SimpleAction::new("escape", None);
    let w = Rc::downgrade(ctx);
    esc.connect_activate(move |_, _| {
        if let Some(c) = w.upgrade() {
            c.reader().escape();
        }
    });
    ctx.window.add_action(&esc);
    // Escape handled by a window-level shortcut so entries/dialogs keep their own Escape first.
    let sc = gtk::ShortcutController::new();
    sc.set_scope(gtk::ShortcutScope::Local);
    sc.add_shortcut(gtk::Shortcut::new(
        gtk::ShortcutTrigger::parse_string("Escape"),
        Some(gtk::NamedAction::new("win.escape")),
    ));
    ctx.reader().widget.add_controller(sc);

    // Go-to-page entry
    let r = ctx.reader();
    let w = Rc::downgrade(&r);
    r.page_entry.connect_activate(move |e| {
        let Some(r) = w.upgrade() else { return };
        if r.go_to_input(&e.text()) {
            e.remove_css_class("error");
            e.set_text("");
            r.page_button.popdown();
            r.canvas.grab_focus();
        } else {
            e.add_css_class("error");
            r.ctx().toast("No such page");
        }
    });
    let w = Rc::downgrade(&r);
    r.bookmark_button.connect_clicked(move |b| {
        let Some(r) = w.upgrade() else { return };
        // The toggle state is driven by update_page_indicator; act on click only.
        let target = !b.is_active();
        let _ = target;
        r.toggle_bookmark();
    });
}

const SHORTCUTS_UI: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<interface>
  <object class="GtkShortcutsWindow" id="win">
    <property name="modal">1</property>
    <child>
      <object class="GtkShortcutsSection">
        <property name="section-name">main</property>
        <child><object class="GtkShortcutsGroup"><property name="title">File and Window</property>
          <child><object class="GtkShortcutsShortcut"><property name="title">Open file</property><property name="accelerator">&lt;Ctrl&gt;o</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Import folder</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;o</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Back to library</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;l</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Close book / window</property><property name="accelerator">&lt;Ctrl&gt;w</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Quit</property><property name="accelerator">&lt;Ctrl&gt;q</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Preferences</property><property name="accelerator">&lt;Ctrl&gt;comma</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Export annotations (Markdown)</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;e</property></object></child>
        </object></child>
        <child><object class="GtkShortcutsGroup"><property name="title">Page Turning</property>
          <child><object class="GtkShortcutsShortcut"><property name="title">Next page / screen</property><property name="accelerator">Right space Page_Down</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Previous page / screen</property><property name="accelerator">Left &lt;Shift&gt;space Page_Up</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">First / last page</property><property name="accelerator">Home End</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Go to page</property><property name="accelerator">&lt;Ctrl&gt;l</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Back / forward</property><property name="accelerator">&lt;Alt&gt;Left &lt;Alt&gt;Right</property></object></child>
        </object></child>
        <child><object class="GtkShortcutsGroup"><property name="title">View</property>
          <child><object class="GtkShortcutsShortcut"><property name="title">Single / spread / continuous</property><property name="accelerator">&lt;Ctrl&gt;1 &lt;Ctrl&gt;2 &lt;Ctrl&gt;3</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Show cover separately</property><property name="accelerator">&lt;Ctrl&gt;&lt;Alt&gt;2</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Zoom in / out / 100%</property><property name="accelerator">&lt;Ctrl&gt;plus &lt;Ctrl&gt;minus &lt;Ctrl&gt;0</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Fit width / fit page</property><property name="accelerator">&lt;Ctrl&gt;8 &lt;Ctrl&gt;9</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Toggle auto crop</property><property name="accelerator">&lt;Ctrl&gt;&lt;Alt&gt;c</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Full screen / focus mode</property><property name="accelerator">F11 &lt;Shift&gt;F11</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Cycle theme</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;t</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Sidebar / contents / pages / bookmarks</property><property name="accelerator">F9 &lt;Ctrl&gt;&lt;Alt&gt;1 &lt;Ctrl&gt;&lt;Alt&gt;3 &lt;Ctrl&gt;&lt;Alt&gt;4</property></object></child>
        </object></child>
        <child><object class="GtkShortcutsGroup"><property name="title">Search and Annotations</property>
          <child><object class="GtkShortcutsShortcut"><property name="title">Search</property><property name="accelerator">&lt;Ctrl&gt;f</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Next / previous result</property><property name="accelerator">&lt;Ctrl&gt;g &lt;Ctrl&gt;&lt;Shift&gt;g</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Copy selected text</property><property name="accelerator">&lt;Ctrl&gt;c</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Add / remove bookmark</property><property name="accelerator">&lt;Ctrl&gt;d</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Highlight selection (default color)</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;h</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Highlight selection in color 1–5</property><property name="accelerator">1 2 3 4 5</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Add note to selection / highlight</property><property name="accelerator">&lt;Ctrl&gt;&lt;Shift&gt;n</property></object></child>
          <child><object class="GtkShortcutsShortcut"><property name="title">Delete selected highlight</property><property name="accelerator">Delete</property></object></child>
        </object></child>
      </object>
    </child>
  </object>
</interface>"#;

fn show_shortcuts(ctx: &Rc<Ctx>) {
    let b = gtk::Builder::from_string(SHORTCUTS_UI);
    let w: gtk::ShortcutsWindow = b.object("win").unwrap();
    w.set_transient_for(Some(&ctx.window));
    w.present();
}
