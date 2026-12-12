//! Snapshot drawing: background, page textures (or placeholders), overlays.

use super::layout::Rect;
use super::{Reader, State};
use folio_core::geometry::PdfRect;
use folio_core::models::CropBox;
use folio_render::theme::{placeholder_rgb, PixelTheme};
use gtk::graphene;
use gtk::prelude::*;

fn rgba(r: u8, g: u8, b: u8, a: f32) -> gtk::gdk::RGBA {
    gtk::gdk::RGBA::new(r as f32 / 255.0, g as f32 / 255.0, b as f32 / 255.0, a)
}

fn grect(r: &Rect) -> graphene::Rect {
    graphene::Rect::new(r.x as f32, r.y as f32, r.w as f32, r.h as f32)
}

impl Reader {
    /// Background color outside the page (spec 2.4).
    fn bg(&self) -> gtk::gdk::RGBA {
        match self.ctx().effective_theme() {
            "sepia" => rgba(0xE6, 0xDC, 0xC6, 1.0),
            "dark" => rgba(0x1C, 0x1C, 0x1E, 1.0),
            _ => rgba(0xE9, 0xE9, 0xEB, 1.0),
        }
    }

    pub fn draw(&self, s: &gtk::Snapshot) {
        let view = self.view_rect();
        s.append_color(&self.bg(), &grect(&view));
        let st = self.state.borrow();
        if st.doc.is_none() {
            return;
        }
        let dark = self.ctx().effective_theme() == "dark";
        let fade = self.turn_fade_alpha();
        if let Some(a) = fade {
            s.push_opacity(a as f64);
        }
        for p in st.layout.visible_pages(&view) {
            let r = st.layout.rects[p].unwrap();
            if self.page_has_light_highlights(&st, p, dark) {
                // Multiply blend: bottom = page, top = highlight fills (spec 2.7).
                s.push_blend(gtk::gsk::BlendMode::Multiply);
                self.draw_page(s, &st, p, &r, &view);
                s.pop();
                self.draw_highlight_fills(s, &st, p, &r, dark);
                s.pop();
            } else {
                self.draw_page(s, &st, p, &r, &view);
                if dark {
                    self.draw_highlight_fills(s, &st, p, &r, dark);
                }
            }
            self.draw_overlays(s, &st, p, &r, dark);
            self.draw_highlight_marks(s, &st, p, &r);
        }
        if fade.is_some() {
            s.pop();
        }
    }

    fn draw_page(&self, s: &gtk::Snapshot, st: &State, p: usize, r: &Rect, view: &Rect) {
        let (pr, pg, pb) = placeholder_rgb(st.pixel_theme);
        let gr = grect(r);
        let doc = st.doc.as_ref().unwrap().handle.0;
        let sf = self.surface_scale();
        let (w, h) = ((r.w * sf).ceil() as u32, (r.h * sf).ceil() as u32);
        let want = self.key_for(st, p, w, 1);
        let filter = gtk::gsk::ScalingFilter::Linear;
        if let Some(t) = st.cache.peek(&want) {
            s.append_scaled_texture(t, filter, &gr);
        } else {
            // Best fallback: same theme/crop (largest), then anything for this page (old theme / zoom).
            let mut best: Option<(&folio_render::cache::CacheKey, u32)> = None;
            for k in st
                .cache
                .keys()
                .filter(|k| k.doc == doc && k.page == p && k.crop_hash == want.crop_hash)
            {
                let score = (k.theme == want.theme) as u32 * 1_000_000 + k.width_bucket;
                if best.is_none_or(|(_, b)| score > b) {
                    best = Some((k, score));
                }
            }
            match best.and_then(|(k, _)| st.cache.peek(k)) {
                Some(t) => s.append_scaled_texture(t, filter, &gr),
                None => {
                    let failed = st.failed.contains(&p);
                    let c = if failed {
                        rgba(0x9A, 0x9A, 0x9A, 1.0)
                    } else {
                        rgba(pr, pg, pb, 1.0)
                    };
                    s.append_color(&c, &gr);
                    if failed {
                        let layout = self
                            .canvas
                            .create_pango_layout(Some("This page failed to render"));
                        s.save();
                        s.translate(&graphene::Point::new(
                            (r.x + 16.0) as f32,
                            (r.y + 16.0) as f32,
                        ));
                        s.append_layout(&layout, &rgba(0x20, 0x20, 0x20, 1.0));
                        s.restore();
                    }
                }
            }
            if Self::needs_tiles(w, h) {
                for t in self.visible_tiles(st, p, r, view) {
                    if let Some(tex) = st.cache.peek(&t.key) {
                        let k = r.w / w as f64;
                        let (tx, ty, tw, th) = t.px;
                        let tr = Rect {
                            x: r.x + tx as f64 * k,
                            y: r.y + ty as f64 * k,
                            w: tw as f64 * k,
                            h: th as f64 * k,
                        };
                        s.append_scaled_texture(tex, filter, &grect(&tr));
                    }
                }
            }
        }
    }

