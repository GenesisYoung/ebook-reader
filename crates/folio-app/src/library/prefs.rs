//! Preferences dialog (spec 2.11). Values live in the `settings` table.

use crate::window::Ctx;
use adw::prelude::*;
use std::rc::Rc;

fn combo(
    title: &str,
    items: &[(&str, &str)],
    current: &str,
    on: impl Fn(&str) + 'static,
) -> adw::ComboRow {
    let labels: Vec<&str> = items.iter().map(|i| i.1).collect();
    let row = adw::ComboRow::builder()
        .title(title)
        .model(&gtk::StringList::new(&labels))
        .build();
    row.set_selected(items.iter().position(|i| i.0 == current).unwrap_or(0) as u32);
    let keys: Vec<String> = items.iter().map(|i| i.0.to_string()).collect();
    row.connect_selected_notify(move |r| on(&keys[r.selected() as usize]));
    row
}

fn switch(title: &str, v: bool, on: impl Fn(bool) + 'static) -> adw::SwitchRow {
    let row = adw::SwitchRow::builder().title(title).active(v).build();
    row.connect_active_notify(move |r| on(r.is_active()));
    row
}

fn spin(
    title: &str,
    v: u32,
    lo: f64,
    hi: f64,
    step: f64,
    on: impl Fn(u32) + 'static,
) -> adw::SpinRow {
    let row = adw::SpinRow::with_range(lo, hi, step);
    row.set_title(title);
    row.set_value(v as f64);
    row.connect_value_notify(move |r| on(r.value() as u32));
    row
}

