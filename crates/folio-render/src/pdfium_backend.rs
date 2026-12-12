//! PDFium implementation of [`PdfBackend`] using the raw FPDF_* bindings.
//! Must only be used from the render thread (spec 5.4 rule 1).

use crate::backend::*;
use crate::theme::{self, PixelTheme, DARK_HI, DARK_LO};
use folio_core::geometry::{PageGeometry, PdfRect};
use folio_core::models::CropBox;
use folio_core::quads::{self, CharBox};
use pdfium_render::prelude::*;
use std::collections::HashMap;
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::OnceLock;

const FPDF_ANNOT_FLAG: i32 = 0x01; // FPDF_ANNOT render flag
const FPDF_ERR_FILE: u64 = 2;
const FPDF_ERR_PASSWORD: u64 = 4;
const FPDFBITMAP_BGRA: i32 = 4;
const FPDF_PAGEOBJ_IMAGE_T: i32 = 3;
const FPDF_ANNOT_TEXT: i32 = 1;
const FPDF_ANNOT_HIGHLIGHT: i32 = 9;
const PDFACTION_GOTO: u64 = 1;
const PDFACTION_URI: u64 = 3;
const FPDF_MATCHCASE: u64 = 1;
const FPDF_MATCHWHOLEWORD: u64 = 2;
const FPDF_NO_INCREMENTAL: u32 = 2;
const ANNOT_FLAG_PRINT: i32 = 4;
const PAGE_CACHE: usize = 8;

static PDFIUM: OnceLock<Result<Pdfium, String>> = OnceLock::new();

/// Library search order (spec 5.2): $FOLIO_PDFIUM_PATH → <exe>/../lib/folio →
/// /app/lib (Flatpak) → system paths. Debug builds also try the workspace vendor dir.
pub fn library_candidates() -> Vec<PathBuf> {
    let mut v = Vec::new();
    if let Ok(p) = std::env::var("FOLIO_PDFIUM_PATH") {
        v.push(PathBuf::from(p));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            v.push(dir.join("../lib/folio/libpdfium.so"));
        }
    }
    v.push(PathBuf::from("/usr/lib/folio/libpdfium.so"));
    v.push(PathBuf::from("/app/lib/libpdfium.so"));
    if cfg!(debug_assertions) {
        v.push(PathBuf::from(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../vendor/pdfium/lib/libpdfium.so"
        )));
    }
    v
}

/// Initialize (once per process) and return the PDFium instance.
pub fn pdfium() -> Result<&'static Pdfium, String> {
    PDFIUM
        .get_or_init(|| {
            for c in library_candidates() {
                if c.exists() {
                    match Pdfium::bind_to_library(&c) {
                        Ok(b) => {
                            tracing::info!("loaded PDFium from {}", c.display());
                            return Ok(Pdfium::new(b));
                        }
                        Err(e) => tracing::warn!("failed to load {}: {e}", c.display()),
                    }
                }
            }
            Pdfium::bind_to_system_library()
                .map(Pdfium::new)
                .map_err(|e| format!("PDFium library (libpdfium.so) not found: {e}"))
        })
        .as_ref()
        .map_err(|e| e.clone())
}

struct LoadedPage {
    index: usize,
    page: FPDF_PAGE,
    text: FPDF_TEXTPAGE,
}

struct Doc {
    raw: FPDF_DOCUMENT,
    page_count: usize,
    pages: Vec<LoadedPage>, // MRU at end
}

pub struct PdfiumBackend {
    lib: &'static Pdfium,
    docs: HashMap<u32, Doc>,
    next: u32,
}

fn utf16_to_string(buf: &[u8]) -> String {
    let u: Vec<u16> = buf
        .as_chunks::<2>()
        .0
        .iter()
        .map(|c| u16::from_le_bytes([c[0], c[1]]))
        .take_while(|&c| c != 0)
        .collect();
    String::from_utf16_lossy(&u)
}