    /// PDF-space rect → document rect for page `p` drawn at `r`.
    pub fn pdf_to_doc(&self, st: &State, p: usize, r: &Rect, pdf: &PdfRect) -> Option<Rect> {
        let geo = st
            .texts
            .get(&p)
            .map(|t| t.geometry)
            .or_else(|| st.search.geoms.get(&p).copied())?;
        let (dx, dy, dw, dh) = geo.pdf_rect_to_display(pdf);
        let c = st.crop_for(p).unwrap_or(CropBox::FULL);
        let (fx, fy) = ((dx / geo.width - c.x) / c.w, (dy / geo.height - c.y) / c.h);
        let (fw, fh) = (dw / geo.width / c.w, dh / geo.height / c.h);
        Some(Rect {
            x: r.x + fx * r.w,
            y: r.y + fy * r.h,
            w: fw * r.w,
            h: fh * r.h,
        })
    }

    /// Document point → PDF point on page `p` (needs geometry).
    pub fn doc_to_pdf(&self, st: &State, p: usize, x: f64, y: f64) -> Option<(f64, f64)> {
        let r = st.layout.rects.get(p).copied().flatten()?;
        let geo = st.texts.get(&p)?.geometry;
        let c = st.crop_for(p).unwrap_or(CropBox::FULL);
        let fx = c.x + ((x - r.x) / r.w).clamp(0.0, 1.0) * c.w;
        let fy = c.y + ((y - r.y) / r.h).clamp(0.0, 1.0) * c.h;
        Some(geo.display_to_pdf(fx * geo.width, fy * geo.height))
    }

    fn draw_overlays(&self, s: &gtk::Snapshot, st: &State, p: usize, r: &Rect, dark: bool) {
        // Search matches (spec 2.6): all yellow 0.4, current orange 0.55 — composited after theme.
        if let Some(ms) = st.search.by_page.get(&p) {
            for (i, m) in ms.iter().enumerate() {
                let is_cur = st.search.current == Some((p, i));
                let col = if is_cur {
                    rgba(0xFF, 0x9F, 0x0A, 0.55)
                } else {
                    rgba(0xFF, 0xD6, 0x0A, 0.40)
                };
                for pr in &m.rects {
                    if let Some(dr) = self.pdf_to_doc(st, p, r, pr) {
                        s.append_color(&col, &grect(&dr));
                    }
                }
            }
        }
        // Selection
        if let Some(sel) = &st.selection {
            if sel.page == p {
                if let (Some((a, b)), Some(t)) = (sel.range, st.texts.get(&p)) {
                    let accent = rgba(0x35, 0x84, 0xE4, 1.0);
                    let col = gtk::gdk::RGBA::new(
                        accent.red(),
                        accent.green(),
                        accent.blue(),
                        if dark { 0.45 } else { 0.30 },
                    );
                    for l in folio_core::quads::group_lines(&t.chars[a..=b]) {
                        let pr = PdfRect {
                            left: l.left,
                            bottom: l.bottom,
                            right: l.right,
                            top: l.top,
                        };
                        if let Some(dr) = self.pdf_to_doc(st, p, r, &pr) {
                            s.append_color(&col, &grect(&dr));
                        }
                    }
                }
            }
        }
        // Bookmark badge at the top-right corner.
        if st.bookmarks.iter().any(|b| b.page_index as usize == p) {
            let w = 14.0f32;
            let x = (r.x + r.w) as f32 - w - 12.0;
            let y = r.y as f32;
            let path = gtk::gsk::PathBuilder::new();
            path.move_to(x, y);
            path.line_to(x + w, y);
            path.line_to(x + w, y + 22.0);
            path.line_to(x + w / 2.0, y + 16.0);
            path.line_to(x, y + 22.0);
            path.close();
            s.append_fill(
                &path.to_path(),
                gtk::gsk::FillRule::Winding,
                &rgba(0xFF, 0x45, 0x3A, 0.9),
            );
        }
        let _ = PixelTheme::None;
    }
}
