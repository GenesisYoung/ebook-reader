//! Render requests and texture cache management (spec 2.10 / 5.4 / 5.5).

use super::{Msg, Reader, State};
use folio_core::models::{CropBox, LayoutMode};
use folio_render::cache::{bucket, CacheKey};
use folio_render::{Job, Priority, RenderRequest};
use gtk::prelude::*;
use std::collections::HashSet;
use std::rc::Rc;

pub const TILE: u32 = 512;
pub const MAX_DIM: u32 = 4096;
pub const MAX_PIXELS: u64 = 16_000_000;

pub fn crop_hash(c: Option<CropBox>) -> u64 {
    match c {
        None => 0,
        Some(c) => {
            let q = |v: f64| (v * 100_000.0).round() as u64;
            (q(c.x) << 48) ^ (q(c.y) << 32) ^ (q(c.w) << 16) ^ q(c.h) ^ 1
        }
    }
}

/// Tile index folded into the crop hash (tiles are separate cache entries).
fn tile_hash(base: u64, tx: u32, ty: u32) -> u64 {
    base ^ (0x9E37_79B9_7F4A_7C15u64.wrapping_mul((tx as u64) << 20 | ty as u64 | 1 << 40))
}

pub struct Tile {
    pub key: CacheKey,
    /// Sub-rectangle in page pixel space.
    pub px: (u32, u32, u32, u32),
}

impl Reader {
    pub fn surface_scale(&self) -> f64 {
        self.canvas
            .native()
            .and_then(|n| n.surface())
            .map(|s| s.scale())
            .unwrap_or(self.canvas.scale_factor() as f64)
            .max(1.0)
    }

    /// Target device-pixel size for a page rect.
    fn target_px(&self, w: f64, h: f64) -> (u32, u32) {
        let s = self.surface_scale();
        (
            (w * s).ceil().max(1.0) as u32,
            (h * s).ceil().max(1.0) as u32,
        )
    }

    pub fn needs_tiles(w: u32, h: u32) -> bool {
        w > MAX_DIM || h > MAX_DIM || (w as u64 * h as u64) > MAX_PIXELS
    }

    pub fn key_for(&self, st: &State, page: usize, width: u32, quality: u8) -> CacheKey {
        CacheKey {
            doc: st.doc.as_ref().map(|d| d.handle.0).unwrap_or(0),
            page,
            width_bucket: bucket(width),
            theme: st.pixel_theme,
            preserve_images: st.preserve_images,
            crop_hash: crop_hash(st.crop_for(page)),
            quality,
        }
    }

    /// Tiles of a page that intersect the visible document rect.
    pub fn visible_tiles(
        &self,
        st: &State,
        page: usize,
        pr: &super::layout::Rect,
        view: &super::layout::Rect,
    ) -> Vec<Tile> {
        let (w, h) = self.target_px(pr.w, pr.h);
        let s = w as f64 / pr.w;
        let base = self.key_for(st, page, w, 1);
        let x0 = (((view.x - pr.x).max(0.0) * s) as u32) / TILE;
        let y0 = (((view.y - pr.y).max(0.0) * s) as u32) / TILE;
        let x1 = ((((view.x + view.w - pr.x).min(pr.w)) * s).max(0.0) as u32)
            .min(w.saturating_sub(1))
            / TILE;
        let y1 = ((((view.y + view.h - pr.y).min(pr.h)) * s).max(0.0) as u32)
            .min(h.saturating_sub(1))
            / TILE;
        let mut v = Vec::new();
        for ty in y0..=y1 {
            for tx in x0..=x1 {
                let px = (
                    tx * TILE,
                    ty * TILE,
                    TILE.min(w - tx * TILE),
                    TILE.min(h - ty * TILE),
                );
                let mut key = base;
                key.crop_hash = tile_hash(base.crop_hash, tx, ty);
                v.push(Tile { key, px });
            }
        }
        v
    }