fn to_widestring(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

/// Read a UTF-16LE string from a PDFium "(buffer, buflen) -> needed bytes" API.
fn read_utf16(mut f: impl FnMut(*mut c_void, u64) -> u64) -> Option<String> {
    let n = f(ptr::null_mut(), 0);
    if n <= 2 {
        return None;
    }
    let mut buf = vec![0u8; n as usize];
    f(buf.as_mut_ptr() as *mut c_void, n);
    let s = utf16_to_string(&buf);
    (!s.is_empty()).then_some(s)
}

impl PdfiumBackend {
    pub fn new() -> Result<Self, String> {
        Ok(Self {
            lib: pdfium()?,
            docs: HashMap::new(),
            next: 1,
        })
    }

    fn b(&self) -> &'static dyn PdfiumLibraryBindings {
        self.lib.bindings()
    }

    /// Get (loading and caching) a page + its text page.
    fn page(&mut self, doc: DocHandle, index: usize) -> Option<(FPDF_PAGE, FPDF_TEXTPAGE)> {
        let b = self.b();
        let d = self.docs.get_mut(&doc.0)?;
        if index >= d.page_count {
            return None;
        }
        if let Some(pos) = d.pages.iter().position(|p| p.index == index) {
            let p = d.pages.remove(pos);
            let r = (p.page, p.text);
            d.pages.push(p);
            return Some(r);
        }
        let page = unsafe { b.FPDF_LoadPage(d.raw, index as i32) };
        if page.is_null() {
            return None;
        }
        let text = unsafe { b.FPDFText_LoadPage(page) };
        if d.pages.len() >= PAGE_CACHE {
            let old = d.pages.remove(0);
            unsafe {
                if !old.text.is_null() {
                    b.FPDFText_ClosePage(old.text);
                }
                b.FPDF_ClosePage(old.page);
            }
        }
        d.pages.push(LoadedPage { index, page, text });
        Some((page, text))
    }

    fn raw(&self, doc: DocHandle) -> Option<FPDF_DOCUMENT> {
        self.docs.get(&doc.0).map(|d| d.raw)
    }

    fn geometry_of(&self, page: FPDF_PAGE) -> PageGeometry {
        let b = self.b();
        unsafe {
            let rot = b.FPDFPage_GetRotation(page).clamp(0, 3) as u8;
            let mut r = FS_RECTF {
                left: 0.0,
                top: 0.0,
                right: 0.0,
                bottom: 0.0,
            };
            b.FPDF_GetPageBoundingBox(page, &mut r);
            let crop = PdfRect {
                left: r.left as f64,
                bottom: r.bottom as f64,
                right: r.right as f64,
                top: r.top as f64,
            };
            let (w, h) = (
                b.FPDF_GetPageWidthF(page) as f64,
                b.FPDF_GetPageHeightF(page) as f64,
            );
            PageGeometry {
                width: w,
                height: h,
                rotation: rot,
                crop_box: Some(crop),
            }
        }
    }

    fn dest_target(&self, raw: FPDF_DOCUMENT, dest: FPDF_DEST) -> Option<(usize, Option<f64>)> {
        if dest.is_null() {
            return None;
        }
        let b = self.b();
        unsafe {
            let idx = b.FPDFDest_GetDestPageIndex(raw, dest);
            if idx < 0 {
                return None;
            }
            let (mut hx, mut hy, mut hz) = (0, 0, 0);
            let (mut x, mut y, mut z) = (0f32, 0f32, 0f32);
            let ok = b.FPDFDest_GetLocationInPage(
                dest, &mut hx, &mut hy, &mut hz, &mut x, &mut y, &mut z,
            );
            let y = (ok != 0 && hy != 0).then_some(y as f64);
            Some((idx as usize, y))
        }
    }

    fn outline_level(
        &self,
        raw: FPDF_DOCUMENT,
        parent: FPDF_BOOKMARK,
        depth: usize,
        budget: &mut usize,
    ) -> Vec<OutlineItem> {
        let b = self.b();
        let mut out = Vec::new();
        if depth > 32 {
            return out;
        }
        let mut cur = unsafe { b.FPDFBookmark_GetFirstChild(raw, parent) };
        while !cur.is_null() && *budget > 0 {
            *budget -= 1;
            let title =
                read_utf16(|buf, len| unsafe { b.FPDFBookmark_GetTitle(cur, buf, len as _) })
                    .unwrap_or_default();
            let mut dest = unsafe { b.FPDFBookmark_GetDest(raw, cur) };
            if dest.is_null() {
                let action = unsafe { b.FPDFBookmark_GetAction(cur) };
                if !action.is_null() && unsafe { b.FPDFAction_GetType(action) } == PDFACTION_GOTO {
                    dest = unsafe { b.FPDFAction_GetDest(raw, action) };
                }
            }
            let target = self.dest_target(raw, dest);
            out.push(OutlineItem {
                title: title.trim().to_string(),
                page: target.map(|t| t.0),
                y: target.and_then(|t| t.1),
                children: self.outline_level(raw, cur, depth + 1, budget),
            });
            cur = unsafe { b.FPDFBookmark_GetNextSibling(raw, cur) };
        }
        out
    }

    fn render_into(&mut self, doc: DocHandle, req: &RenderRequest) -> Result<Bitmap, RenderError> {
        let b = self.b();
        let (page, _) = self
            .page(doc, req.page)
            .ok_or(RenderError::Failed("cannot load page".into()))?;
        let (w, h) = (req.width.max(1), req.height.max(1));
        let stride = w * 4;
        let mut data = vec![0u8; (stride * h) as usize];
        let c = req.crop.unwrap_or(CropBox::FULL);
        let full_w = (w as f64 / c.w).round() as i32;
        let full_h = (h as f64 / c.h).round() as i32;
        let sx = -(c.x * full_w as f64).round() as i32;
        let sy = -(c.y * full_h as f64).round() as i32;
        let preserve = req.preserve_images && req.theme == PixelTheme::Invert && !req.grayscale;
        unsafe {
            let bmp = b.FPDFBitmap_CreateEx(
                w as i32,
                h as i32,
                FPDFBITMAP_BGRA,
                data.as_mut_ptr() as *mut c_void,
                stride as i32,
            );
            if bmp.is_null() {
                return Err(RenderError::Failed("cannot allocate bitmap".into()));
            }
            if preserve {
                let lo = 0xFF00_0000u32
                    | (DARK_LO as u32) << 16
                    | (DARK_LO as u32) << 8
                    | DARK_LO as u32;
                let hi = 0xFF00_0000u32
                    | (DARK_HI as u32) << 16
                    | (DARK_HI as u32) << 8
                    | DARK_HI as u32;
                b.FPDFBitmap_FillRect(bmp, 0, 0, w as i32, h as i32, lo as _);
                let scheme = FPDF_COLORSCHEME {
                    path_fill_color: hi as _,
                    path_stroke_color: hi as _,
                    text_fill_color: hi as _,
                    text_stroke_color: hi as _,
                };
                let mut pause = IFSDK_PAUSE {
                    version: 1,
                    NeedToPauseNow: Some(never_pause),
                    user: ptr::null_mut(),
                };
                let mut status = b.FPDF_RenderPageBitmapWithColorScheme_Start(
                    bmp,
                    page,
                    sx,
                    sy,
                    full_w,
                    full_h,
                    0,
                    FPDF_ANNOT_FLAG,
                    &scheme,
                    &mut pause,
                );
                while status == 1 {
                    status = b.FPDF_RenderPage_Continue(page, &mut pause);
                }
                b.FPDF_RenderPage_Close(page);
                if status != 2 {
                    tracing::warn!("color-scheme render status {status}");
                }
            } else {
                b.FPDFBitmap_FillRect(bmp, 0, 0, w as i32, h as i32, 0xFFFF_FFFFu32 as _);
                b.FPDF_RenderPageBitmap(bmp, page, sx, sy, full_w, full_h, 0, FPDF_ANNOT_FLAG);
            }
            b.FPDFBitmap_Destroy(bmp);
        }
        if req.grayscale {
            let gray: Vec<u8> = data
                .as_chunks::<4>()
                .0
                .iter()
                .map(|p| ((299 * p[2] as u32 + 587 * p[1] as u32 + 114 * p[0] as u32) / 1000) as u8)
                .collect();
            return Ok(Bitmap {
                width: w,
                height: h,
                stride: w,
                data: gray,
            });
        }
        if preserve {
            // Fallback (spec 5.7): large white vector backgrounds → full invert.
            let bright = data
                .as_chunks::<4>()
                .0
                .iter()
                .filter(|p| {
                    (299 * p[2] as u32 + 587 * p[1] as u32 + 114 * p[0] as u32) / 1000 > 200
                })
                .count();
            if bright as f64 > 0.40 * (w * h) as f64 {
                let mut r = req.clone();
                r.preserve_images = false;
                return self.render_into(doc, &r);
            }
            // Dim image regions.
            let geo = self.geometry_of(page);
            let (kx, ky) = (full_w as f64 / geo.width, full_h as f64 / geo.height);
            for ir in self.image_rects(doc, req.page) {
                let (dx, dy, dw, dh) = geo.pdf_rect_to_display(&ir);
                let x0 = (dx * kx + sx as f64).round().clamp(0.0, w as f64) as usize;
                let x1 = ((dx + dw) * kx + sx as f64).round().clamp(0.0, w as f64) as usize;
                let y0 = (dy * ky + sy as f64).round().clamp(0.0, h as f64) as usize;
                let y1 = ((dy + dh) * ky + sy as f64).round().clamp(0.0, h as f64) as usize;
                theme::apply_rect(PixelTheme::Dim, &mut data, stride as usize, x0, y0, x1, y1);
            }
        } else {
            theme::apply(req.theme, &mut data);
        }
        Ok(Bitmap {
            width: w,
            height: h,
            stride,
            data,
        })
    }
}

