//! JSON export/import, format "folio-annotations" v1 (spec 3.6).

use crate::db::Library;
use crate::models::*;
use crate::{now_ms, round3};
use serde::{Deserialize, Serialize};

pub const FORMAT: &str = "folio-annotations";
pub const VERSION: i64 = 1;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Document {
    pub format: String,
    pub version: i64,
    pub exported_at: i64,
    pub app: AppInfo,
    pub device_id: String,
    pub books: Vec<JBook>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct AppInfo {
    pub name: String,
    pub platform: String,
    pub version: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JBook {
    pub book_id: String,
    pub title: String,
    pub author: Option<String>,
    pub page_count: i64,
    pub file_size: i64,
    pub is_scanned: bool,
    pub added_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
    pub progress: Option<JProgress>,
    pub view_state: Option<JViewState>,
    #[serde(default)]
    pub bookmarks: Vec<JBookmark>,
    #[serde(default)]
    pub highlights: Vec<JHighlight>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JProgress {
    pub page_index: i64,
    pub offset_in_page: f64,
    pub fraction: f64,
    pub device_id: String,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JViewState {
    pub layout_mode: LayoutMode,
    pub cover_offset: bool,
    pub zoom_mode: ZoomMode,
    pub zoom_scale: f64,
    pub rotation: i64,
    pub crop_mode: CropMode,
    pub crop_odd: Option<CropBox>,
    pub crop_even: Option<CropBox>,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JBookmark {
    pub id: String,
    pub page_index: i64,
    pub title: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JHighlight {
    pub id: String,
    pub page_index: i64,
    pub quads: Vec<Quad>,
    pub selected_text: String,
    pub color: HighlightColor,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
    pub note: Option<JNote>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct JNote {
    pub id: String,
    pub body: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("not a Folio annotations file")]
    WrongFormat,
    #[error("this file was made by a newer version of Folio (format version {0}); please update the app")]
    TooNew(i64),
    #[error("invalid file: {0}")]
    Parse(#[from] serde_json::Error),
    #[error("database error: {0}")]
    Db(#[from] rusqlite::Error),
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct ImportStats {
    pub books_added: usize,
    pub books_updated: usize,
    pub records_written: usize,
}

fn round_quads(q: &[Quad]) -> Vec<Quad> {
    q.iter().map(|q| q.map(round3)).collect()
}

/// Build an export document for some (or all, if `None`) books. Includes soft-deleted records.
pub fn export(
    lib: &Library,
    book_ids: Option<&[String]>,
    app_version: &str,
) -> rusqlite::Result<Document> {
    let ids: Vec<String> = match book_ids {
        Some(ids) => ids.to_vec(),
        None => {
            let mut st = lib
                .conn
                .prepare("SELECT id FROM books ORDER BY added_at, id")?;
            let v = st.query_map([], |r| r.get(0))?.collect::<Result<_, _>>()?;
            v
        }
    };
    let mut books = Vec::new();
    for id in ids {
        let Some(b) = lib.book(&id)? else { continue };
        let notes = lib.notes(&id)?;
        let highlights = lib
            .highlights(&id, true)?
            .into_iter()
            .map(|h| {
                let note = notes
                    .iter()
                    .find(|n| n.highlight_id == h.id)
                    .map(|n| JNote {
                        id: n.id.clone(),
                        body: n.body.clone(),
                        created_at: n.created_at,
                        updated_at: n.updated_at,
                        deleted_at: n.deleted_at,
                    });
                JHighlight {
                    id: h.id,
                    page_index: h.page_index,
                    quads: round_quads(&h.quads),
                    selected_text: h.selected_text,
                    color: h.color,
                    created_at: h.created_at,
                    updated_at: h.updated_at,
                    deleted_at: h.deleted_at,
                    note,
                }
            })
            .collect();
        books.push(JBook {
            progress: lib.progress(&id)?.map(|p| JProgress {
                page_index: p.page_index,
                offset_in_page: p.offset_in_page,
                fraction: p.fraction,
                device_id: p.device_id,
                updated_at: p.updated_at,
            }),
            view_state: lib.view_state(&id)?.map(|v| JViewState {
                layout_mode: v.layout_mode,
                cover_offset: v.cover_offset,
                zoom_mode: v.zoom_mode,
                zoom_scale: v.zoom_scale,
                rotation: v.rotation,
                crop_mode: v.crop_mode,
                crop_odd: v.crop_odd.map(CropBox::rounded),
                crop_even: v.crop_even.map(CropBox::rounded),
                updated_at: v.updated_at,
            }),
            bookmarks: lib
                .bookmarks(&id, true)?
                .into_iter()
                .map(|m| JBookmark {
                    id: m.id,
                    page_index: m.page_index,
                    title: m.title,
                    created_at: m.created_at,
                    updated_at: m.updated_at,
                    deleted_at: m.deleted_at,
                })
                .collect(),
            highlights,
            book_id: b.id,
            title: b.title,
            author: b.author,
            page_count: b.page_count,
            file_size: b.file_size,
            is_scanned: b.is_scanned,
            added_at: b.added_at,
            updated_at: b.updated_at,
            deleted_at: b.deleted_at,
        });
    }
    Ok(Document {
        format: FORMAT.into(),
        version: VERSION,
        exported_at: now_ms(),
        app: AppInfo {
            name: "Folio".into(),
            platform: "linux".into(),
            version: app_version.into(),
        },
        device_id: lib.device_id().into(),
        books,
    })
}

pub fn to_string(doc: &Document) -> String {
    let mut s = serde_json::to_string_pretty(doc).unwrap();
    s.push('\n');
    s
}

/// Parse a document, checking format and version. Unknown fields are ignored.
pub fn parse(s: &str) -> Result<Document, ImportError> {
    let v: serde_json::Value = serde_json::from_str(s)?;
    if v.get("format").and_then(|f| f.as_str()) != Some(FORMAT) {
        return Err(ImportError::WrongFormat);
    }
    let ver = v
        .get("version")
        .and_then(|f| f.as_i64())
        .ok_or(ImportError::WrongFormat)?;
    if ver > VERSION {
        return Err(ImportError::TooNew(ver));
    }
    // ver < 1 does not exist yet; future migrations go here.
    Ok(serde_json::from_value(v)?)
}

/// Merge a document into the library (spec 3.6 / 3.1 conflict rule), in one transaction.
pub fn import(lib: &mut Library, doc: &Document) -> Result<ImportStats, ImportError> {
    let mut st = ImportStats::default();
    lib.conn.execute_batch("BEGIN IMMEDIATE")?;
    let r = (|| -> Result<(), ImportError> {
        for jb in &doc.books {
            let incoming = Book {
                id: jb.book_id.clone(),
                title: jb.title.clone(),
                author: jb.author.clone(),
                page_count: jb.page_count,
                file_size: jb.file_size,
                is_scanned: jb.is_scanned,
                has_outline: false,
                added_at: jb.added_at,
                last_opened_at: None,
                updated_at: jb.updated_at,
                deleted_at: jb.deleted_at,
            };
            match lib.book(&jb.book_id)? {
                None => {
                    lib.insert_book(&incoming)?;
                    st.books_added += 1;
                }
                Some(local) => {
                    if incoming_wins(
                        local.updated_at,
                        &local.id,
                        incoming.updated_at,
                        &incoming.id,
                    ) {
                        lib.replace_book(&incoming)?;
                        st.books_updated += 1;
                    }
                }
            }
            if let Some(p) = &jb.progress {
                let local = lib.progress(&jb.book_id)?;
                if local.is_none_or(|l| p.updated_at > l.updated_at) {
                    lib.put_progress(&Progress {
                        book_id: jb.book_id.clone(),
                        page_index: p.page_index,
                        offset_in_page: p.offset_in_page,
                        fraction: p.fraction,
                        device_id: p.device_id.clone(),
                        updated_at: p.updated_at,
                    })?;
                    st.records_written += 1;
                }
            }
            if let Some(v) = &jb.view_state {
                let local = lib.view_state(&jb.book_id)?;
                if local.is_none_or(|l| v.updated_at > l.updated_at) {
                    lib.put_view_state(&ViewState {
                        book_id: jb.book_id.clone(),
                        layout_mode: v.layout_mode,
                        cover_offset: v.cover_offset,
                        zoom_mode: v.zoom_mode,
                        zoom_scale: v.zoom_scale,
                        rotation: v.rotation,
                        crop_mode: v.crop_mode,
                        crop_odd: v.crop_odd,
                        crop_even: v.crop_even,
                        updated_at: v.updated_at,
                    })?;
                    st.records_written += 1;
                }
            }
            for m in &jb.bookmarks {
                let local = lib.bookmark(&m.id)?;
                if local
                    .as_ref()
                    .is_none_or(|l| incoming_wins(l.updated_at, &l.id, m.updated_at, &m.id))
                {
                    lib.put_bookmark(&Bookmark {
                        id: m.id.clone(),
                        book_id: jb.book_id.clone(),
                        page_index: m.page_index,
                        title: m.title.clone(),
                        created_at: m.created_at,
                        updated_at: m.updated_at,
                        deleted_at: m.deleted_at,
                    })?;
                    st.records_written += 1;
                }
            }
            for h in &jb.highlights {
                let local = lib.highlight(&h.id)?;
                if local
                    .as_ref()
                    .is_none_or(|l| incoming_wins(l.updated_at, &l.id, h.updated_at, &h.id))
                {
                    lib.put_highlight(&Highlight {
                        id: h.id.clone(),
                        book_id: jb.book_id.clone(),
                        page_index: h.page_index,
                        quads: h.quads.clone(),
                        selected_text: h.selected_text.clone(),
                        color: h.color,
                        created_at: h.created_at,
                        updated_at: h.updated_at,
                        deleted_at: h.deleted_at,
                    })?;
                    st.records_written += 1;
                }
                if let Some(n) = &h.note {
                    let local = lib.note_for(&h.id)?;
                    if local
                        .as_ref()
                        .is_none_or(|l| incoming_wins(l.updated_at, &l.id, n.updated_at, &n.id))
                    {
                        if let Some(l) = &local {
                            if l.id != n.id {
                                // One note per highlight: replace the losing local note row.
                                lib.conn.execute("DELETE FROM notes WHERE id=?1", [&l.id])?;
                            }
                        }
                        lib.put_note(&Note {
                            id: n.id.clone(),
                            highlight_id: h.id.clone(),
                            book_id: jb.book_id.clone(),
                            body: n.body.clone(),
                            created_at: n.created_at,
                            updated_at: n.updated_at,
                            deleted_at: n.deleted_at,
                        })?;
                        st.records_written += 1;
                    }
                }
            }
        }
        Ok(())
    })();
    match r {
        Ok(()) => {
            lib.conn.execute_batch("COMMIT")?;
            Ok(st)
        }
        Err(e) => {
            let _ = lib.conn.execute_batch("ROLLBACK");
            Err(e)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const EXAMPLE: &str = include_str!("../../../../shared/example.folio.json");
    const SCHEMA: &str = include_str!("../../../../shared/folio-annotations.v1.schema.json");

    fn strip_envelope(mut v: serde_json::Value) -> serde_json::Value {
        let o = v.as_object_mut().unwrap();
        for k in ["exported_at", "app", "device_id"] {
            o.remove(k);
        }
        v
    }

    #[test]
    fn example_validates_against_schema() {
        let schema: serde_json::Value = serde_json::from_str(SCHEMA).unwrap();
        let validator = jsonschema::validator_for(&schema).unwrap();
        let ex: serde_json::Value = serde_json::from_str(EXAMPLE).unwrap();
        assert!(
            validator.is_valid(&ex),
            "{:?}",
            validator
                .iter_errors(&ex)
                .map(|e| e.to_string())
                .collect::<Vec<_>>()
        );
    }

    #[test]
    fn round_trip_example() {
        let mut lib = Library::open_in_memory().unwrap();
        let doc = parse(EXAMPLE).unwrap();
        let st = import(&mut lib, &doc).unwrap();
        assert_eq!(st.books_added, 1);
        let out = export(&lib, None, "0.1.0").unwrap();
        let schema: serde_json::Value = serde_json::from_str(SCHEMA).unwrap();
        let out_v = serde_json::to_value(&out).unwrap();
        assert!(jsonschema::validator_for(&schema).unwrap().is_valid(&out_v));
        let a = strip_envelope(serde_json::from_str(EXAMPLE).unwrap());
        let b = strip_envelope(out_v);
        assert_eq!(a, b);
        // export → import → export again is stable
        let mut lib2 = Library::open_in_memory().unwrap();
        import(&mut lib2, &parse(&to_string(&out)).unwrap()).unwrap();
        let again =
            strip_envelope(serde_json::to_value(export(&lib2, None, "0.1.0").unwrap()).unwrap());
        assert_eq!(b, again);
    }

    #[test]
    fn unknown_fields_ignored_and_version_checked() {
        let mut v: serde_json::Value = serde_json::from_str(EXAMPLE).unwrap();
        v["future_field"] = serde_json::json!({"x": 1});
        v["books"][0]["shelf"] = serde_json::json!("x");
        assert!(parse(&v.to_string()).is_ok());
        v["version"] = serde_json::json!(2);
        assert!(matches!(parse(&v.to_string()), Err(ImportError::TooNew(2))));
        v["format"] = serde_json::json!("other");
        assert!(matches!(
            parse(&v.to_string()),
            Err(ImportError::WrongFormat)
        ));
    }

    #[test]
    fn merge_rule_newer_wins() {
        let mut lib = Library::open_in_memory().unwrap();
        let mut doc = parse(EXAMPLE).unwrap();
        import(&mut lib, &doc).unwrap();
        let hid = doc.books[0].highlights[0].id.clone();
        // older incoming change loses
        doc.books[0].highlights[0].color = HighlightColor::Blue;
        doc.books[0].highlights[0].updated_at -= 1;
        import(&mut lib, &doc).unwrap();
        assert_eq!(
            lib.highlight(&hid).unwrap().unwrap().color,
            HighlightColor::Yellow
        );
        // newer incoming change wins
        doc.books[0].highlights[0].updated_at += 10;
        import(&mut lib, &doc).unwrap();
        assert_eq!(
            lib.highlight(&hid).unwrap().unwrap().color,
            HighlightColor::Blue
        );
    }
}
