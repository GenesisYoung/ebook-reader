//! Exports: Markdown (spec 2.7), annotated PDF copy, JSON (spec 3.6).

use crate::window::Ctx;
use adw::prelude::*;
use folio_core::export::{json, markdown};
use folio_render::{ExportAnnot, Job, Priority};
use std::path::PathBuf;
use std::rc::Rc;

fn save_dialog(ctx: &Rc<Ctx>, title: &str, name: &str, done: impl FnOnce(PathBuf) + 'static) {
    let d = gtk::FileDialog::builder()
        .title(title)
        .initial_name(name)
        .modal(true)
        .build();
    d.save(Some(&ctx.window), gio::Cancellable::NONE, move |r| {
        if let Some(p) = r.ok().and_then(|f| f.path()) {
            done(p);
        }
    });
}

pub fn markdown(ctx: &Rc<Ctx>) {
    let r = ctx.reader();
    let (book, labels) = {
        let st = r.state.borrow();
        let (Some(b), Some(d)) = (&st.book, &st.doc) else {
            return;
        };
        (b.clone(), d.labels.clone())
    };
    let c = ctx.clone();
    save_dialog(
        ctx,
        "Export Annotations",
        &format!("{}.md", book.title),
        move |path| {
            glib::spawn_future_local(async move {
                let id = book.id.clone();
                let (bm, hl, notes) =
                    c.db.call(move |l| {
                        (
                            l.bookmarks(&id, false).unwrap_or_default(),
                            l.highlights(&id, false).unwrap_or_default(),
                            l.notes(&id).unwrap_or_default(),
                        )
                    })
                    .await;
                let label = move |i: i64| {
                    labels
                        .get(i as usize)
                        .cloned()
                        .flatten()
                        .unwrap_or_else(|| (i + 1).to_string())
                };
                let md = markdown::render(
                    &book,
                    &bm,
                    &hl,
                    &notes,
                    &label,
                    &markdown::format_local(folio_core::now_ms()),
                );
                match std::fs::write(&path, md) {
                    Ok(()) => c.toast("Annotations exported"),
                    Err(e) => c.error_dialog("Export failed", &e.to_string()),
                }
            });
        },
    );
}

pub fn annotated_pdf(ctx: &Rc<Ctx>) {
    let r = ctx.reader();
    let (book, src, pw) = {
        let st = r.state.borrow();
        let (Some(b), Some(p)) = (&st.book, &st.path) else {
            return;
        };
        (b.clone(), p.clone(), st.password.clone())
    };
    let stem = src
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_else(|| book.title.clone());
    let c = ctx.clone();
    save_dialog(
        ctx,
        "Export Annotated PDF Copy",
        &format!("{stem} (annotated).pdf"),
        move |dest| {
            glib::spawn_future_local(async move {
                let id = book.id.clone();
                let (bm, hl, notes) =
                    c.db.call(move |l| {
                        (
                            l.bookmarks(&id, false).unwrap_or_default(),
                            l.highlights(&id, false).unwrap_or_default(),
                            l.notes(&id).unwrap_or_default(),
                        )
                    })
                    .await;
                let mut annots: Vec<ExportAnnot> = hl
                    .iter()
                    .map(|h| ExportAnnot::Highlight {
                        page: h.page_index as usize,
                        quads: h.quads.clone(),
                        rgb: h.color.rgb(),
                        contents: notes
                            .iter()
                            .find(|n| n.highlight_id == h.id && n.deleted_at.is_none())
                            .map(|n| n.body.clone()),
                        uuid: h.id.clone(),
                    })
                    .collect();
                annots.extend(bm.iter().map(|b| ExportAnnot::Bookmark {
                    page: b.page_index as usize,
                    title: b.title.clone(),
                }));
                let (tx, rx) = async_channel::bounded(1);
                c.render.submit(Job::new(Priority::Analysis, move |b| {
                    let r = b
                        .export_annotated(&src, pw.as_deref(), &annots, &dest)
                        .map_err(|e| e.to_string());
                    let _ = tx.send_blocking(r);
                }));
                match rx.recv().await {
                    Ok(Ok(n)) => c.toast(&format!("Exported copy with {n} annotation(s)")),
                    Ok(Err(e)) => c.error_dialog("Export failed", &e),
                    Err(_) => {}
                }
            });
        },
    );
}

pub fn json_all(ctx: &Rc<Ctx>) {
    let c = ctx.clone();
    save_dialog(
        ctx,
        "Export All Annotations",
        "folio-annotations.folio.json",
        move |path| {
            glib::spawn_future_local(async move {
                let s =
                    c.db.call(|l| {
                        json::export(l, None, env!("CARGO_PKG_VERSION"))
                            .map(|d| json::to_string(&d))
                    })
                    .await;
                match s
                    .map_err(|e| e.to_string())
                    .and_then(|s| std::fs::write(&path, s).map_err(|e| e.to_string()))
                {
                    Ok(()) => c.toast("Annotations exported"),
                    Err(e) => c.error_dialog("Export failed", &e),
                }
            });
        },
    );
}

pub fn json_import(ctx: &Rc<Ctx>) {
    let d = gtk::FileDialog::builder()
        .title("Import Annotations")
        .modal(true)
        .build();
    let c = ctx.clone();
    d.open(Some(&ctx.window), gio::Cancellable::NONE, move |r| {
        let Some(p) = r.ok().and_then(|f| f.path()) else {
            return;
        };
        let c = c.clone();
        glib::spawn_future_local(async move {
            let text = match std::fs::read_to_string(&p) {
                Ok(t) => t,
                Err(e) => return c.error_dialog("Import failed", &e.to_string()),
            };
            let res =
                c.db.call(move |l| {
                    json::parse(&text)
                        .and_then(|doc| json::import(l, &doc))
                        .map_err(|e| e.to_string())
                })
                .await;
            match res {
                Ok(st) => {
                    c.toast(&format!(
                        "Imported: {} new book(s), {} record(s) updated",
                        st.books_added, st.records_written
                    ));
                    c.library().refresh();
                    let r = c.reader();
                    if r.is_open() {
                        r.reload_annotations();
                        r.reload_bookmarks();
                    }
                }
                Err(e) => c.error_dialog("Import failed", &e),
            }
        });
    });
}