impl Drop for PdfiumBackend {
    fn drop(&mut self) {
        let ids: Vec<u32> = self.docs.keys().copied().collect();
        for id in ids {
            self.close(DocHandle(id));
        }
    }
}

unsafe extern "C" fn never_pause(_: *mut IFSDK_PAUSE) -> FPDF_BOOL {
    0
}

#[repr(C)]
struct VecWriter {
    base: FPDF_FILEWRITE,
    out: *mut Vec<u8>,
}

unsafe extern "C" fn write_block(
    this: *mut FPDF_FILEWRITE,
    data: *const c_void,
    size: std::os::raw::c_ulong,
) -> std::os::raw::c_int {
    let w = this as *mut VecWriter;
    let out = &mut *(*w).out;
    out.extend_from_slice(std::slice::from_raw_parts(data as *const u8, size as usize));
    1
}

impl PdfBackend for PdfiumBackend {
    fn open(&mut self, path: &Path, password: Option<&str>) -> Result<DocHandle, OpenError> {
        if !path.exists() {
            return Err(OpenError::NotFound);
        }
        let b = self.b();
        let p = path
            .to_str()
            .ok_or_else(|| OpenError::Corrupt("path is not valid UTF-8".into()))?;
        let raw = unsafe { b.FPDF_LoadDocument(p, password) };
        if raw.is_null() {
            let err = unsafe { b.FPDF_GetLastError() };
            return Err(match err {
                FPDF_ERR_PASSWORD if password.is_some() => OpenError::WrongPassword,
                FPDF_ERR_PASSWORD => OpenError::PasswordRequired,
                FPDF_ERR_FILE => OpenError::NotFound,
                3 => OpenError::Corrupt(
                    "file is not a valid PDF or is damaged (format error)".into(),
                ),
                5 => OpenError::Corrupt("unsupported security scheme".into()),
                e => OpenError::Corrupt(format!("PDFium error {e}")),
            });
        }
        let n = unsafe { b.FPDF_GetPageCount(raw) };
        if n <= 0 {
            unsafe { b.FPDF_CloseDocument(raw) };
            return Err(OpenError::Corrupt("document has no pages".into()));
        }
        let id = self.next;
        self.next += 1;
        self.docs.insert(
            id,
            Doc {
                raw,
                page_count: n as usize,
                pages: Vec::new(),
            },
        );
        Ok(DocHandle(id))
    }

