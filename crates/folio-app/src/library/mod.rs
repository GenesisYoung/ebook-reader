//! Library view (spec 2.2): continue-reading row, grid of books, search, sort.

pub mod export;
pub mod import;
pub mod prefs;

use crate::window::Ctx;
use adw::prelude::*;
use folio_core::models::LibraryEntry;
use folio_core::progress::{self, ProgressLabel};
use std::cell::RefCell;
use std::rc::{Rc, Weak};

pub struct LibraryView {
    ctx: Weak<Ctx>,
    pub widget: adw::ToolbarView,
    search: gtk::SearchEntry,
    sort: gtk::DropDown,
    recent: gtk::FlowBox,
    recent_box: gtk::Box,
    grid: gtk::FlowBox,
    stack: gtk::Stack,
    pub progress_bar: gtk::ProgressBar,
    pub progress_box: gtk::Box,
    pub progress_cancel: gtk::Button,
    entries: RefCell<Vec<LibraryEntry>>,
}

const SORTS: [&str; 5] = ["Recently Read", "Title", "Author", "Date Added", "Progress"];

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

        let progress_bar = gtk::ProgressBar::builder()
            .show_text(true)
            .hexpand(true)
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

        let mk_flow = || {
            gtk::FlowBox::builder()
                .selection_mode(gtk::SelectionMode::None)
                .homogeneous(true)
                .row_spacing(18)
                .column_spacing(18)
                .min_children_per_line(2)
                .max_children_per_line(12)
                .activate_on_single_click(true)
                .valign(gtk::Align::Start)
                .build()
        };
        let recent = mk_flow();
        recent.set_max_children_per_line(6);
        let grid = mk_flow();
        let recent_box = gtk::Box::new(gtk::Orientation::Vertical, 6);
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
            .css_classes(["title-4"])
            .build();
        let content = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(12)
            .margin_start(24)
            .margin_end(24)
            .margin_top(18)
            .margin_bottom(24)
            .build();
        content.append(&recent_box);
        content.append(&all_label);
        content.append(&grid);
        let scroller = gtk::ScrolledWindow::builder()
            .child(&content)
            .vexpand(true)
            .build();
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
        let stack = gtk::Stack::new();
        stack.add_named(&scroller, Some("books"));
        stack.add_named(&empty, Some("empty"));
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
            recent,
            recent_box,
            grid,
            stack,
            progress_bar,
            progress_box,
            progress_cancel,
            entries: RefCell::new(Vec::new()),
        });
        let w = Rc::downgrade(&v);
        v.search.connect_search_changed(move |_| {
            if let Some(v) = w.upgrade() {
                v.rebuild();
            }
        });
        let w = Rc::downgrade(&v);
        v.sort.connect_selected_notify(move |_| {
            if let Some(v) = w.upgrade() {
                v.rebuild();
            }
        });
        for fb in [&v.recent, &v.grid] {
            let w = Rc::downgrade(&v);
            fb.connect_child_activated(move |_, child| {
                let Some(v) = w.upgrade() else { return };
                let id = child.widget_name();
                if let Some(ctx) = v.ctx.upgrade() {
                    ctx.reader().open_book_id(id.as_str());
                }
            });
        }
        v.refresh();
        v
    }

    /// Reload from the database.
    pub fn refresh(self: &Rc<Self>) {
        let Some(ctx) = self.ctx.upgrade() else {
            return;
        };
        let v = self.clone();
        let t = std::time::Instant::now();
        glib::spawn_future_local(async move {
            let list = ctx.db.call(|l| l.library().unwrap_or_default()).await;
            *v.entries.borrow_mut() = list;
            v.rebuild();
            crate::perf::log("library_ready", t);
        });
    }

    fn rebuild(&self) {
        let q = self.search.text().to_lowercase();
        let mut list: Vec<LibraryEntry> = self
            .entries
            .borrow()
            .iter()
            .filter(|e| {
                q.is_empty()
                    || e.book.title.to_lowercase().contains(&q)
                    || e.book
                        .author
                        .as_deref()
                        .unwrap_or("")
                        .to_lowercase()
                        .contains(&q)
                    || e.path
                        .as_deref()
                        .and_then(|p| std::path::Path::new(p).file_name())
                        .map(|f| f.to_string_lossy().to_lowercase().contains(&q))
                        .unwrap_or(false)
            })
            .cloned()
            .collect();
        sort_entries(&mut list, self.sort.selected());
        for fb in [&self.grid, &self.recent] {
            while let Some(c) = fb.first_child() {
                fb.remove(&c);
            }
        }
        let has_any = !self.entries.borrow().is_empty();
        self.stack
            .set_visible_child_name(if has_any { "books" } else { "empty" });
        let entries = self.entries.borrow();
        let mut recent: Vec<&LibraryEntry> = entries
            .iter()
            .filter(|e| e.book.last_opened_at.is_some())
            .collect();
        recent.sort_by_key(|e| std::cmp::Reverse(e.book.last_opened_at));
        self.recent_box
            .set_visible(!recent.is_empty() && q.is_empty());
        for e in recent.into_iter().take(6) {
            self.recent.append(&card(e));
        }
        for e in &list {
            self.grid.append(&card(e));
        }
    }
}

