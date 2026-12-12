//! Rendering backend abstraction (spec 5.3). Used only on the render thread.

use crate::theme::PixelTheme;
use folio_core::geometry::{PageGeometry, PdfRect};
use folio_core::models::CropBox;
use folio_core::quads::CharBox;
use std::path::Path;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct DocHandle(pub u32);

#[derive(Debug, thiserror::Error, Clone)]
pub enum OpenError {
    #[error("a password is required")]
    PasswordRequired,
    #[error("incorrect password")]
    WrongPassword,
    #[error("file not found")]
    NotFound,
    #[error("unable to open this PDF: {0}")]
    Corrupt(String),
}

#[derive(Debug, thiserror::Error, Clone)]
pub enum RenderError {
    #[error("this page failed to render: {0}")]
    Failed(String),
    #[error("bad document handle")]
    BadHandle,
}

/// What to render.
#[derive(Debug, Clone, PartialEq)]
pub struct RenderRequest {
    pub page: usize,
    /// Output bitmap pixel size (of the cropped region).
    pub width: u32,
    pub height: u32,
    /// Normalized display-space crop region to render (None = whole page).
    pub crop: Option<CropBox>,
    pub theme: PixelTheme,
    /// Dark mode "keep images in original colors" (text PDFs only).
    pub preserve_images: bool,
    /// Render to 8-bit grayscale instead (analysis); theme is ignored.
    pub grayscale: bool,
}

/// Premultiplied BGRA8 bitmap (or 1 byte/px gray if requested as grayscale).
#[derive(Debug, Clone)]
pub struct Bitmap {
    pub width: u32,
    pub height: u32,
    pub stride: u32,
    pub data: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct OutlineItem {
    pub title: String,
    pub page: Option<usize>,
    /// Target y in PDF user space if the destination has coordinates.
    pub y: Option<f64>,
    pub children: Vec<OutlineItem>,
}

#[derive(Debug, Clone, Default)]
pub struct PageText {
    pub geometry: PageGeometry,
    pub chars: Vec<CharBox>,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct SearchQuery {
    pub text: String,
    pub match_case: bool,
    pub whole_word: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Match {
    pub page: usize,
    pub char_index: usize,
    pub char_count: usize,
    /// Per-line rectangles in PDF user space.
    pub rects: Vec<PdfRect>,
    /// Context: (before, match, after).
    pub snippet: (String, String, String),
}

#[derive(Debug, Clone, PartialEq)]
pub enum LinkTarget {
    Page { page: usize, y: Option<f64> },
    Uri(String),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Link {
    pub rect: PdfRect,
    pub target: LinkTarget,
}

#[derive(Debug, Clone, Default)]
pub struct Metadata {
    pub title: Option<String>,
    pub author: Option<String>,
}

/// Annotation to write into an exported copy.
#[derive(Debug, Clone)]
pub enum ExportAnnot {
    Highlight {
        page: usize,
        quads: Vec<[f64; 8]>,
        rgb: (u8, u8, u8),
        contents: Option<String>,
        uuid: String,
    },
    Bookmark {
        page: usize,
        title: String,
    },
}

pub trait PdfBackend {
    fn open(&mut self, path: &Path, password: Option<&str>) -> Result<DocHandle, OpenError>;
    fn page_count(&self, doc: DocHandle) -> usize;
    /// Cheap size (no content parsing). `crop_box` is None.
    fn page_size(&self, doc: DocHandle, index: usize) -> PageGeometry;
    /// Full geometry: loads the page.
    fn page_geometry(&mut self, doc: DocHandle, index: usize) -> PageGeometry;
    fn render(&mut self, doc: DocHandle, req: &RenderRequest) -> Result<Bitmap, RenderError>;
    fn outline(&self, doc: DocHandle) -> Vec<OutlineItem>;
    fn page_labels(&self, doc: DocHandle) -> Vec<Option<String>>;
    fn metadata(&self, doc: DocHandle) -> Metadata;
    fn page_text(&mut self, doc: DocHandle, index: usize) -> PageText;
    fn char_count(&mut self, doc: DocHandle, index: usize) -> usize;
    fn search_page(&mut self, doc: DocHandle, index: usize, q: &SearchQuery) -> Vec<Match>;
    fn links(&mut self, doc: DocHandle, index: usize) -> Vec<Link>;
    fn image_rects(&mut self, doc: DocHandle, index: usize) -> Vec<PdfRect>;
    /// Write a copy of the document with annotations added. Returns annotations written.
    fn export_annotated(
        &mut self,
        src: &Path,
        password: Option<&str>,
        annots: &[ExportAnnot],
        dest: &Path,
    ) -> anyhow::Result<usize>;
    /// Count annotations of a subtype on every page (verification after export).
    fn count_annotations(&mut self, doc: DocHandle) -> usize;
    fn close(&mut self, doc: DocHandle);
}
