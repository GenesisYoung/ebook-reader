//! SQLite library database (spec 3.3).

pub mod migrations;

use crate::models::*;
use crate::settings::{self, Settings};
use crate::{new_uuid, now_ms};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, Row};
use std::path::{Path, PathBuf};

pub const DB_FILE: &str = "library.sqlite";

pub struct Library {
    pub conn: Connection,
    pub read_only: bool,
    /// Set when a migration failed and the DB was backed up (spec 2.13).
    pub migration_error: Option<String>,
    device_id: String,
}

fn configure(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(
        "PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;",
    )
}

impl Library {
    /// Open (or create) the library at `dir/library.sqlite`. On migration
    /// failure: back up as `library.sqlite.bak-<timestamp>` and open read-only.
    pub fn open_dir(dir: &Path) -> anyhow::Result<Self> {
        std::fs::create_dir_all(dir)?;
        Self::open(&dir.join(DB_FILE))
    }

    pub fn open(path: &Path) -> anyhow::Result<Self> {
        let mut conn = Connection::open(path)?;
        configure(&conn)?;
        match migrations::migrate(&mut conn) {
            Ok(()) => Self::finish(conn, false, None),
            Err(e) => {
                drop(conn);
                let bak = PathBuf::from(format!("{}.bak-{}", path.display(), now_ms()));
                let _ = std::fs::copy(path, &bak);
                tracing::error!("migration failed: {e:#}; backed up to {}", bak.display());
                let conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
                conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;")?;
                Self::finish(conn, true, Some(format!("{e:#}")))
            }
        }
    }

    pub fn open_in_memory() -> anyhow::Result<Self> {
        let mut conn = Connection::open_in_memory()?;
        configure(&conn)?;
        migrations::migrate(&mut conn)?;
        Self::finish(conn, false, None)
    }

    fn finish(
        conn: Connection,
        read_only: bool,
        migration_error: Option<String>,
    ) -> anyhow::Result<Self> {
        let mut lib = Library {
            conn,
            read_only,
            migration_error,
            device_id: String::new(),
        };
        if !read_only {
            lib.seed_settings()?;
        }
        lib.device_id = lib
            .get_setting_raw("device_id")
            .ok()
            .flatten()
            .and_then(|v| serde_json::from_str(&v).ok())
            .unwrap_or_default();
        Ok(lib)
    }

    fn seed_settings(&mut self) -> rusqlite::Result<()> {
        let tx = self.conn.transaction()?;
        {
            let mut ins =
                tx.prepare("INSERT OR IGNORE INTO settings (key, value) VALUES (?1, ?2)")?;
            ins.execute(params![
                "device_id",
                serde_json::to_string(&new_uuid()).unwrap()
            ])?;
            ins.execute(params!["schema_created_at", now_ms().to_string()])?;
            for (k, v) in settings::DEFAULTS {
                ins.execute(params![k, v])?;
            }
        }
        tx.commit()
    }

    pub fn device_id(&self) -> &str {
        &self.device_id
    }

    // ---------- settings ----------

    pub fn get_setting_raw(&self, key: &str) -> rusqlite::Result<Option<String>> {
        self.conn
            .query_row("SELECT value FROM settings WHERE key = ?1", [key], |r| {
                r.get(0)
            })
            .optional()
    }