    fn page_count(&self, doc: DocHandle) -> usize {
        self.docs.get(&doc.0).map(|d| d.page_count).unwrap_or(0)
    }

    fn page_size(&self, doc: DocHandle, index: usize) -> PageGeometry {
        let Some(raw) = self.raw(doc) else {
            return PageGeometry::default();
        };
        let mut s = FS_SIZEF {
            width: 0.0,
            height: 0.0,
        };
        unsafe { self.b().FPDF_GetPageSizeByIndexF(raw, index as i32, &mut s) };
        let (w, h) = if s.width > 0.0 && s.height > 0.0 {
            (s.width as f64, s.height as f64)
        } else {
            (612.0, 792.0)
        };
        PageGeometry {
            width: w,
            height: h,
            rotation: 0,
            crop_box: None,
        }
    }

    fn page_geometry(&mut self, doc: DocHandle, index: usize) -> PageGeometry {
        match self.page(doc, index) {
            Some((p, _)) => self.geometry_of(p),
            None => self.page_size(doc, index),
        }
    }

    fn render(&mut self, doc: DocHandle, req: &RenderRequest) -> Result<Bitmap, RenderError> {
        if !self.docs.contains_key(&doc.0) {
            return Err(RenderError::BadHandle);
        }
        self.render_into(doc, req)
    }

