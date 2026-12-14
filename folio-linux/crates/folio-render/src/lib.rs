//! Folio rendering: PDF backend abstraction, PDFium implementation, the single
//! render thread, bitmap cache, theme pixel processing and analysis.

pub mod analysis;
pub mod backend;
pub mod cache;
pub mod mock;
pub mod pdfium_backend;
pub mod theme;
pub mod worker;

pub use backend::*;
pub use worker::{Job, Priority, RenderHandle, RenderThread};