    pub fn set_setting_raw(&self, key: &str, json: &str) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO settings (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, json],
        )?;
        Ok(())
    }

    pub fn settings(&self) -> rusqlite::Result<Settings> {
        let mut st = self.conn.prepare("SELECT key, value FROM settings")?;
        let rows: Vec<(String, String)> = st
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
        Ok(Settings::from_pairs(
            rows.iter().map(|(k, v)| (k.as_str(), v.as_str())),
        ))
    }

    pub fn save_settings(&self, s: &Settings) -> rusqlite::Result<()> {
        for (k, v) in s.to_pairs() {
            self.set_setting_raw(&k, &v)?;
        }
        Ok(())
    }

    // ---------- books ----------

    fn book_from_row(r: &Row) -> rusqlite::Result<Book> {
        Ok(Book {
            id: r.get("id")?,
            title: r.get("title")?,
            author: r.get("author")?,
            page_count: r.get("page_count")?,
            file_size: r.get("file_size")?,
            is_scanned: r.get::<_, i64>("is_scanned")? != 0,
            has_outline: r.get::<_, i64>("has_outline")? != 0,
            added_at: r.get("added_at")?,
            last_opened_at: r.get("last_opened_at")?,
            updated_at: r.get("updated_at")?,
            deleted_at: r.get("deleted_at")?,
        })
    }

    pub fn book(&self, id: &str) -> rusqlite::Result<Option<Book>> {
        self.conn
            .query_row(
                "SELECT * FROM books WHERE id = ?1",
                [id],
                Self::book_from_row,
            )
            .optional()
    }

    pub fn insert_book(&self, b: &Book) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO books (id, title, author, page_count, file_size, is_scanned, has_outline, added_at, last_opened_at, updated_at, deleted_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            params![b.id, crate::text::nfc(&b.title), b.author.as_deref().map(crate::text::nfc), b.page_count, b.file_size,
                    b.is_scanned as i64, b.has_outline as i64, b.added_at, b.last_opened_at, b.updated_at, b.deleted_at],
        )?;
        Ok(())
    }

    /// Full replace of a book row (used by JSON import merge).
    pub fn replace_book(&self, b: &Book) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE books SET title=?2, author=?3, page_count=?4, file_size=?5, is_scanned=?6, added_at=?7, updated_at=?8, deleted_at=?9 WHERE id=?1",
            params![b.id, crate::text::nfc(&b.title), b.author.as_deref().map(crate::text::nfc), b.page_count, b.file_size,
                    b.is_scanned as i64, b.added_at, b.updated_at, b.deleted_at],
        )?;
        Ok(())
    }

    pub fn set_book_flags(
        &self,
        id: &str,
        is_scanned: bool,
        has_outline: bool,
    ) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE books SET is_scanned=?2, has_outline=?3, updated_at=?4 WHERE id=?1",
            params![id, is_scanned as i64, has_outline as i64, now_ms()],
        )?;
        Ok(())
    }

    pub fn update_book_meta(
        &self,
        id: &str,
        title: &str,
        author: Option<&str>,
    ) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE books SET title=?2, author=?3, updated_at=?4 WHERE id=?1",
            params![
                id,
                crate::text::nfc(title),
                author.map(crate::text::nfc),
                now_ms()
            ],
        )?;
        Ok(())
    }

    pub fn touch_opened(&self, id: &str) -> rusqlite::Result<()> {
        let t = now_ms();
        self.conn.execute(
            "UPDATE books SET last_opened_at=?2, updated_at=?2 WHERE id=?1",
            params![id, t],
        )?;
        Ok(())
    }

    /// Remove from library (soft delete; file untouched, annotations kept).
    pub fn soft_delete_book(&self, id: &str) -> rusqlite::Result<()> {
        let t = now_ms();
        self.conn.execute(
            "UPDATE books SET deleted_at=?2, updated_at=?2 WHERE id=?1",
            params![id, t],
        )?;
        Ok(())
    }

    pub fn undelete_book(&self, id: &str) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE books SET deleted_at=NULL, updated_at=?2 WHERE id=?1",
            params![id, now_ms()],
        )?;
        Ok(())
    }

    /// All non-deleted books with progress fraction and a usable location.
    pub fn library(&self) -> rusqlite::Result<Vec<LibraryEntry>> {
        let mut st = self.conn.prepare(
            "SELECT b.*, p.fraction AS frac,
                (SELECT path FROM book_locations l WHERE l.book_id = b.id ORDER BY l.is_missing ASC, l.last_seen_at DESC LIMIT 1) AS loc,
                (SELECT MIN(is_missing) FROM book_locations l WHERE l.book_id = b.id) AS miss
             FROM books b LEFT JOIN progress p ON p.book_id = b.id
             WHERE b.deleted_at IS NULL",
        )?;
        let v = st
            .query_map([], |r| {
                Ok(LibraryEntry {
                    book: Self::book_from_row(r)?,
                    fraction: r.get("frac")?,
                    path: r.get("loc")?,
                    missing: r
                        .get::<_, Option<i64>>("miss")?
                        .map(|m| m != 0)
                        .unwrap_or(true),
                })
            })?
            .collect::<Result<_, _>>()?;
        Ok(v)
    }

    // ---------- locations ----------

    pub fn upsert_location(
        &self,
        book_id: &str,
        path: &str,
        size: i64,
        mtime: i64,
    ) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO book_locations (book_id, path, file_size, file_mtime, last_seen_at, is_missing)
             VALUES (?1, ?2, ?3, ?4, ?5, 0)
             ON CONFLICT(book_id, path) DO UPDATE SET file_size=excluded.file_size, file_mtime=excluded.file_mtime,
               last_seen_at=excluded.last_seen_at, is_missing=0",
            params![book_id, path, size, mtime, now_ms()],
        )?;
        Ok(())
    }

    fn loc_from_row(r: &Row) -> rusqlite::Result<BookLocation> {
        Ok(BookLocation {
            id: r.get("id")?,
            book_id: r.get("book_id")?,
            path: r.get("path")?,
            file_size: r.get("file_size")?,
            file_mtime: r.get("file_mtime")?,
            last_seen_at: r.get("last_seen_at")?,
            is_missing: r.get::<_, i64>("is_missing")? != 0,
        })
    }

    /// Quick check (spec 2.10 #3): a known (path, size, mtime) maps to its book without rehashing.
    pub fn find_location(
        &self,
        path: &str,
        size: i64,
        mtime: i64,
    ) -> rusqlite::Result<Option<BookLocation>> {
        self.conn
            .query_row(
                "SELECT * FROM book_locations WHERE path=?1 AND file_size=?2 AND file_mtime=?3 LIMIT 1",
                params![path, size, mtime],
                Self::loc_from_row,
            )
            .optional()
    }

    pub fn locations(&self, book_id: &str) -> rusqlite::Result<Vec<BookLocation>> {
        let mut st = self.conn.prepare(
            "SELECT * FROM book_locations WHERE book_id=?1 ORDER BY is_missing, last_seen_at DESC",
        )?;
        let v = st
            .query_map([book_id], Self::loc_from_row)?
            .collect::<Result<_, _>>()?;
        Ok(v)
    }

    pub fn set_location_missing(&self, id: i64, missing: bool) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE book_locations SET is_missing=?2 WHERE id=?1",
            params![id, missing as i64],
        )?;
        Ok(())
    }

    /// Re-check every stored location on disk and update `is_missing`
    /// (spec 2.13: missing files show a badge in the library). Returns the
    /// number of locations whose flag changed.
    pub fn refresh_missing(&self) -> rusqlite::Result<usize> {
        let rows: Vec<(i64, String, bool)> = {
            let mut st = self
                .conn
                .prepare("SELECT id, path, is_missing FROM book_locations")?;
            let v = st
                .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? != 0)))?
                .collect::<Result<_, _>>()?;
            v
        };
        let mut changed = 0;
        let tx = self.conn.unchecked_transaction()?;
        for (id, path, was_missing) in rows {
            let missing = !std::path::Path::new(&path).is_file();
            if missing != was_missing {
                tx.execute(
                    "UPDATE book_locations SET is_missing=?2 WHERE id=?1",
                    params![id, missing as i64],
                )?;
                changed += 1;
            }
        }
        tx.commit()?;
        Ok(changed)
    }

    // ---------- progress ----------

    pub fn progress(&self, book_id: &str) -> rusqlite::Result<Option<Progress>> {
        self.conn
            .query_row("SELECT * FROM progress WHERE book_id=?1", [book_id], |r| {
                Ok(Progress {
                    book_id: r.get("book_id")?,
                    page_index: r.get("page_index")?,
                    offset_in_page: r.get("offset_in_page")?,
                    fraction: r.get("fraction")?,
                    device_id: r.get("device_id")?,
                    updated_at: r.get("updated_at")?,
                })
            })
            .optional()
    }

    pub fn put_progress(&self, p: &Progress) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO progress (book_id, page_index, offset_in_page, fraction, device_id, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)
             ON CONFLICT(book_id) DO UPDATE SET page_index=excluded.page_index, offset_in_page=excluded.offset_in_page,
               fraction=excluded.fraction, device_id=excluded.device_id, updated_at=excluded.updated_at",
            params![p.book_id, p.page_index, p.offset_in_page.clamp(0.0, 0.999_999), p.fraction.clamp(0.0, 1.0), p.device_id, p.updated_at],
        )?;
        Ok(())
    }

    pub fn save_progress(
        &self,
        book_id: &str,
        page_index: usize,
        offset: f64,
        fraction: f64,
    ) -> rusqlite::Result<()> {
        let p = Progress {
            book_id: book_id.into(),
            page_index: page_index as i64,
            offset_in_page: offset,
            fraction,
            device_id: self.device_id.clone(),
            updated_at: now_ms(),
        };
        self.put_progress(&p)
    }

    // ---------- view state ----------

    pub fn view_state(&self, book_id: &str) -> rusqlite::Result<Option<ViewState>> {
        self.conn
            .query_row(
                "SELECT * FROM book_view_state WHERE book_id=?1",
                [book_id],
                |r| {
                    Ok(ViewState {
                        book_id: r.get("book_id")?,
                        layout_mode: LayoutMode::parse(&r.get::<_, String>("layout_mode")?)
                            .unwrap_or_default(),
                        cover_offset: r.get::<_, i64>("cover_offset")? != 0,
                        zoom_mode: ZoomMode::parse(&r.get::<_, String>("zoom_mode")?)
                            .unwrap_or_default(),
                        zoom_scale: r.get("zoom_scale")?,
                        rotation: r.get("rotation")?,
                        crop_mode: CropMode::parse(&r.get::<_, String>("crop_mode")?)
                            .unwrap_or_default(),
                        crop_odd: r
                            .get::<_, Option<String>>("crop_odd")?
                            .and_then(|s| CropBox::from_json(&s)),
                        crop_even: r
                            .get::<_, Option<String>>("crop_even")?
                            .and_then(|s| CropBox::from_json(&s)),
                        updated_at: r.get("updated_at")?,
                    })
                },
            )
            .optional()
    }

    pub fn put_view_state(&self, v: &ViewState) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO book_view_state (book_id, layout_mode, cover_offset, zoom_mode, zoom_scale, rotation, crop_mode, crop_odd, crop_even, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
             ON CONFLICT(book_id) DO UPDATE SET layout_mode=excluded.layout_mode, cover_offset=excluded.cover_offset,
               zoom_mode=excluded.zoom_mode, zoom_scale=excluded.zoom_scale, rotation=excluded.rotation, crop_mode=excluded.crop_mode,
               crop_odd=excluded.crop_odd, crop_even=excluded.crop_even, updated_at=excluded.updated_at",
            params![v.book_id, v.layout_mode.as_str(), v.cover_offset as i64, v.zoom_mode.as_str(), v.zoom_scale.clamp(0.1, 8.0),
                    v.rotation, v.crop_mode.as_str(), v.crop_odd.map(|c| c.to_json()), v.crop_even.map(|c| c.to_json()), v.updated_at],
        )?;
        Ok(())
    }

    /// View state for a book, or defaults from settings for a new one.
    pub fn view_state_or_default(&self, book: &Book) -> rusqlite::Result<ViewState> {
        if let Some(v) = self.view_state(&book.id)? {
            return Ok(v);
        }
        let s = self.settings()?;
        Ok(ViewState {
            book_id: book.id.clone(),
            layout_mode: LayoutMode::parse(&s.default_layout).unwrap_or_default(),
            cover_offset: s.default_cover_offset,
            zoom_mode: ZoomMode::parse(&s.default_zoom).unwrap_or_default(),
            zoom_scale: 1.0,
            rotation: 0,
            crop_mode: if book.is_scanned && s.auto_crop_scanned {
                CropMode::Auto
            } else {
                CropMode::None
            },
            crop_odd: None,
            crop_even: None,
            updated_at: now_ms(),
        })
    }

    // ---------- bookmarks ----------

    fn bm_from_row(r: &Row) -> rusqlite::Result<Bookmark> {
        Ok(Bookmark {
            id: r.get("id")?,
            book_id: r.get("book_id")?,
            page_index: r.get("page_index")?,
            title: r.get("title")?,
            created_at: r.get("created_at")?,
            updated_at: r.get("updated_at")?,
            deleted_at: r.get("deleted_at")?,
        })
    }

    pub fn bookmarks(
        &self,
        book_id: &str,
        include_deleted: bool,
    ) -> rusqlite::Result<Vec<Bookmark>> {
        let sql = if include_deleted {
            "SELECT * FROM bookmarks WHERE book_id=?1 ORDER BY page_index, created_at"
        } else {
            "SELECT * FROM bookmarks WHERE book_id=?1 AND deleted_at IS NULL ORDER BY page_index, created_at"
        };
        let mut st = self.conn.prepare(sql)?;
        let v = st
            .query_map([book_id], Self::bm_from_row)?
            .collect::<Result<_, _>>()?;
        Ok(v)
    }

    pub fn bookmark(&self, id: &str) -> rusqlite::Result<Option<Bookmark>> {
        self.conn
            .query_row(
                "SELECT * FROM bookmarks WHERE id=?1",
                [id],
                Self::bm_from_row,
            )
            .optional()
    }

    pub fn put_bookmark(&self, b: &Bookmark) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO bookmarks (id, book_id, page_index, title, created_at, updated_at, deleted_at) VALUES (?1,?2,?3,?4,?5,?6,?7)
             ON CONFLICT(id) DO UPDATE SET page_index=excluded.page_index, title=excluded.title, created_at=excluded.created_at,
               updated_at=excluded.updated_at, deleted_at=excluded.deleted_at",
            params![b.id, b.book_id, b.page_index, crate::text::nfc(&b.title), b.created_at, b.updated_at, b.deleted_at],
        )?;
        Ok(())
    }

    /// Toggle the bookmark on a page. Returns Some(new bookmark) if added, None if removed.
    pub fn toggle_bookmark(
        &self,
        book_id: &str,
        page_index: usize,
        default_title: &str,
    ) -> rusqlite::Result<Option<Bookmark>> {
        let t = now_ms();
        let n = self.conn.execute(
            "UPDATE bookmarks SET deleted_at=?3, updated_at=?3 WHERE book_id=?1 AND page_index=?2 AND deleted_at IS NULL",
            params![book_id, page_index as i64, t],
        )?;
        if n > 0 {
            return Ok(None);
        }
        let b = Bookmark {
            id: new_uuid(),
            book_id: book_id.into(),
            page_index: page_index as i64,
            title: default_title.into(),
            created_at: t,
            updated_at: t,
            deleted_at: None,
        };
        self.put_bookmark(&b)?;
        Ok(Some(b))
    }

    pub fn rename_bookmark(&self, id: &str, title: &str) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE bookmarks SET title=?2, updated_at=?3 WHERE id=?1",
            params![id, crate::text::nfc(title), now_ms()],
        )?;
        Ok(())
    }

    pub fn delete_bookmark(&self, id: &str) -> rusqlite::Result<()> {
        let t = now_ms();
        self.conn.execute(
            "UPDATE bookmarks SET deleted_at=?2, updated_at=?2 WHERE id=?1",
            params![id, t],
        )?;
        Ok(())
    }

    // ---------- highlights & notes ----------

    fn hl_from_row(r: &Row) -> rusqlite::Result<Highlight> {
        let q: String = r.get("quads")?;
        Ok(Highlight {
            id: r.get("id")?,
            book_id: r.get("book_id")?,
            page_index: r.get("page_index")?,
            quads: serde_json::from_str(&q).unwrap_or_default(),
            selected_text: r.get("selected_text")?,
            color: HighlightColor::parse(&r.get::<_, String>("color")?)
                .unwrap_or(HighlightColor::Yellow),
            created_at: r.get("created_at")?,
            updated_at: r.get("updated_at")?,
            deleted_at: r.get("deleted_at")?,
        })
    }

    pub fn highlights(
        &self,
        book_id: &str,
        include_deleted: bool,
    ) -> rusqlite::Result<Vec<Highlight>> {
        let sql = if include_deleted {
            "SELECT * FROM highlights WHERE book_id=?1 ORDER BY page_index, created_at"
        } else {
            "SELECT * FROM highlights WHERE book_id=?1 AND deleted_at IS NULL ORDER BY page_index, created_at"
        };
        let mut st = self.conn.prepare(sql)?;
        let v = st
            .query_map([book_id], Self::hl_from_row)?
            .collect::<Result<_, _>>()?;
        Ok(v)
    }

    pub fn highlight(&self, id: &str) -> rusqlite::Result<Option<Highlight>> {
        self.conn
            .query_row(
                "SELECT * FROM highlights WHERE id=?1",
                [id],
                Self::hl_from_row,
            )
            .optional()
    }

    pub fn put_highlight(&self, h: &Highlight) -> rusqlite::Result<()> {
        let quads: Vec<Vec<f64>> = h
            .quads
            .iter()
            .map(|q| q.iter().map(|v| crate::round3(*v)).collect())
            .collect();
        self.conn.execute(
            "INSERT INTO highlights (id, book_id, page_index, quads, selected_text, color, created_at, updated_at, deleted_at)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)
             ON CONFLICT(id) DO UPDATE SET page_index=excluded.page_index, quads=excluded.quads, selected_text=excluded.selected_text,
               color=excluded.color, created_at=excluded.created_at, updated_at=excluded.updated_at, deleted_at=excluded.deleted_at",
            params![h.id, h.book_id, h.page_index, serde_json::to_string(&quads).unwrap(), crate::text::nfc(&h.selected_text),
                    h.color.as_str(), h.created_at, h.updated_at, h.deleted_at],
        )?;
        Ok(())
    }

    pub fn add_highlight(
        &self,
        book_id: &str,
        page_index: usize,
        quads: Vec<Quad>,
        text: &str,
        color: HighlightColor,
    ) -> rusqlite::Result<Highlight> {
        let t = now_ms();
        let h = Highlight {
            id: new_uuid(),
            book_id: book_id.into(),
            page_index: page_index as i64,
            quads,
            selected_text: text.into(),
            color,
            created_at: t,
            updated_at: t,
            deleted_at: None,
        };
        self.put_highlight(&h)?;
        Ok(h)
    }

    pub fn set_highlight_color(&self, id: &str, color: HighlightColor) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE highlights SET color=?2, updated_at=?3 WHERE id=?1",
            params![id, color.as_str(), now_ms()],
        )?;
        Ok(())
    }

    /// Soft-delete a highlight and its note (spec 3.3 notes).
    pub fn delete_highlight(&mut self, id: &str) -> rusqlite::Result<()> {
        let t = now_ms();
        let tx = self.conn.transaction()?;
        tx.execute(
            "UPDATE highlights SET deleted_at=?2, updated_at=?2 WHERE id=?1",
            params![id, t],
        )?;
        tx.execute("UPDATE notes SET deleted_at=?2, updated_at=?2 WHERE highlight_id=?1 AND deleted_at IS NULL", params![id, t])?;
        tx.commit()
    }

    fn note_from_row(r: &Row) -> rusqlite::Result<Note> {
        Ok(Note {
            id: r.get("id")?,
            highlight_id: r.get("highlight_id")?,
            book_id: r.get("book_id")?,
            body: r.get("body")?,
            created_at: r.get("created_at")?,
            updated_at: r.get("updated_at")?,
            deleted_at: r.get("deleted_at")?,
        })
    }

    pub fn note_for(&self, highlight_id: &str) -> rusqlite::Result<Option<Note>> {
        self.conn
            .query_row(
                "SELECT * FROM notes WHERE highlight_id=?1",
                [highlight_id],
                Self::note_from_row,
            )
            .optional()
    }

    pub fn notes(&self, book_id: &str) -> rusqlite::Result<Vec<Note>> {
        let mut st = self.conn.prepare("SELECT * FROM notes WHERE book_id=?1")?;
        let v = st
            .query_map([book_id], Self::note_from_row)?
            .collect::<Result<_, _>>()?;
        Ok(v)
    }

    pub fn put_note(&self, n: &Note) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO notes (id, highlight_id, book_id, body, created_at, updated_at, deleted_at) VALUES (?1,?2,?3,?4,?5,?6,?7)
             ON CONFLICT(id) DO UPDATE SET body=excluded.body, created_at=excluded.created_at, updated_at=excluded.updated_at,
               deleted_at=excluded.deleted_at",
            params![n.id, n.highlight_id, n.book_id, crate::text::nfc(&n.body), n.created_at, n.updated_at, n.deleted_at],
        )?;
        Ok(())
    }

    /// Set (or clear with an empty body) the note on a highlight. Max 10,000 chars.
    pub fn set_note(&self, highlight_id: &str, book_id: &str, body: &str) -> rusqlite::Result<()> {
        let body: String = crate::text::nfc(body).chars().take(10_000).collect();
        let t = now_ms();
        match self.note_for(highlight_id)? {
            Some(mut n) => {
                n.body = body.clone();
                n.updated_at = t;
                n.deleted_at = if body.trim().is_empty() {
                    Some(t)
                } else {
                    None
                };
                self.put_note(&n)
            }
            None if body.trim().is_empty() => Ok(()),
            None => self.put_note(&Note {
                id: new_uuid(),
                highlight_id: highlight_id.into(),
                book_id: book_id.into(),
                body,
                created_at: t,
                updated_at: t,
                deleted_at: None,
            }),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub fn sample_book(id_char: char) -> Book {
        Book {
            id: std::iter::repeat_n(id_char, 64).collect(),
            title: "T".into(),
            author: None,
            page_count: 10,
            file_size: 1234,
            is_scanned: false,
            has_outline: false,
            added_at: 1,
            last_opened_at: None,
            updated_at: 1,
            deleted_at: None,
        }
    }

    #[test]
    fn schema_matches_shared_file_and_version() {
        let lib = Library::open_in_memory().unwrap();
        assert_eq!(migrations::user_version(&lib.conn).unwrap(), 1);
        // The embedded DDL is the shared file, byte for byte.
        let spec_ddl = include_str!("../../../../shared/schema_v1.sql");
        assert_eq!(migrations::SCHEMA_V1, spec_ddl);
        for t in [
            "books",
            "book_locations",
            "progress",
            "book_view_state",
            "bookmarks",
            "highlights",
            "notes",
            "settings",
            "page_text",
        ] {
            let n: i64 = lib
                .conn
                .query_row(
                    "SELECT count(*) FROM sqlite_master WHERE type='table' AND name=?1",
                    [t],
                    |r| r.get(0),
                )
                .unwrap();
            assert_eq!(n, 1, "{t}");
        }
        let fk: i64 = lib
            .conn
            .query_row("PRAGMA foreign_keys", [], |r| r.get(0))
            .unwrap();
        assert_eq!(fk, 1);
    }

    #[test]
    fn required_settings_seeded() {
        let lib = Library::open_in_memory().unwrap();
        assert_eq!(lib.device_id().len(), 36);
        assert!(lib.get_setting_raw("schema_created_at").unwrap().is_some());
        for (k, _) in settings::DEFAULTS {
            assert!(lib.get_setting_raw(k).unwrap().is_some(), "{k}");
        }
    }

    #[test]
    fn file_db_reopen_and_wal() {
        let dir = tempfile::tempdir().unwrap();
        let id = {
            let lib = Library::open_dir(dir.path()).unwrap();
            let mode: String = lib
                .conn
                .query_row("PRAGMA journal_mode", [], |r| r.get(0))
                .unwrap();
            assert_eq!(mode, "wal");
            lib.device_id().to_string()
        };
        let lib = Library::open_dir(dir.path()).unwrap();
        assert_eq!(lib.device_id(), id, "device id stable");
        assert!(!lib.read_only);
    }

    #[test]
    fn newer_schema_opens_read_only_with_backup() {
        let dir = tempfile::tempdir().unwrap();
        let p = dir.path().join(DB_FILE);
        {
            let c = Connection::open(&p).unwrap();
            c.execute_batch("PRAGMA user_version = 99;").unwrap();
        }
        let lib = Library::open(&p).unwrap();
        assert!(lib.read_only);
        assert!(lib.migration_error.is_some());
        let baks = std::fs::read_dir(dir.path())
            .unwrap()
            .filter(|e| {
                e.as_ref()
                    .unwrap()
                    .file_name()
                    .to_string_lossy()
                    .contains(".bak-")
            })
            .count();
        assert_eq!(baks, 1);
    }

    #[test]
    fn bookmarks_toggle_and_soft_delete_highlight_cascades_note() {
        let mut lib = Library::open_in_memory().unwrap();
        let b = sample_book('a');
        lib.insert_book(&b).unwrap();
        assert!(lib.toggle_bookmark(&b.id, 3, "Page 4").unwrap().is_some());
        assert_eq!(lib.bookmarks(&b.id, false).unwrap().len(), 1);
        assert!(lib.toggle_bookmark(&b.id, 3, "Page 4").unwrap().is_none());
        assert_eq!(lib.bookmarks(&b.id, false).unwrap().len(), 0);
        assert_eq!(lib.bookmarks(&b.id, true).unwrap().len(), 1);

        let h = lib
            .add_highlight(
                &b.id,
                2,
                vec![[0.0, 2.0, 1.0, 2.0, 0.0, 1.0, 1.0, 1.0]],
                "x",
                HighlightColor::Green,
            )
            .unwrap();
        lib.set_note(&h.id, &b.id, "note").unwrap();
        lib.delete_highlight(&h.id).unwrap();
        assert!(lib.highlight(&h.id).unwrap().unwrap().deleted_at.is_some());
        assert!(lib.note_for(&h.id).unwrap().unwrap().deleted_at.is_some());
    }

    #[test]
    fn library_listing_and_locations() {
        let lib = Library::open_in_memory().unwrap();
        let b = sample_book('b');
        lib.insert_book(&b).unwrap();
        let e = &lib.library().unwrap()[0];
        assert!(e.missing && e.path.is_none() && e.fraction.is_none());
        lib.upsert_location(&b.id, "/x/y.pdf", 1234, 99).unwrap();
        lib.upsert_location(&b.id, "/x/y.pdf", 1234, 99).unwrap();
        assert_eq!(lib.locations(&b.id).unwrap().len(), 1);
        assert!(lib.find_location("/x/y.pdf", 1234, 99).unwrap().is_some());
        assert!(lib.find_location("/x/y.pdf", 1234, 100).unwrap().is_none());
        lib.save_progress(&b.id, 4, 0.5, 0.45).unwrap();
        let e = &lib.library().unwrap()[0];
        assert_eq!(e.fraction, Some(0.45));
        assert!(!e.missing);
        lib.soft_delete_book(&b.id).unwrap();
        assert!(lib.library().unwrap().is_empty());
    }

    #[test]
    fn refresh_missing_tracks_files_on_disk() {
        let dir = tempfile::tempdir().unwrap();
        let f = dir.path().join("book.pdf");
        std::fs::write(&f, b"%PDF-1.4").unwrap();
        let lib = Library::open_in_memory().unwrap();
        let b = sample_book('m');
        lib.insert_book(&b).unwrap();
        let p = f.to_string_lossy().to_string();
        lib.upsert_location(&b.id, &p, 8, 1).unwrap();
        assert_eq!(lib.refresh_missing().unwrap(), 0);
        assert!(!lib.library().unwrap()[0].missing);
        std::fs::remove_file(&f).unwrap();
        assert_eq!(lib.refresh_missing().unwrap(), 1);
        assert!(lib.library().unwrap()[0].missing);
        std::fs::write(&f, b"%PDF-1.4").unwrap();
        assert_eq!(lib.refresh_missing().unwrap(), 1);
        assert!(!lib.library().unwrap()[0].missing);
    }

    #[test]
    fn view_state_defaults_for_scanned() {
        let lib = Library::open_in_memory().unwrap();
        let mut b = sample_book('c');
        b.is_scanned = true;
        lib.insert_book(&b).unwrap();
        let v = lib.view_state_or_default(&b).unwrap();
        assert_eq!(v.crop_mode, CropMode::Auto);
        assert_eq!(v.layout_mode, LayoutMode::Continuous);
        let mut v2 = v.clone();
        v2.crop_odd = Some(CropBox {
            x: 0.0811,
            y: 0.1,
            w: 0.8,
            h: 0.8,
        });
        lib.put_view_state(&v2).unwrap();
        assert_eq!(
            lib.view_state(&b.id).unwrap().unwrap().crop_odd.unwrap().x,
            0.081
        );
    }
}