    fn outline(&self, doc: DocHandle) -> Vec<OutlineItem> {
        let Some(raw) = self.raw(doc) else {
            return vec![];
        };
        let mut budget = 20_000;
        self.outline_level(raw, ptr::null_mut(), 0, &mut budget)
    }

    fn page_labels(&self, doc: DocHandle) -> Vec<Option<String>> {
        let Some(raw) = self.raw(doc) else {
            return vec![];
        };
        let b = self.b();
        (0..self.page_count(doc))
            .map(|i| {
                read_utf16(|buf, len| unsafe { b.FPDF_GetPageLabel(raw, i as i32, buf, len as _) })
            })
            .collect()
    }

    fn metadata(&self, doc: DocHandle) -> Metadata {
        let Some(raw) = self.raw(doc) else {
            return Metadata::default();
        };
        let b = self.b();
        let get = |tag: &str| {
            read_utf16(|buf, len| unsafe { b.FPDF_GetMetaText(raw, tag, buf, len as _) })
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
        };
        Metadata {
            title: get("Title"),
            author: get("Author"),
        }
    }

    fn page_text(&mut self, doc: DocHandle, index: usize) -> PageText {
        let b = self.b();
        let Some((page, text)) = self.page(doc, index) else {
            return PageText::default();
        };
        let geometry = self.geometry_of(page);
        if text.is_null() {
            return PageText {
                geometry,
                chars: vec![],
            };
        }
        let n = unsafe { b.FPDFText_CountChars(text) }.max(0);
        let mut chars = Vec::with_capacity(n as usize);
        for i in 0..n {
            let u = unsafe { b.FPDFText_GetUnicode(text, i) };
            let ch = char::from_u32(u).unwrap_or('\u{FFFD}');
            let mut r = FS_RECTF {
                left: 0.0,
                top: 0.0,
                right: 0.0,
                bottom: 0.0,
            };
            let ok = unsafe { b.FPDFText_GetLooseCharBox(text, i, &mut r) } != 0;
            let cb = if ok && ch != '\r' && ch != '\n' {
                CharBox {
                    ch,
                    left: r.left as f64,
                    bottom: r.bottom as f64,
                    right: r.right as f64,
                    top: r.top as f64,
                }
            } else {
                CharBox {
                    ch,
                    left: 0.0,
                    bottom: 0.0,
                    right: 0.0,
                    top: 0.0,
                }
            };
            chars.push(cb);
        }
        PageText { geometry, chars }
    }

