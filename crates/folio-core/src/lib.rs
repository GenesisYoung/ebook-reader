//! Folio core: platform-independent models, database, hashing, export,
//! crop algorithm and geometry. No GTK or PDFium dependency.

pub mod book_id;
pub mod crop;
pub mod db;
pub mod export;
pub mod geometry;
pub mod history;
pub mod models;
pub mod progress;
pub mod quads;
pub mod settings;
pub mod text;

/// Current time as Unix milliseconds (UTC).
pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// New lowercase hyphenated UUID v4 (36 chars), per spec 3.1.
pub fn new_uuid() -> String {
    uuid::Uuid::new_v4().hyphenated().to_string()
}

/// Round to 3 decimal places (spec 3.1 / 3.4).
pub fn round3(v: f64) -> f64 {
    (v * 1000.0).round() / 1000.0
}
