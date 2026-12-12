//! Book analysis on the render thread: is_scanned, text layer, auto-crop
//! sampling (spec 2.3.3 / 5.6), covers.

use crate::backend::*;
use folio_core::crop;
use folio_core::models::CropBox;

pub const CROP_LONG_SIDE: f64 = 512.0;

fn first_pages(backend: &dyn PdfBackend, doc: DocHandle) -> std::ops::Range<usize> {
    0..backend.page_count(doc).min(5)
}

/// Scanned: every one of the first 5 pages has no text and one image covering ≥ 85% of the page.
pub fn is_scanned(backend: &mut dyn PdfBackend, doc: DocHandle) -> bool {
    let pages = first_pages(backend, doc);
    if pages.is_empty() {
        return false;
    }
    pages.into_iter().all(|i| {
        if backend.char_count(doc, i) > 0 {
            return false;
        }
        let g = backend.page_geometry(doc, i);
        let area = g
            .crop_box
            .map(|c| c.width() * c.height())
            .unwrap_or(g.width * g.height);
        backend.image_rects(doc, i).iter().any(|r| {
            let ix = r.right.min(g.crop_box.map_or(f64::MAX, |c| c.right))
                - r.left.max(g.crop_box.map_or(f64::MIN, |c| c.left));
            let iy = r.top.min(g.crop_box.map_or(f64::MAX, |c| c.top))
                - r.bottom.max(g.crop_box.map_or(f64::MIN, |c| c.bottom));
            ix.max(0.0) * iy.max(0.0) >= 0.85 * area
        })
    })
}

/// Search notice: no text could be extracted from the first 5 pages.
pub fn has_text_layer(backend: &mut dyn PdfBackend, doc: DocHandle) -> bool {
    first_pages(backend, doc).any(|i| backend.char_count(doc, i) > 0)
}

/// Grayscale render at long side 512 px, white background, no theme/crop.
pub fn render_gray(backend: &mut dyn PdfBackend, doc: DocHandle, page: usize) -> Option<Bitmap> {
    let g = backend.page_size(doc, page);
    let s = CROP_LONG_SIDE / g.width.max(g.height);
    let req = RenderRequest {
        page,
        width: (g.width * s).round().max(1.0) as u32,
        height: (g.height * s).round().max(1.0) as u32,
        crop: None,
        theme: crate::theme::PixelTheme::None,
        preserve_images: false,
        grayscale: true,
    };
    backend.render(doc, &req).ok()
}

pub fn page_content_box(
    backend: &mut dyn PdfBackend,
    doc: DocHandle,
    page: usize,
) -> Option<CropBox> {
    let bmp = render_gray(backend, doc, page)?;
    crop::content_box(&bmp.data, bmp.width as usize, bmp.height as usize)
}

/// Incremental auto-crop computation, one page per step (spec 5.4 rule 4).
pub struct AutoCrop {
    pending: Vec<usize>,
    samples: Vec<(usize, CropBox)>,
}

impl AutoCrop {
    pub fn new(page_count: usize) -> Self {
        let mut pending = crop::sample_pages(page_count);
        pending.reverse();
        Self {
            pending,
            samples: Vec::new(),
        }
    }
    /// Process one page. Returns Some(result) when done.
    pub fn step(
        &mut self,
        backend: &mut dyn PdfBackend,
        doc: DocHandle,
    ) -> Option<(Option<CropBox>, Option<CropBox>)> {
        if let Some(p) = self.pending.pop() {
            if let Some(b) = page_content_box(backend, doc, p) {
                self.samples.push((p, b));
            }
        }
        self.pending
            .is_empty()
            .then(|| crop::book_boxes(&self.samples))
    }
}

/// Render the cover: page 1 at 400 px wide (page 2 if page 1 is almost blank). Returns PNG bytes.
pub fn cover_png(backend: &mut dyn PdfBackend, doc: DocHandle) -> Option<Vec<u8>> {
    let n = backend.page_count(doc);
    let mut chosen = None;
    for page in 0..n.min(2) {
        let g = backend.page_size(doc, page);
        let w = 400u32;
        let h = ((g.height / g.width) * w as f64).round().max(1.0) as u32;
        let req = RenderRequest {
            page,
            width: w,
            height: h,
            crop: None,
            theme: crate::theme::PixelTheme::None,
            preserve_images: false,
            grayscale: false,
        };
        let Ok(bmp) = backend.render(doc, &req) else {
            continue;
        };
        let non_white = bmp
            .data
            .as_chunks::<4>()
            .0
            .iter()
            .filter(|p| p[0] < 245 || p[1] < 245 || p[2] < 245)
            .count();
        let blank = (non_white as f64) < 0.005 * (w * h) as f64;
        let is_last_try = page + 1 >= n.min(2);
        if !blank || is_last_try || chosen.is_none() && page == 1 {
            chosen = Some(bmp);
            if !blank {
                break;
            }
        } else if chosen.is_none() {
            chosen = Some(bmp);
        }
    }
    let bmp = chosen?;
    encode_png(&bmp)
}

/// PNG-encode a BGRA bitmap (opaque).
pub fn encode_png(bmp: &Bitmap) -> Option<Vec<u8>> {
    let mut rgba = Vec::with_capacity((bmp.width * bmp.height * 4) as usize);
    for y in 0..bmp.height as usize {
        let row =
            &bmp.data[y * bmp.stride as usize..y * bmp.stride as usize + bmp.width as usize * 4];
        for p in row.as_chunks::<4>().0 {
            rgba.extend_from_slice(&[p[2], p[1], p[0], p[3]]);
        }
    }
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, bmp.width, bmp.height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut w = enc.write_header().ok()?;
        w.write_image_data(&rgba).ok()?;
    }
    Some(out)
}