    fn char_count(&mut self, doc: DocHandle, index: usize) -> usize {
        let b = self.b();
        match self.page(doc, index) {
            Some((_, t)) if !t.is_null() => unsafe { b.FPDFText_CountChars(t) }.max(0) as usize,
            _ => 0,
        }
    }

    fn search_page(&mut self, doc: DocHandle, index: usize, q: &SearchQuery) -> Vec<Match> {
        if q.text.trim().is_empty() {
            return vec![];
        }
        let b = self.b();
        let Some((_, text)) = self.page(doc, index) else {
            return vec![];
        };
        if text.is_null() {
            return vec![];
        }
        let pt = self.page_text(doc, index);
        let needle = to_widestring(&folio_core::text::nfc(&q.text));
        let mut flags = 0u64;
        if q.match_case {
            flags |= FPDF_MATCHCASE;
        }
        if q.whole_word {
            flags |= FPDF_MATCHWHOLEWORD;
        }
        let mut out = Vec::new();
        unsafe {
            let h = b.FPDFText_FindStart(text, needle.as_ptr(), flags as _, 0);
            if h.is_null() {
                return out;
            }
            while b.FPDFText_FindNext(h) != 0 && out.len() < 10_000 {
                let start = b.FPDFText_GetSchResultIndex(h).max(0) as usize;
                let count = b.FPDFText_GetSchCount(h).max(0) as usize;
                let end = (start + count).min(pt.chars.len());
                let lines = quads::group_lines(&pt.chars[start.min(end)..end]);
                let rects = lines
                    .iter()
                    .map(|l| PdfRect {
                        left: l.left,
                        bottom: l.bottom,
                        right: l.right,
                        top: l.top,
                    })
                    .collect();
                let s = |a: usize, z: usize| -> String {
                    pt.chars[a..z]
                        .iter()
                        .map(|c| {
                            if c.ch == '\r' || c.ch == '\n' {
                                ' '
                            } else {
                                c.ch
                            }
                        })
                        .collect()
                };
                let before = s(start.saturating_sub(30), start.min(end));
                let after = s(end, (end + 30).min(pt.chars.len()));
                out.push(Match {
                    page: index,
                    char_index: start,
                    char_count: count,
                    rects,
                    snippet: (before, s(start.min(end), end), after),
                });
            }
            b.FPDFText_FindClose(h);
        }
        out
    }

