//! Mock backend for tests of the worker / analysis logic.

use crate::backend::*;
use folio_core::geometry::{PageGeometry, PdfRect};
use std::path::Path;

#[derive(Default)]
pub struct MockBackend {
    pub pages: usize,
}

impl PdfBackend for MockBackend {
    fn open(&mut self, _: &Path, _: Option<&str>) -> Result<DocHandle, OpenError> {
        Ok(DocHandle(1))
    }
    fn page_count(&self, _: DocHandle) -> usize {
        self.pages.max(1)
    }
    fn page_size(&self, _: DocHandle, _: usize) -> PageGeometry {
        PageGeometry {
            width: 612.0,
            height: 792.0,
            rotation: 0,
            crop_box: None,
        }
    }
    fn page_geometry(&mut self, d: DocHandle, i: usize) -> PageGeometry {
        self.page_size(d, i)
    }
    fn render(&mut self, _: DocHandle, r: &RenderRequest) -> Result<Bitmap, RenderError> {
        let bpp = if r.grayscale { 1 } else { 4 };
        Ok(Bitmap {
            width: r.width,
            height: r.height,
            stride: r.width * bpp,
            data: vec![255; (r.width * r.height * bpp) as usize],
        })
    }
    fn outline(&self, _: DocHandle) -> Vec<OutlineItem> {
        vec![]
    }
    fn page_labels(&self, d: DocHandle) -> Vec<Option<String>> {
        vec![None; self.page_count(d)]
    }
    fn metadata(&self, _: DocHandle) -> Metadata {
        Metadata::default()
    }
    fn page_text(&mut self, _: DocHandle, _: usize) -> PageText {
        PageText::default()
    }
    fn char_count(&mut self, _: DocHandle, _: usize) -> usize {
        0
    }
    fn search_page(&mut self, _: DocHandle, _: usize, _: &SearchQuery) -> Vec<Match> {
        vec![]
    }
    fn links(&mut self, _: DocHandle, _: usize) -> Vec<Link> {
        vec![]
    }
    fn image_rects(&mut self, _: DocHandle, _: usize) -> Vec<PdfRect> {
        vec![]
    }
    fn export_annotated(
        &mut self,
        _: &Path,
        _: Option<&str>,
        _: &[ExportAnnot],
        _: &Path,
    ) -> anyhow::Result<usize> {
        Ok(0)
    }
    fn count_annotations(&mut self, _: DocHandle) -> usize {
        0
    }
    fn close(&mut self, _: DocHandle) {}
}