pub fn show(ctx: &Rc<Ctx>) {
    let s = ctx.settings.borrow().clone();
    let dlg = adw::PreferencesDialog::new();
    let set = {
        let c = Rc::downgrade(ctx);
        move |f: Box<dyn Fn(&mut folio_core::settings::Settings)>, retheme: bool| {
            if let Some(c) = c.upgrade() {
                f(&mut c.settings.borrow_mut());
                c.settings.borrow_mut().clamp();
                c.save_settings();
                if retheme {
                    c.apply_theme();
                }
                if let Some(r) = c.reader.borrow().clone() {
                    if r.is_open() {
                        let pos = r.position();
                        r.relayout();
                        r.restore_position(pos);
                    }
                }
            }
        }
    };
    let set = Rc::new(set);

    let general = adw::PreferencesPage::builder()
        .title("General")
        .icon_name("preferences-system-symbolic")
        .build();
    let g = adw::PreferencesGroup::builder().title("General").build();
    let s2 = set.clone();
    g.add(&switch(
        "Restore last session on launch",
        s.restore_session,
        move |v| s2(Box::new(move |x| x.restore_session = v), false),
    ));
    let s2 = set.clone();
    g.add(&combo(
        "Interface language",
        &[
            ("system", "System"),
            ("zh-Hans", "简体中文"),
            ("en", "English"),
        ],
        &s.ui_language,
        move |v| {
            let v = v.to_string();
            s2(Box::new(move |x| x.ui_language = v.clone()), false)
        },
    ));
    let def = adw::ActionRow::builder()
        .title("Set as default PDF reader")
        .build();
    let btn = gtk::Button::builder()
        .label("Set Default")
        .valign(gtk::Align::Center)
        .build();
    let c = ctx.clone();
    btn.connect_clicked(move |_| {
        if std::path::Path::new("/.flatpak-info").exists() {
            c.toast("Change the default PDF app in Settings → Apps → Default Apps");
            return;
        }
        match gio::AppInfo::all()
            .into_iter()
            .find(|a| a.id().as_deref() == Some("dev.genesisyoung.Folio.desktop"))
        {
            Some(ai) => match ai.set_as_default_for_type("application/pdf") {
                Ok(()) => c.toast("Folio is now the default PDF reader"),
                Err(e) => c.toast(&format!("Could not set default: {e}")),
            },
            None => c.toast("Folio is not installed system-wide (no .desktop file found)"),
        }
    });
    def.add_suffix(&btn);
    g.add(&def);
    general.add(&g);

    let appearance = adw::PreferencesGroup::builder().title("Appearance").build();
    let s2 = set.clone();
    appearance.add(&combo(
        "Theme",
        &[
            ("system", "Follow System"),
            ("light", "Light"),
            ("sepia", "Sepia"),
            ("dark", "Dark"),
        ],
        &s.theme,
        move |v| {
            let v = v.to_string();
            s2(Box::new(move |x| x.theme = v.clone()), true)
        },
    ));
    let s2 = set.clone();
    appearance.add(&combo(
        "Dark page handling",
        &[
            ("invert", "Invert lightness"),
            ("dim", "Dark tint"),
            ("off", "Unchanged"),
        ],
        &s.dark_page_mode,
        move |v| {
            let v = v.to_string();
            s2(Box::new(move |x| x.dark_page_mode = v.clone()), true)
        },
    ));
    let s2 = set.clone();
    appearance.add(&switch(
        "Keep images in original colors in dark mode",
        s.dark_preserve_images,
        move |v| s2(Box::new(move |x| x.dark_preserve_images = v), true),
    ));
    general.add(&appearance);

    let reading = adw::PreferencesGroup::builder().title("Reading").build();
    let s2 = set.clone();
    reading.add(&combo(
        "Default layout",
        &[
            ("continuous", "Continuous"),
            ("single", "Single Page"),
            ("spread", "Two-Page Spread"),
        ],
        &s.default_layout,
        move |v| {
            let v = v.to_string();
            s2(Box::new(move |x| x.default_layout = v.clone()), false)
        },
    ));
    let s2 = set.clone();
    reading.add(&combo(
        "Default zoom",
        &[("fit_width", "Fit Width"), ("fit_page", "Fit Page")],
        &s.default_zoom,
        move |v| {
            let v = v.to_string();
            s2(Box::new(move |x| x.default_zoom = v.clone()), false)
        },
    ));
    let s2 = set.clone();
    reading.add(&switch(
        "Show cover separately in spreads",
        s.default_cover_offset,
        move |v| s2(Box::new(move |x| x.default_cover_offset = v), false),
    ));
    let s2 = set.clone();
    reading.add(&switch(
        "Auto crop scanned books",
        s.auto_crop_scanned,
        move |v| s2(Box::new(move |x| x.auto_crop_scanned = v), false),
    ));
    let s2 = set.clone();
    reading.add(&spin(
        "Page gap (pt)",
        s.page_gap_pt,
        0.0,
        32.0,
        1.0,
        move |v| s2(Box::new(move |x| x.page_gap_pt = v), false),
    ));
    let s2 = set.clone();
    reading.add(&switch(
        "Page turn animation",
        s.page_turn_animation,
        move |v| s2(Box::new(move |x| x.page_turn_animation = v), false),
    ));
    general.add(&reading);

    let annots = adw::PreferencesGroup::builder()
        .title("Annotations")
        .build();
    let s2 = set.clone();
    annots.add(&combo(
        "Default highlight color",
        &[
            ("yellow", "Yellow"),
            ("green", "Green"),
            ("blue", "Blue"),
            ("pink", "Pink"),
            ("purple", "Purple"),
        ],
        &s.default_highlight_color,
        move |v| {
            let v = v.to_string();
            s2(
                Box::new(move |x| x.default_highlight_color = v.clone()),
                false,
            )
        },
    ));
    general.add(&annots);

    let perf = adw::PreferencesGroup::builder()
        .title("Performance")
        .build();
    let s2 = set.clone();
    perf.add(&spin(
        "Page cache limit (MB)",
        s.cache_limit_mb,
        128.0,
        2048.0,
        64.0,
        move |v| s2(Box::new(move |x| x.cache_limit_mb = v), false),
    ));
    let s2 = set.clone();
    perf.add(&spin(
        "Pages to prefetch",
        s.prefetch_pages,
        0.0,
        6.0,
        1.0,
        move |v| s2(Box::new(move |x| x.prefetch_pages = v), false),
    ));
    general.add(&perf);

    let data = adw::PreferencesGroup::builder().title("Data").build();
    let mk = |title: &str, label: &str, f: Box<dyn Fn()>| {
        let row = adw::ActionRow::builder().title(title).build();
        let b = gtk::Button::builder()
            .label(label)
            .valign(gtk::Align::Center)
            .build();
        b.connect_clicked(move |_| f());
        row.add_suffix(&b);
        row
    };
    let c = ctx.clone();
    data.add(&mk(
        "Export all annotations",
        "Export…",
        Box::new(move || super::export::json_all(&c)),
    ));
    let c = ctx.clone();
    data.add(&mk(
        "Import annotations",
        "Import…",
        Box::new(move || super::export::json_import(&c)),
    ));
    let c = ctx.clone();
    data.add(&mk(
        "Open data folder",
        "Open",
        Box::new(move || {
            let f = gio::File::for_path(crate::paths::data_dir());
            gtk::FileLauncher::new(Some(&f)).launch(
                Some(&c.window),
                gio::Cancellable::NONE,
                |_| {},
            );
        }),
    ));
    let c = ctx.clone();
    data.add(&mk(
        "Clear thumbnail cache",
        "Clear",
        Box::new(move || {
            let _ = std::fs::remove_dir_all(crate::paths::covers_dir());
            // Covers are regenerated in the background as cards are shown.
            c.library().clear_cover_cache();
            c.library().refresh();
            c.toast("Thumbnail cache cleared");
        }),
    ));
    general.add(&data);
    dlg.add(&general);
    dlg.present(Some(&ctx.window));
}