    fn links(&mut self, doc: DocHandle, index: usize) -> Vec<Link> {
        let b = self.b();
        let Some(raw) = self.raw(doc) else {
            return vec![];
        };
        let Some((page, _)) = self.page(doc, index) else {
            return vec![];
        };
        let mut out = Vec::new();
        let mut pos = 0;
        let mut link: FPDF_LINK = ptr::null_mut();
        unsafe {
            while b.FPDFLink_Enumerate(page, &mut pos, &mut link) != 0 && out.len() < 5000 {
                let mut r = FS_RECTF {
                    left: 0.0,
                    top: 0.0,
                    right: 0.0,
                    bottom: 0.0,
                };
                b.FPDFLink_GetAnnotRect(link, &mut r);
                let rect = PdfRect {
                    left: r.left.min(r.right) as f64,
                    bottom: r.bottom.min(r.top) as f64,
                    right: r.left.max(r.right) as f64,
                    top: r.top.max(r.bottom) as f64,
                };
                let mut target = self
                    .dest_target(raw, b.FPDFLink_GetDest(raw, link))
                    .map(|(page, y)| LinkTarget::Page { page, y });
                if target.is_none() {
                    let action = b.FPDFLink_GetAction(link);
                    if !action.is_null() {
                        match b.FPDFAction_GetType(action) as u64 {
                            PDFACTION_GOTO => {
                                target = self
                                    .dest_target(raw, b.FPDFAction_GetDest(raw, action))
                                    .map(|(page, y)| LinkTarget::Page { page, y })
                            }
                            PDFACTION_URI => {
                                let n = b.FPDFAction_GetURIPath(raw, action, ptr::null_mut(), 0);
                                if n > 1 {
                                    let mut buf = vec![0u8; n as usize];
                                    b.FPDFAction_GetURIPath(
                                        raw,
                                        action,
                                        buf.as_mut_ptr() as *mut c_void,
                                        n,
                                    );
                                    buf.pop();
                                    target = Some(LinkTarget::Uri(
                                        String::from_utf8_lossy(&buf).into_owned(),
                                    ));
                                }
                            }
                            _ => {}
                        }
                    }
                }
                if let Some(target) = target {
                    out.push(Link { rect, target });
                }
            }
        }
        out
    }

    fn image_rects(&mut self, doc: DocHandle, index: usize) -> Vec<PdfRect> {
        let b = self.b();
        let Some((page, _)) = self.page(doc, index) else {
            return vec![];
        };
        let mut out = Vec::new();
        unsafe {
            let n = b.FPDFPage_CountObjects(page);
            for i in 0..n.min(100_000) {
                let o = b.FPDFPage_GetObject(page, i);
                if o.is_null() || b.FPDFPageObj_GetType(o) != FPDF_PAGEOBJ_IMAGE_T {
                    continue;
                }
                let (mut l, mut bt, mut r, mut t) = (0f32, 0f32, 0f32, 0f32);
                if b.FPDFPageObj_GetBounds(o, &mut l, &mut bt, &mut r, &mut t) != 0 {
                    out.push(PdfRect {
                        left: l as f64,
                        bottom: bt as f64,
                        right: r as f64,
                        top: t as f64,
                    });
                }
            }
        }
        out
    }