    pub fn visible_keys(&self) -> HashSet<CacheKey> {
        let st = self.state.borrow();
        let view = self.view_rect();
        let mut set = HashSet::new();
        for p in st.layout.visible_pages(&view) {
            let r = st.layout.rects[p].unwrap();
            let (w, h) = self.target_px(r.w, r.h);
            set.insert(self.key_for(&st, p, w, 1));
            set.insert(self.key_for(&st, p, (w / 4).max(1), 0));
            if Self::needs_tiles(w, h) {
                for t in self.visible_tiles(&st, p, &r, &view) {
                    set.insert(t.key);
                }
            }
        }
        set
    }

    /// Request visible pages (low-res then full), then prefetch neighbours.
    pub fn request_visible(&self) {
        let ctx = self.ctx();
        let generation = ctx.render.bump_generation();
        let view = self.view_rect();
        let prefetch = ctx.settings.borrow().prefetch_pages as usize;
        let mut st = self.state.borrow_mut();
        let Some(doc) = &st.doc else { return };
        let n = doc.page_count;
        let visible = st.layout.visible_pages(&view);
        if visible.is_empty() {
            return;
        }
        // touch visible textures in the LRU
        let cur = st.current;
        let mut jobs: Vec<(usize, Priority, u32)> = visible
            .iter()
            .map(|&p| (p, Priority::Visible, p.abs_diff(cur) as u32))
            .collect();
        let mode = st.view.as_ref().map(|v| v.layout_mode).unwrap_or_default();
        let (first, last) = (visible[0], *visible.last().unwrap());
        let down = view.y >= st.last_vadj;
        st.last_vadj = view.y;
        let (before, after) = if mode == LayoutMode::Continuous {
            if down {
                (prefetch, prefetch + 1)
            } else {
                (prefetch + 1, prefetch)
            }
        } else if mode == LayoutMode::Spread {
            (prefetch * 2, prefetch * 2)
        } else {
            (prefetch, prefetch)
        };
        for p in first.saturating_sub(before)..first {
            jobs.push((p, Priority::Prefetch, (first - p) as u32));
        }
        for p in (last + 1)..(last + 1 + after).min(n) {
            jobs.push((p, Priority::Prefetch, (p - last) as u32));
        }
        let scale = st.layout.scale;
        let sizes = st.cropped_sizes();
        for (p, prio, dist) in jobs {
            let rect = st.layout.rects[p].unwrap_or(super::layout::Rect {
                x: 0.0,
                y: 0.0,
                w: sizes[p].0 * scale,
                h: sizes[p].1 * scale,
            });
            let (w, h) = self.target_px(rect.w, rect.h);
            if Self::needs_tiles(w, h) {
                if prio != Priority::Visible {
                    continue;
                }
                // low-res whole page (capped) underneath, then visible tiles
                let lw = (w / 4).min(2048);
                let lh = ((h as f64) * lw as f64 / w as f64).ceil() as u32;
                let lk = self.key_for(&st, p, lw, 0);
                let c = st.crop_for(p);
                self.submit(&mut st, lk, p, lw, lh, c, prio, dist, generation);
                for t in self.visible_tiles(&st, p, &rect, &view) {
                    let c = st.crop_for(p).unwrap_or(CropBox::FULL);
                    let (tx, ty, tw, th) = t.px;
                    let sub = CropBox {
                        x: c.x + c.w * tx as f64 / w as f64,
                        y: c.y + c.h * ty as f64 / h as f64,
                        w: c.w * tw as f64 / w as f64,
                        h: c.h * th as f64 / h as f64,
                    };
                    self.submit(&mut st, t.key, p, tw, th, Some(sub), prio, dist, generation);
                }
                continue;
            }
            let full = self.key_for(&st, p, w, 1);
            if st.cache.get(&full).is_some() {
                continue;
            }
            let have_any = st.cache.keys().any(|k| k.page == p && k.doc == full.doc);
            if !have_any && prio == Priority::Visible {
                let lk = self.key_for(&st, p, (w / 4).max(1), 0);
                let c = st.crop_for(p);
                self.submit(
                    &mut st,
                    lk,
                    p,
                    (w / 4).max(1),
                    (h / 4).max(1),
                    c,
                    prio,
                    dist,
                    generation,
                );
            }
            let c = st.crop_for(p);
            self.submit(&mut st, full, p, w, h, c, prio, dist, generation);
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn submit(
        &self,
        st: &mut State,
        key: CacheKey,
        page: usize,
        w: u32,
        h: u32,
        crop: Option<CropBox>,
        prio: Priority,
        dist: u32,
        generation: u64,
    ) {
        if st.cache.contains(&key) || st.pending.contains(&key) {
            return;
        }
        let Some(doc) = &st.doc else { return };
        let handle = doc.handle;
        st.pending.insert(key);
        let req = RenderRequest {
            page,
            width: w,
            height: h,
            crop,
            theme: st.pixel_theme,
            preserve_images: st.preserve_images,
            grayscale: false,
        };
        let tx = self.tx.clone();
        let session = st.session;
        let mut job = Job::new(prio, move |b| match b.render(handle, &req) {
            Ok(bmp) => {
                let _ = tx.send_blocking(Msg::Rendered { session, key, bmp });
            }
            Err(e) => {
                tracing::warn!("page {page} failed to render: {e}");
                let _ = tx.send_blocking(Msg::RenderFailed { session, key });
            }
        })
        .distance(dist)
        .generation(generation);
        // Dedup key: one in-flight job per cache key.
        let mut hsh = std::collections::hash_map::DefaultHasher::new();
        std::hash::Hash::hash(&key, &mut hsh);
        job = job.key(std::hash::Hasher::finish(&hsh));
        self.ctx().render.submit(job);
        // A cancelled job never reports back; let it be re-requested later.
        if prio != Priority::Visible {
            let w = self.ctx().reader.borrow().as_ref().map(Rc::downgrade);
            glib::timeout_add_local_once(std::time::Duration::from_secs(3), move || {
                if let Some(r) = w.and_then(|w| w.upgrade()) {
                    r.state.borrow_mut().pending.remove(&key);
                }
            });
        }
    }

    pub fn on_rendered(&self, key: CacheKey, bmp: folio_render::Bitmap) {
        let bytes = glib::Bytes::from_owned(bmp.data);
        let tex = gtk::gdk::MemoryTexture::new(
            bmp.width as i32,
            bmp.height as i32,
            gtk::gdk::MemoryFormat::B8g8r8a8Premultiplied,
            &bytes,
            bmp.stride as usize,
        );
        let vis = self.visible_keys();
        let limit = self.ctx().settings.borrow().cache_limit_mb as usize * 1024 * 1024;
        let mut st = self.state.borrow_mut();
        st.pending.remove(&key);
        if st.cache.limit() != limit {
            st.cache.set_limit(limit, &|k| vis.contains(k));
        }
        st.cache.insert(
            key,
            tex.upcast(),
            (bmp.width * bmp.height * 4) as usize,
            &|k| vis.contains(k),
        );
        if key.quality == 0 && vis.contains(&key) && !st.turn_preview_logged {
            if let Some(t) = st.turn_started {
                crate::perf::log("page_turn_preview", t);
                st.turn_preview_logged = true;
            }
        }
        if key.quality == 1 && vis.contains(&key) {
            st.failed.remove(&key.page);
            if !st.first_page_logged {
                if let Some(t) = st.open_started.take() {
                    crate::perf::log("open_first_page", t);
                }
                st.first_page_logged = true;
            }
            if let Some(t) = st.turn_started.take() {
                crate::perf::log("page_turn", t);
            }
        }
        drop(st);
        self.canvas.queue_draw();
    }

    /// Ensure text + links of a page are loaded (for selection / links).
    pub fn ensure_text(&self, page: usize) {
        let mut st = self.state.borrow_mut();
        if st.texts.contains_key(&page) || st.text_pending.contains(&page) {
            return;
        }
        let Some(d) = &st.doc else { return };
        let handle = d.handle;
        let session = st.session;
        st.text_pending.insert(page);
        let tx = self.tx.clone();
        drop(st);
        self.ctx()
            .render
            .submit(Job::new(Priority::Visible, move |b| {
                let text = b.page_text(handle, page);
                let links = b.links(handle, page);
                let _ = tx.send_blocking(Msg::Text {
                    session,
                    page,
                    text,
                    links,
                });
            }));
    }
}
