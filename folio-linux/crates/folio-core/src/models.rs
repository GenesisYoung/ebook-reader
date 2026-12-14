//! Data model types mirroring the v1 schema (spec 3.3).

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum LayoutMode {
    Single,
    Spread,
    #[default]
    Continuous,
}

impl LayoutMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Single => "single",
            Self::Spread => "spread",
            Self::Continuous => "continuous",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "single" => Self::Single,
            "spread" => Self::Spread,
            "continuous" => Self::Continuous,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ZoomMode {
    #[default]
    FitWidth,
    FitPage,
    Custom,
}

impl ZoomMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::FitWidth => "fit_width",
            Self::FitPage => "fit_page",
            Self::Custom => "custom",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "fit_width" => Self::FitWidth,
            "fit_page" => Self::FitPage,
            "custom" => Self::Custom,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum CropMode {
    #[default]
    None,
    Auto,
    Manual,
}

impl CropMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "none",
            Self::Auto => "auto",
            Self::Manual => "manual",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s {
            "none" => Self::None,
            "auto" => Self::Auto,
            "manual" => Self::Manual,
            _ => return None,
        })
    }
}

/// Normalized crop box in display coordinates (spec 3.5): top-left origin, y down.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct CropBox {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl CropBox {
    pub const FULL: CropBox = CropBox {
        x: 0.0,
        y: 0.0,
        w: 1.0,
        h: 1.0,
    };

    pub fn rounded(self) -> Self {
        use crate::round3;
        CropBox {
            x: round3(self.x),
            y: round3(self.y),
            w: round3(self.w),
            h: round3(self.h),
        }
    }
    pub fn to_json(self) -> String {
        serde_json::to_string(&self.rounded()).unwrap()
    }
    pub fn from_json(s: &str) -> Option<Self> {
        let b: CropBox = serde_json::from_str(s).ok()?;
        b.is_valid().then_some(b)
    }
    pub fn is_valid(&self) -> bool {
        let ok = |v: f64| (0.0..=1.0).contains(&v);
        ok(self.x)
            && ok(self.y)
            && self.w > 0.0
            && self.h > 0.0
            && self.x + self.w <= 1.0 + 1e-9
            && self.y + self.h <= 1.0 + 1e-9
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Hash)]
#[serde(rename_all = "snake_case")]
pub enum HighlightColor {
    Yellow,
    Green,
    Blue,
    Pink,
    Purple,
}

impl HighlightColor {
    pub const ALL: [HighlightColor; 5] = [
        Self::Yellow,
        Self::Green,
        Self::Blue,
        Self::Pink,
        Self::Purple,
    ];
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Yellow => "yellow",
            Self::Green => "green",
            Self::Blue => "blue",
            Self::Pink => "pink",
            Self::Purple => "purple",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|c| c.as_str() == s)
    }
    /// Display RGB (spec 2.7).
    pub fn rgb(self) -> (u8, u8, u8) {
        match self {
            Self::Yellow => (0xFF, 0xD6, 0x0A),
            Self::Green => (0x30, 0xD1, 0x58),
            Self::Blue => (0x64, 0xD2, 0xFF),
            Self::Pink => (0xFF, 0x64, 0x82),
            Self::Purple => (0xBF, 0x5A, 0xF2),
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Book {
    pub id: String,
    pub title: String,
    pub author: Option<String>,
    pub page_count: i64,
    pub file_size: i64,
    pub is_scanned: bool,
    pub has_outline: bool,
    pub added_at: i64,
    pub last_opened_at: Option<i64>,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BookLocation {
    pub id: i64,
    pub book_id: String,
    pub path: String,
    pub file_size: i64,
    pub file_mtime: i64,
    pub last_seen_at: i64,
    pub is_missing: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Progress {
    pub book_id: String,
    pub page_index: i64,
    pub offset_in_page: f64,
    pub fraction: f64,
    pub device_id: String,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ViewState {
    pub book_id: String,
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

impl ViewState {
    /// Crop box for a page (spec 3.5: crop_odd applies to even page_index).
    pub fn crop_for(&self, page_index: usize) -> Option<CropBox> {
        if self.crop_mode == CropMode::None {
            return None;
        }
        if page_index.is_multiple_of(2) {
            self.crop_odd
        } else {
            self.crop_even
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Bookmark {
    pub id: String,
    pub book_id: String,
    pub page_index: i64,
    pub title: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

pub type Quad = [f64; 8];

#[derive(Debug, Clone, PartialEq)]
pub struct Highlight {
    pub id: String,
    pub book_id: String,
    pub page_index: i64,
    pub quads: Vec<Quad>,
    pub selected_text: String,
    pub color: HighlightColor,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Note {
    pub id: String,
    pub highlight_id: String,
    pub book_id: String,
    pub body: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

/// Library row: book + progress + primary location, for the library view.
#[derive(Debug, Clone)]
pub struct LibraryEntry {
    pub book: Book,
    pub fraction: Option<f64>,
    pub path: Option<String>,
    pub missing: bool,
}

/// Merge conflict rule (spec 3.1): larger updated_at wins; tie → larger id wins.
/// Returns true if `incoming` should replace `local`.
pub fn incoming_wins(local_updated: i64, local_id: &str, in_updated: i64, in_id: &str) -> bool {
    in_updated > local_updated || (in_updated == local_updated && in_id > local_id)
}