    fn export_annotated(
        &mut self,
        src: &Path,
        password: Option<&str>,
        annots: &[ExportAnnot],
        dest: &Path,
    ) -> anyhow::Result<usize> {
        let doc = self
            .open(src, password)
            .map_err(|e| anyhow::anyhow!("{e}"))?;
        let b = self.b();
        let raw = self.raw(doc).unwrap();
        let mut written = 0usize;
        let result = (|| -> anyhow::Result<()> {
            for a in annots {
                let page_index = match a {
                    ExportAnnot::Highlight { page, .. } | ExportAnnot::Bookmark { page, .. } => {
                        *page
                    }
                };
                let Some((page, _)) = self.page(doc, page_index) else {
                    continue;
                };
                let geo = self.geometry_of(page);
                unsafe {
                    match a {
                        ExportAnnot::Highlight {
                            quads,
                            rgb,
                            contents,
                            uuid,
                            ..
                        } => {
                            let an = b.FPDFPage_CreateAnnot(page, FPDF_ANNOT_HIGHLIGHT as _);
                            anyhow::ensure!(!an.is_null(), "cannot create highlight annotation");
                            for q in quads {
                                let qp = FS_QUADPOINTSF {
                                    x1: q[0] as f32,
                                    y1: q[1] as f32,
                                    x2: q[2] as f32,
                                    y2: q[3] as f32,
                                    x3: q[4] as f32,
                                    y3: q[5] as f32,
                                    x4: q[6] as f32,
                                    y4: q[7] as f32,
                                };
                                b.FPDFAnnot_AppendAttachmentPoints(an, &qp);
                            }
                            b.FPDFAnnot_SetColor(an, 0, rgb.0 as _, rgb.1 as _, rgb.2 as _, 102);
                            if let Some((l, bt, r, t)) = quads::quads_bounds(quads) {
                                let rect = FS_RECTF {
                                    left: l as f32,
                                    top: t as f32,
                                    right: r as f32,
                                    bottom: bt as f32,
                                };
                                b.FPDFAnnot_SetRect(an, &rect);
                            }
                            if let Some(c) = contents {
                                let w = to_widestring(c);
                                b.FPDFAnnot_SetStringValue(an, "Contents", w.as_ptr());
                            }
                            let t = to_widestring("Folio");
                            b.FPDFAnnot_SetStringValue(an, "T", t.as_ptr());
                            let nm = to_widestring(uuid);
                            b.FPDFAnnot_SetStringValue(an, "NM", nm.as_ptr());
                            b.FPDFAnnot_SetFlags(an, ANNOT_FLAG_PRINT);
                            b.FPDFPage_CloseAnnot(an);
                        }
                        ExportAnnot::Bookmark { title, .. } => {
                            let an = b.FPDFPage_CreateAnnot(page, FPDF_ANNOT_TEXT as _);
                            anyhow::ensure!(!an.is_null(), "cannot create text annotation");
                            // Top-right corner of the displayed page, 24 pt icon, 8 pt inset.
                            let (x0, y0) = geo.display_to_pdf(geo.width - 32.0, 8.0);
                            let (x1, y1) = geo.display_to_pdf(geo.width - 8.0, 32.0);
                            let rect = FS_RECTF {
                                left: x0.min(x1) as f32,
                                top: y0.max(y1) as f32,
                                right: x0.max(x1) as f32,
                                bottom: y0.min(y1) as f32,
                            };
                            b.FPDFAnnot_SetRect(an, &rect);
                            let w = to_widestring(title);
                            b.FPDFAnnot_SetStringValue(an, "Contents", w.as_ptr());
                            let t = to_widestring("Folio");
                            b.FPDFAnnot_SetStringValue(an, "T", t.as_ptr());
                            b.FPDFAnnot_SetFlags(an, ANNOT_FLAG_PRINT);
                            b.FPDFPage_CloseAnnot(an);
                        }
                    }
                }
                written += 1;
            }
            let mut out: Vec<u8> = Vec::new();
            let mut w = VecWriter {
                base: FPDF_FILEWRITE {
                    version: 1,
                    WriteBlock: Some(write_block),
                },
                out: &mut out,
            };
            let ok = unsafe {
                b.FPDF_SaveAsCopy(
                    raw,
                    &mut w as *mut VecWriter as *mut FPDF_FILEWRITE,
                    FPDF_NO_INCREMENTAL as _,
                )
            };
            anyhow::ensure!(ok != 0, "PDFium failed to save the copy");
            let tmp = dest.with_extension("pdf.part");
            std::fs::write(&tmp, &out)?;
            std::fs::rename(&tmp, dest)?;
            Ok(())
        })();
        self.close(doc);
        result.map(|_| written)
    }

    fn count_annotations(&mut self, doc: DocHandle) -> usize {
        let b = self.b();
        let n = self.page_count(doc);
        let mut total = 0;
        for i in 0..n {
            if let Some((p, _)) = self.page(doc, i) {
                total += unsafe { b.FPDFPage_GetAnnotCount(p) }.max(0) as usize;
            }
        }
        total
    }

    fn close(&mut self, doc: DocHandle) {
        let b = self.b();
        if let Some(d) = self.docs.remove(&doc.0) {
            unsafe {
                for p in d.pages {
                    if !p.text.is_null() {
                        b.FPDFText_ClosePage(p.text);
                    }
                    b.FPDF_ClosePage(p.page);
                }
                b.FPDF_CloseDocument(d.raw);
            }
        }
    }
}
