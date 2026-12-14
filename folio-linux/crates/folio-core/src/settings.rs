//! Preferences (spec 2.11), stored as JSON values in the `settings` table.

use serde::{Deserialize, Serialize};

/// (key, default JSON value) for every key from spec 2.11.
pub const DEFAULTS: &[(&str, &str)] = &[
    ("restore_session", "true"),
    ("ui_language", "\"system\""),
    ("theme", "\"system\""),
    ("dark_page_mode", "\"invert\""),
    ("dark_preserve_images", "true"),
    ("default_layout", "\"continuous\""),
    ("default_zoom", "\"fit_width\""),
    ("default_cover_offset", "true"),
    ("auto_crop_scanned", "true"),
    ("page_gap_pt", "8"),
    ("page_turn_animation", "true"),
    ("default_highlight_color", "\"yellow\""),
    ("cache_limit_mb", "512"),
    ("prefetch_pages", "2"),
];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Settings {
    pub restore_session: bool,
    pub ui_language: String,
    pub theme: String,
    pub dark_page_mode: String,
    pub dark_preserve_images: bool,
    pub default_layout: String,
    pub default_zoom: String,
    pub default_cover_offset: bool,
    pub auto_crop_scanned: bool,
    pub page_gap_pt: u32,
    pub page_turn_animation: bool,
    pub default_highlight_color: String,
    pub cache_limit_mb: u32,
    pub prefetch_pages: u32,
}

impl Default for Settings {
    fn default() -> Self {
        Self::from_pairs(std::iter::empty())
    }
}

impl Settings {
    /// Build from (key, json) pairs; missing or invalid keys fall back to defaults.
    pub fn from_pairs<'a>(pairs: impl Iterator<Item = (&'a str, &'a str)>) -> Self {
        let mut map = serde_json::Map::new();
        for (k, v) in DEFAULTS {
            map.insert((*k).into(), serde_json::from_str(v).unwrap());
        }
        for (k, v) in pairs {
            if map.contains_key(k) {
                if let Ok(val) = serde_json::from_str(v) {
                    map.insert(k.into(), val);
                }
            }
        }
        let mut s: Settings = serde_json::from_value(serde_json::Value::Object(map.clone()))
            .unwrap_or_else(|_| {
                let mut d = serde_json::Map::new();
                for (k, v) in DEFAULTS {
                    d.insert((*k).into(), serde_json::from_str(v).unwrap());
                }
                serde_json::from_value(serde_json::Value::Object(d)).unwrap()
            });
        s.clamp();
        s
    }

    pub fn clamp(&mut self) {
        self.page_gap_pt = self.page_gap_pt.min(32);
        self.cache_limit_mb = self.cache_limit_mb.clamp(128, 2048);
        self.prefetch_pages = self.prefetch_pages.min(6);
    }

    pub fn to_pairs(&self) -> Vec<(String, String)> {
        let v = serde_json::to_value(self).unwrap();
        v.as_object()
            .unwrap()
            .iter()
            .map(|(k, v)| (k.clone(), v.to_string()))
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn defaults_and_override() {
        let s = Settings::default();
        assert_eq!(s.cache_limit_mb, 512);
        assert_eq!(s.theme, "system");
        let s = Settings::from_pairs(
            [
                ("theme", "\"dark\""),
                ("cache_limit_mb", "9999"),
                ("bogus", "1"),
            ]
            .into_iter(),
        );
        assert_eq!(s.theme, "dark");
        assert_eq!(s.cache_limit_mb, 2048);
        assert_eq!(s.to_pairs().len(), DEFAULTS.len());
    }
}
