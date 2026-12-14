//! Data and cache directories (spec 3.3).

use std::path::PathBuf;

/// `$FOLIO_DATA_DIR` (tests) or `$XDG_DATA_HOME/folio`.
pub fn data_dir() -> PathBuf {
    if let Ok(d) = std::env::var("FOLIO_DATA_DIR") {
        return PathBuf::from(d);
    }
    glib::user_data_dir().join("folio")
}

/// Cache dir for covers: `$XDG_CACHE_HOME/folio` (or under FOLIO_DATA_DIR in tests).
pub fn cache_dir() -> PathBuf {
    if let Ok(d) = std::env::var("FOLIO_DATA_DIR") {
        return PathBuf::from(d).join("cache");
    }
    glib::user_cache_dir().join("folio")
}

pub fn covers_dir() -> PathBuf {
    cache_dir().join("covers")
}

pub fn cover_path(book_id: &str) -> PathBuf {
    covers_dir().join(format!("{book_id}.png"))
}
