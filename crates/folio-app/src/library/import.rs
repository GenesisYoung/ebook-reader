//! Import flow (spec 2.2): validate, hash off the main thread, read metadata on
//! the render thread, insert, cover in background. Also Open dialog, Locate…,
//! and the password prompt.

use crate::window::Ctx;
use adw::prelude::*;
use folio_core::book_id;
use folio_core::models::Book;
use folio_render::{Job, OpenError, Priority};
use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::Instant;

pub enum Outcome {
    Added(String),
    Already(String),
    Failed(String),
    Cancelled,
}

/// Recursively collect PDFs (ignore hidden files and files < 1 KB).
pub fn collect(paths: &[PathBuf]) -> Vec<PathBuf> {
    let mut out = Vec::new();
    fn walk(p: &Path, out: &mut Vec<PathBuf>, top: bool) {
        let hidden = p
            .file_name()
            .map(|n| n.to_string_lossy().starts_with('.'))
            .unwrap_or(false);
        if hidden && !top {
            return;
        }
        // Do not follow symlinked directories below the chosen folder (loops).
        let link_dir = !top
            && std::fs::symlink_metadata(p)
                .map(|m| m.file_type().is_symlink())
                .unwrap_or(false)
            && p.is_dir();
        if link_dir {
            return;
        }
        if p.is_dir() {
            if let Ok(rd) = std::fs::read_dir(p) {
                let mut v: Vec<PathBuf> = rd.filter_map(|e| e.ok().map(|e| e.path())).collect();
                v.sort();
                for c in v {
                    walk(&c, out, false);
                }
            }
        } else if top
            || (p
                .extension()
                .map(|e| e.eq_ignore_ascii_case("pdf"))
                .unwrap_or(false)
                && std::fs::metadata(p)
                    .map(|m| m.len() >= 1024)
                    .unwrap_or(false))
        {
            out.push(p.to_path_buf());
        }
    }
    for p in paths {
        walk(p, &mut out, true);
    }
    out
}

pub fn open_dialog(ctx: &Rc<Ctx>, folder: bool) {
    let filter = gtk::FileFilter::new();
    filter.set_name(Some("PDF documents"));
    filter.add_mime_type("application/pdf");
    filter.add_suffix("pdf");
    let filters = gio::ListStore::new::<gtk::FileFilter>();
    filters.append(&filter);
    let d = gtk::FileDialog::builder()
        .title(if folder { "Import Folder" } else { "Open PDF" })
        .modal(true)
        .filters(&filters)
        .build();
    let c = ctx.clone();
    if folder {
        d.select_folder(Some(&ctx.window), gio::Cancellable::NONE, move |r| {
            if let Ok(f) = r {
                if let Some(p) = f.path() {
                    c.import_paths(vec![p], false);
                }
            }
        });
    } else {
        d.open_multiple(Some(&ctx.window), gio::Cancellable::NONE, move |r| {
            if let Ok(files) = r {
                let paths: Vec<PathBuf> = (0..files.n_items())
                    .filter_map(|i| {
                        files
                            .item(i)
                            .and_downcast::<gio::File>()
                            .and_then(|f| f.path())
                    })
                    .collect();
                c.open_paths(paths);
            }
        });
    }
}