/// Sort rules (spec 2.2).
pub fn sort_entries(list: &mut [LibraryEntry], mode: u32) {
    use std::cmp::Ordering;
    let coll = |a: &str, b: &str| glib::CollationKey::from(a).cmp(&glib::CollationKey::from(b));
    match mode {
        1 => list.sort_by(|a, b| coll(&a.book.title, &b.book.title)),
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

fn card(e: &LibraryEntry) -> gtk::FlowBoxChild {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 4);
    b.set_width_request(150);
    let cover = crate::paths::cover_path(&e.book.id);
    let pic = gtk::Picture::builder()
        .width_request(150)
        .height_request(210)
        .content_fit(gtk::ContentFit::Contain)
        .can_shrink(true)
        .build();
    pic.add_css_class("card");
    if cover.exists() {
        pic.set_filename(Some(&cover));
    }
    let overlay = gtk::Overlay::builder().child(&pic).build();
    if e.missing {
        let badge = gtk::Label::builder()
            .label("File missing")
            .css_classes(["error", "caption-heading"])
            .halign(gtk::Align::Center)
            .valign(gtk::Align::End)
            .margin_bottom(8)
            .build();
        overlay.add_overlay(&badge);
    }
    b.append(&overlay);
    let title = gtk::Label::builder()
        .label(&e.book.title)
        .wrap(true)
        .lines(2)
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .xalign(0.0)
        .max_width_chars(18)
        .css_classes(["heading"])
        .build();
    b.append(&title);
    let author = gtk::Label::builder()
        .label(e.book.author.as_deref().unwrap_or(""))
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .xalign(0.0)
        .max_width_chars(18)
        .css_classes(["dim-label", "caption"])
        .build();
    b.append(&author);
    let label = match progress::label(e.fraction) {
        ProgressLabel::Unread => "Unread".to_string(),
        ProgressLabel::Finished => "Finished".to_string(),
        ProgressLabel::Percent(p) => format!("{p}%"),
    };
    let pb = gtk::ProgressBar::builder()
        .fraction(e.fraction.unwrap_or(0.0))
        .build();
    b.append(&pb);
    b.append(
        &gtk::Label::builder()
            .label(&label)
            .xalign(0.0)
            .css_classes(["caption", "numeric"])
            .build(),
    );
    let child = gtk::FlowBoxChild::builder().child(&b).build();
    child.set_widget_name(&e.book.id);
    child.update_property(&[gtk::accessible::Property::Label(&format!(
        "{}, {}",
        e.book.title, label
    ))]);
    child.set_tooltip_text(Some(&e.book.title));
    child
}
