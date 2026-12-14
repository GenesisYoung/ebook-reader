-- Folio schema v1
PRAGMA user_version = 1;

-- Books (syncable): one book = one content hash
CREATE TABLE books (
    id              TEXT    PRIMARY KEY CHECK (length(id) = 64),  -- book_id, see 3.2
    title           TEXT    NOT NULL,
    author          TEXT,
    page_count      INTEGER NOT NULL CHECK (page_count > 0),
    file_size       INTEGER NOT NULL CHECK (file_size > 0),
    is_scanned      INTEGER NOT NULL DEFAULT 0 CHECK (is_scanned IN (0, 1)),
    has_outline     INTEGER NOT NULL DEFAULT 0 CHECK (has_outline IN (0, 1)),
    added_at        INTEGER NOT NULL,
    last_opened_at  INTEGER,
    updated_at      INTEGER NOT NULL,
    deleted_at      INTEGER
);
CREATE INDEX idx_books_last_opened ON books (last_opened_at DESC);
CREATE INDEX idx_books_title       ON books (title);

-- Local file locations (not synced): the same book may have several copies on this machine
CREATE TABLE book_locations (
    id              INTEGER PRIMARY KEY AUTOINCREMENT,
    book_id         TEXT    NOT NULL REFERENCES books (id) ON DELETE CASCADE,
    path            TEXT    NOT NULL,          -- absolute path (POSIX)
    bookmark_data   BLOB,                      -- macOS security-scoped bookmark; NULL on Linux
    file_size       INTEGER NOT NULL,
    file_mtime      INTEGER NOT NULL,          -- Unix milliseconds
    last_seen_at    INTEGER NOT NULL,
    is_missing      INTEGER NOT NULL DEFAULT 0 CHECK (is_missing IN (0, 1)),
    UNIQUE (book_id, path)
);
CREATE INDEX idx_book_locations_path ON book_locations (path);

-- Reading progress (syncable): one row per book
CREATE TABLE progress (
    book_id         TEXT    PRIMARY KEY REFERENCES books (id) ON DELETE CASCADE,
    page_index      INTEGER NOT NULL CHECK (page_index >= 0),
    offset_in_page  REAL    NOT NULL DEFAULT 0 CHECK (offset_in_page >= 0 AND offset_in_page < 1),
    fraction        REAL    NOT NULL DEFAULT 0 CHECK (fraction >= 0 AND fraction <= 1),
    device_id       TEXT    NOT NULL,
    updated_at      INTEGER NOT NULL
);

-- Per-book view state (syncable)
CREATE TABLE book_view_state (
    book_id         TEXT    PRIMARY KEY REFERENCES books (id) ON DELETE CASCADE,
    layout_mode     TEXT    NOT NULL DEFAULT 'continuous'
                    CHECK (layout_mode IN ('single', 'spread', 'continuous')),
    cover_offset    INTEGER NOT NULL DEFAULT 1 CHECK (cover_offset IN (0, 1)),
    zoom_mode       TEXT    NOT NULL DEFAULT 'fit_width'
                    CHECK (zoom_mode IN ('fit_width', 'fit_page', 'custom')),
    zoom_scale      REAL    NOT NULL DEFAULT 1.0 CHECK (zoom_scale >= 0.1 AND zoom_scale <= 8.0),
    rotation        INTEGER NOT NULL DEFAULT 0 CHECK (rotation IN (0, 90, 180, 270)),
    crop_mode       TEXT    NOT NULL DEFAULT 'none'
                    CHECK (crop_mode IN ('none', 'auto', 'manual')),
    crop_odd        TEXT,   -- JSON: {"x":0.08,"y":0.06,"w":0.84,"h":0.88}, see 3.5; pages with even page_index (pages 1, 3, 5, ...)
    crop_even       TEXT,   -- same as above; pages with odd page_index (pages 2, 4, 6, ...)
    updated_at      INTEGER NOT NULL
);

-- Bookmarks (syncable)
CREATE TABLE bookmarks (
    id              TEXT    PRIMARY KEY CHECK (length(id) = 36),
    book_id         TEXT    NOT NULL REFERENCES books (id) ON DELETE CASCADE,
    page_index      INTEGER NOT NULL CHECK (page_index >= 0),
    title           TEXT    NOT NULL,
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    deleted_at      INTEGER
);
CREATE INDEX idx_bookmarks_book ON bookmarks (book_id, page_index);

-- Highlights (syncable)
CREATE TABLE highlights (
    id              TEXT    PRIMARY KEY CHECK (length(id) = 36),
    book_id         TEXT    NOT NULL REFERENCES books (id) ON DELETE CASCADE,
    page_index      INTEGER NOT NULL CHECK (page_index >= 0),
    quads           TEXT    NOT NULL,          -- JSON array, see 3.4
    selected_text   TEXT    NOT NULL,
    color           TEXT    NOT NULL DEFAULT 'yellow'
                    CHECK (color IN ('yellow', 'green', 'blue', 'pink', 'purple')),
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    deleted_at      INTEGER
);
CREATE INDEX idx_highlights_book ON highlights (book_id, page_index);

-- Notes (syncable): attached to a highlight, at most one per highlight
CREATE TABLE notes (
    id              TEXT    PRIMARY KEY CHECK (length(id) = 36),
    highlight_id    TEXT    NOT NULL UNIQUE REFERENCES highlights (id) ON DELETE CASCADE,
    book_id         TEXT    NOT NULL REFERENCES books (id) ON DELETE CASCADE,
    body            TEXT    NOT NULL CHECK (length(body) <= 10000),
    created_at      INTEGER NOT NULL,
    updated_at      INTEGER NOT NULL,
    deleted_at      INTEGER
);
CREATE INDEX idx_notes_book ON notes (book_id);

-- Settings (local)
CREATE TABLE settings (
    key             TEXT    PRIMARY KEY,
    value           TEXT    NOT NULL           -- JSON-encoded value, e.g. 'true', '512', '"dark"'
);

-- Page text (local): P2 OCR results / text cache. v1 only creates the table.
CREATE TABLE page_text (
    book_id         TEXT    NOT NULL REFERENCES books (id) ON DELETE CASCADE,
    page_index      INTEGER NOT NULL,
    source          TEXT    NOT NULL CHECK (source IN ('pdf', 'ocr')),
    text            TEXT    NOT NULL,
    words           TEXT,                      -- JSON: [{"t":"word","q":[x1,y1,...,x4,y4]}...], coordinates as in 3.4
    created_at      INTEGER NOT NULL,
    PRIMARY KEY (book_id, page_index, source)
);