fn mtime_ms(m: &std::fs::Metadata) -> i64 {
    m.modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Import paths in the background; optionally open the last imported book.
pub fn start(ctx: &Rc<Ctx>, paths: Vec<PathBuf>, open_last: bool) {
    let ctx = ctx.clone();
    glib::spawn_future_local(async move {
        // Walk folders off the main thread (large trees must not block the UI).
        let files = gio::spawn_blocking(move || collect(&paths))
            .await
            .unwrap_or_default();
        let lib = ctx.library();
        let show_progress = files.len() > 1;
        let cancelled = Rc::new(Cell::new(false));
        let handler = if show_progress {
            lib.progress_box.set_visible(true);
            let c = cancelled.clone();
            Some(lib.progress_cancel.connect_clicked(move |_| c.set(true)))
        } else {
            None
        };
        let (mut added, mut already, mut failed) = (0, 0, Vec::new());
        let mut last = None;
        for (i, f) in files.iter().enumerate() {
            if cancelled.get() {
                break;
            }
            if show_progress {
                lib.progress_bar.set_fraction(i as f64 / files.len() as f64);
                lib.progress_bar
                    .set_text(Some(&format!("Importing {} / {}", i + 1, files.len())));
            }
            match import_one(&ctx, f).await {
                Outcome::Added(id) => {
                    added += 1;
                    last = Some(id);
                }
                Outcome::Already(id) => {
                    already += 1;
                    last = Some(id);
                }
                Outcome::Failed(e) => failed.push((f.clone(), e)),
                Outcome::Cancelled => {}
            }
            if show_progress && i % 5 == 4 {
                lib.refresh();
            }
        }
        if let Some(h) = handler {
            lib.progress_cancel.disconnect(h);
        }
        lib.progress_box.set_visible(false);
        lib.refresh();
        if files.len() == 1 && already == 1 && !open_last {
            ctx.toast("Already in library");
        } else if files.len() > 1 {
            let mut msg = format!(
                "Imported {added} book(s); {already} already in library; {} failed",
                failed.len()
            );
            if cancelled.get() {
                msg = format!("Import cancelled. {msg}");
            }
            ctx.toast(&msg);
        } else if files.is_empty() {
            ctx.toast("No PDF files found");
        }
        if failed.len() == 1 && files.len() == 1 {
            ctx.error_dialog("Unable to open this PDF", &failed[0].1);
        }
        // Open the book only for a single-file open, not after a folder import.
        if open_last && files.len() == 1 {
            if let Some(id) = last {
                ctx.reader().open_book_id(&id);
            }
        }
    });
}

pub async fn import_one(ctx: &Rc<Ctx>, path: &Path) -> Outcome {
    let t = Instant::now();
    let path = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    if !book_id::looks_like_pdf(&path) {
        return Outcome::Failed(format!("{} is not a PDF file", path.display()));
    }
    let Ok(meta) = std::fs::metadata(&path) else {
        return Outcome::Failed("cannot read file".into());
    };
    let (size, mtime) = (meta.len() as i64, mtime_ms(&meta));
    let pstr = path.to_string_lossy().to_string();
    // Quick check by (path, size, mtime): no rehash (spec 2.10 #3).
    let p2 = pstr.clone();
    if let Some(loc) = ctx
        .db
        .call(move |l| l.find_location(&p2, size, mtime).ok().flatten())
        .await
    {
        let id = loc.book_id.clone();
        let id2 = id.clone();
        let exists = ctx
            .db
            .call(move |l| l.book(&id2).ok().flatten().map(|b| b.deleted_at.is_some()))
            .await;
        if let Some(deleted) = exists {
            if deleted {
                let id3 = id.clone();
                ctx.db.exec(move |l| l.undelete_book(&id3));
            }
            return Outcome::Already(id);
        }
    }
    // Hash on a worker thread.
    let p3 = path.clone();
    let id = match gio::spawn_blocking(move || book_id::book_id_of_file(&p3)).await {
        Ok(Ok(id)) => id,
        Ok(Err(e)) => return Outcome::Failed(e.to_string()),
        Err(_) => return Outcome::Failed("hashing failed".into()),
    };
    let id2 = id.clone();
    let existing = ctx.db.call(move |l| l.book(&id2).ok().flatten()).await;
    if let Some(b) = existing {
        let (id3, p4) = (id.clone(), pstr.clone());
        let deleted = b.deleted_at.is_some();
        ctx.db.exec(move |l| {
            l.upsert_location(&id3, &p4, size, mtime)
                .map_err(|e| e.to_string())?;
            if deleted {
                l.undelete_book(&id3).map_err(|e| e.to_string())?;
            }
            Ok::<(), String>(())
        });
        return Outcome::Already(id);
    }
    // Metadata via the render thread (Analysis priority), with password prompt if needed.
    let mut password: Option<String> = None;
    let mut wrong = false;
    let mut user_wait = std::time::Duration::ZERO; // excluded from perf.import_ms
    let info = loop {
        match read_info(ctx, &path, password.clone()).await {
            Ok(info) => break info,
            Err(OpenError::PasswordRequired) | Err(OpenError::WrongPassword) => {
                let (tx, rx) = async_channel::bounded(1);
                ask_password(ctx, &path, wrong, move |pw| {
                    let _ = tx.send_blocking(pw);
                });
                let asked = Instant::now();
                let answer = rx.recv().await.ok().flatten();
                user_wait += asked.elapsed();
                match answer {
                    Some(pw) => {
                        password = Some(pw);
                        wrong = true;
                    }
                    None => return Outcome::Cancelled,
                }
            }
            Err(e) => return Outcome::Failed(e.to_string()),
        }
    };
    let now = folio_core::now_ms();
    let title = info
        .title
        .filter(|t| !t.trim().is_empty())
        .unwrap_or_else(|| {
            path.file_stem()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_default()
        });
    let book = Book {
        id: id.clone(),
        title,
        author: info.author.filter(|a| !a.trim().is_empty()),
        page_count: info.page_count as i64,
        file_size: size,
        is_scanned: info.is_scanned,
        has_outline: info.has_outline,
        added_at: now,
        last_opened_at: None,
        updated_at: now,
        deleted_at: None,
    };
    let (b2, p5) = (book.clone(), pstr.clone());
    let ok = ctx
        .db
        .call(move |l| -> Result<(), String> {
            l.insert_book(&b2).map_err(|e| e.to_string())?;
            l.upsert_location(&b2.id, &p5, size, mtime)
                .map_err(|e| e.to_string())
        })
        .await;
    if let Err(e) = ok {
        return Outcome::Failed(e);
    }
    crate::perf::log_ms("import", (t.elapsed() - user_wait).as_secs_f64() * 1000.0);
    if let Some(pw) = &password {
        *ctx.handoff_password.borrow_mut() = Some((id.clone(), pw.clone()));
    }
    // Cover in background (spec 2.2 step 7).
    let cover = crate::paths::cover_path(&id);
    let path2 = path.clone();
    ctx.render.submit(Job::new(Priority::Analysis, move |b| {
        if let Ok(h) = b.open(&path2, password.as_deref()) {
            if let Some(png) = folio_render::analysis::cover_png(b, h) {
                let _ = std::fs::create_dir_all(cover.parent().unwrap());
                let _ = std::fs::write(&cover, png);
            }
            b.close(h);
        }
    }));
    let lib = ctx.library();
    glib::timeout_add_local_once(std::time::Duration::from_millis(1500), move || {
        lib.refresh()
    });
    Outcome::Added(id)
}

pub struct Info {
    pub title: Option<String>,
    pub author: Option<String>,
    pub page_count: usize,
    pub is_scanned: bool,
    pub has_outline: bool,
}

async fn read_info(
    ctx: &Rc<Ctx>,
    path: &Path,
    password: Option<String>,
) -> Result<Info, OpenError> {
    let (tx, rx) = async_channel::bounded(1);
    let path = path.to_path_buf();
    ctx.render.submit(Job::new(Priority::Analysis, move |b| {
        let r = b.open(&path, password.as_deref()).map(|h| {
            let md = b.metadata(h);
            let info = Info {
                title: md.title,
                author: md.author,
                page_count: b.page_count(h),
                is_scanned: folio_render::analysis::is_scanned(b, h),
                has_outline: !b.outline(h).is_empty(),
            };
            b.close(h);
            info
        });
        let _ = tx.send_blocking(r);
    }));
    rx.recv()
        .await
        .unwrap_or(Err(OpenError::Corrupt("render thread stopped".into())))
}

/// Password prompt (spec 2.13): unlimited retries; cancel → None; never saved.
pub fn ask_password(
    ctx: &Rc<Ctx>,
    path: &Path,
    wrong: bool,
    done: impl Fn(Option<String>) + 'static,
) {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let body = if wrong {
        format!("Incorrect password for “{name}”. Try again.")
    } else {
        format!("“{name}” is password protected.")
    };
    let d = adw::AlertDialog::new(Some("Password Required"), Some(&body));
    let entry = gtk::PasswordEntry::builder()
        .show_peek_icon(true)
        .activates_default(true)
        .build();
    d.set_extra_child(Some(&entry));
    d.add_response("cancel", "Cancel");
    d.add_response("open", "Open");
    d.set_response_appearance("open", adw::ResponseAppearance::Suggested);
    d.set_default_response(Some("open"));
    d.set_close_response("cancel");
    let e2 = entry.clone();
    d.connect_response(None, move |_, resp| {
        if resp == "open" {
            done(Some(e2.text().to_string()));
        } else {
            done(None);
        }
    });
    d.present(Some(&ctx.window));
    entry.grab_focus();
}

/// "Locate…" for a missing file (spec 2.13): the chosen file's book_id must match.
pub fn locate(ctx: &Rc<Ctx>, book: Book) {
    let d = adw::AlertDialog::new(
        Some("File Missing"),
        Some(&format!(
            "The file for “{}” cannot be found. Locate it?",
            book.title
        )),
    );
    d.add_response("cancel", "Cancel");
    d.add_response("locate", "Locate…");
    d.set_response_appearance("locate", adw::ResponseAppearance::Suggested);
    let c = ctx.clone();
    d.connect_response(None, move |_, resp| {
        if resp != "locate" {
            return;
        }
        let fd = gtk::FileDialog::builder()
            .title("Locate PDF")
            .modal(true)
            .build();
        let c2 = c.clone();
        let book = book.clone();
        fd.open(Some(&c.window), gio::Cancellable::NONE, move |r| {
            let Some(p) = r.ok().and_then(|f| f.path()) else {
                return;
            };
            let c3 = c2.clone();
            let book = book.clone();
            glib::spawn_future_local(async move {
                let p2 = p.clone();
                let id = gio::spawn_blocking(move || book_id::book_id_of_file(&p2))
                    .await
                    .ok()
                    .and_then(|r| r.ok());
                if id.as_deref() == Some(book.id.as_str()) {
                    let meta = std::fs::metadata(&p).ok();
                    let (size, mtime) = meta
                        .map(|m| (m.len() as i64, mtime_ms(&m)))
                        .unwrap_or((0, 0));
                    let (bid, ps) = (book.id.clone(), p.to_string_lossy().to_string());
                    c3.db
                        .call(move |l| l.upsert_location(&bid, &ps, size, mtime))
                        .await
                        .ok();
                    c3.reader().open(book, p);
                    c3.library().refresh();
                } else {
                    let d = adw::AlertDialog::new(
                        Some("This is not the same book"),
                        Some("Import it as a new book instead?"),
                    );
                    d.add_response("cancel", "Cancel");
                    d.add_response("import", "Import");
                    let c4 = c3.clone();
                    d.connect_response(None, move |_, r| {
                        if r == "import" {
                            c4.open_paths(vec![p.clone()]);
                        }
                    });
                    d.present(Some(&c3.window));
                }
            });
        });
    });
    d.present(Some(&ctx.window));
}

#[cfg(test)]
mod tests {
    use super::collect;
    use std::fs;

    /// Spec 2.1: recursive, `.pdf` case-insensitive, hidden files and files
    /// under 1 KB ignored; symlinked directories are not followed (loops).
    #[test]
    fn folder_collection_rules() {
        let d = tempfile::tempdir().unwrap();
        let root = d.path();
        let big = vec![b'x'; 2048];
        fs::create_dir_all(root.join("sub/deeper")).unwrap();
        fs::create_dir_all(root.join(".hidden")).unwrap();
        fs::write(root.join("a.pdf"), &big).unwrap();
        fs::write(root.join("B.PDF"), &big).unwrap();
        fs::write(root.join("sub/deeper/c.Pdf"), &big).unwrap();
        fs::write(root.join("small.pdf"), b"%PDF-1.4 tiny").unwrap();
        fs::write(root.join(".dot.pdf"), &big).unwrap();
        fs::write(root.join(".hidden/d.pdf"), &big).unwrap();
        fs::write(root.join("notes.txt"), &big).unwrap();
        std::os::unix::fs::symlink(root, root.join("sub/loop")).unwrap();
        let got: Vec<String> = collect(&[root.to_path_buf()])
            .iter()
            .map(|p| p.strip_prefix(root).unwrap().to_string_lossy().to_string())
            .collect();
        assert_eq!(got, ["B.PDF", "a.pdf", "sub/deeper/c.Pdf"]);
        // An explicitly chosen file is taken as is (its header is checked later).
        assert_eq!(collect(&[root.join("small.pdf")]).len(), 1);
    }
}
