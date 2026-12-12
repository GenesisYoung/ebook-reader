//! Page layout in document coordinates (logical pixels; 100% = 1 pt per px).
//! Pure computation, unit-tested (spec 2.3.1 / 2.3.2).

use folio_core::models::{LayoutMode, ZoomMode};

pub const ZOOM_STEPS: [f64; 19] = [
    0.10, 0.25, 0.33, 0.50, 0.67, 0.75, 0.90, 1.00, 1.10, 1.25, 1.50, 1.75, 2.00, 2.50, 3.00, 4.00,
    5.00, 6.00, 8.00,
];
pub const MIN_ZOOM: f64 = 0.10;
pub const MAX_ZOOM: f64 = 8.0;
pub const H_MARGIN: f64 = 16.0;
pub const SPINE_GAP: f64 = 0.0;

pub fn zoom_in(s: f64) -> f64 {
    ZOOM_STEPS
        .iter()
        .copied()
        .find(|&z| z > s + 1e-6)
        .unwrap_or(MAX_ZOOM)
}
pub fn zoom_out(s: f64) -> f64 {
    ZOOM_STEPS
        .iter()
        .rev()
        .copied()
        .find(|&z| z < s - 1e-6)
        .unwrap_or(MIN_ZOOM)
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub fn contains(&self, x: f64, y: f64) -> bool {
        x >= self.x && x < self.x + self.w && y >= self.y && y < self.y + self.h
    }
    pub fn intersects(&self, o: &Rect) -> bool {
        self.x < o.x + o.w && o.x < self.x + self.w && self.y < o.y + o.h && o.y < self.y + self.h
    }
    pub fn bottom(&self) -> f64 {
        self.y + self.h
    }
}

/// A "view unit": one page (single/continuous) or a spread of one/two pages.
#[derive(Debug, Clone, PartialEq)]
pub struct Spread {
    pub pages: Vec<usize>,
}

/// Spreads for spread mode (spec 2.3.1).
pub fn spreads(page_count: usize, cover_offset: bool) -> Vec<Spread> {
    let mut v = Vec::new();
    let mut i = 0;
    if cover_offset && page_count > 0 {
        v.push(Spread { pages: vec![0] });
        i = 1;
    }
    while i < page_count {
        if i + 1 < page_count {
            v.push(Spread {
                pages: vec![i, i + 1],
            });
        } else {
            v.push(Spread { pages: vec![i] });
        }
        i += 2;
    }
    v
}

pub fn spread_index_of(spreads: &[Spread], page: usize) -> usize {
    spreads
        .iter()
        .position(|s| s.pages.contains(&page))
        .unwrap_or(0)
}

#[derive(Debug, Clone)]
pub struct LayoutInput<'a> {
    /// Page sizes in points after crop (display orientation).
    pub sizes: &'a [(f64, f64)],
    pub mode: LayoutMode,
    pub cover_offset: bool,
    pub zoom_mode: ZoomMode,
    pub zoom_scale: f64,
    pub viewport: (f64, f64),
    pub gap: f64,
    /// Current page (for paginated modes: which page/spread is shown).
    pub current: usize,
}

#[derive(Debug, Clone, Default)]
pub struct Layout {
    /// Rect per page index; `None` for pages not shown (paginated modes).
    pub rects: Vec<Option<Rect>>,
    pub width: f64,
    pub height: f64,
    /// Effective scale (logical px per pt).
    pub scale: f64,
}

impl Layout {
    pub fn visible_pages(&self, view: &Rect) -> Vec<usize> {
        self.rects
            .iter()
            .enumerate()
            .filter_map(|(i, r)| r.filter(|r| r.intersects(view)).map(|_| i))
            .collect()
    }
    /// Page under a document point.
    pub fn page_at(&self, x: f64, y: f64) -> Option<usize> {
        self.rects
            .iter()
            .position(|r| r.is_some_and(|r| r.contains(x, y)))
    }
    /// Continuous mode: page under the vertical midline (spec 2.3.1) + offset of viewport top in page.
    pub fn page_at_y(&self, y: f64) -> Option<usize> {
        let mut best = None;
        for (i, r) in self.rects.iter().enumerate() {
            if let Some(r) = r {
                if y < r.y {
                    return best.or(Some(i));
                }
                best = Some(i);
                if y < r.bottom() {
                    return Some(i);
                }
            }
        }
        best
    }
}

fn fit_scale(w: f64, h: f64, inp: &LayoutInput) -> f64 {
    let (vw, vh) = inp.viewport;
    let s = match inp.zoom_mode {
        ZoomMode::FitWidth => (vw - 2.0 * H_MARGIN).max(50.0) / w.max(1.0),
        ZoomMode::FitPage => ((vw - 2.0 * H_MARGIN).max(50.0) / w.max(1.0))
            .min((vh - 2.0 * inp.gap.max(8.0)).max(50.0) / h.max(1.0)),
        ZoomMode::Custom => inp.zoom_scale,
    };
    s.clamp(MIN_ZOOM, MAX_ZOOM)
}

pub fn compute(inp: &LayoutInput) -> Layout {
    let n = inp.sizes.len();
    let mut rects = vec![None; n];
    if n == 0 {
        return Layout::default();
    }
    let (vw, vh) = inp.viewport;
    match inp.mode {
        LayoutMode::Continuous => {
            let max_w = inp.sizes.iter().map(|s| s.0).fold(0.0, f64::max);
            let max_h = inp.sizes.iter().map(|s| s.1).fold(0.0, f64::max);
            let scale = fit_scale(max_w, max_h, inp);
            let content_w = max_w * scale;
            let width = (content_w + 2.0 * H_MARGIN).max(vw);
            let mut y = inp.gap;
            for (i, &(w, h)) in inp.sizes.iter().enumerate() {
                let (pw, ph) = (w * scale, h * scale);
                rects[i] = Some(Rect {
                    x: ((width - pw) / 2.0).floor(),
                    y: y.floor(),
                    w: pw,
                    h: ph,
                });
                y += ph + inp.gap;
            }
            Layout {
                rects,
                width,
                height: y.max(vh),
                scale,
            }
        }
        LayoutMode::Single => {
            let cur = inp.current.min(n - 1);
            let (w, h) = inp.sizes[cur];
            let scale = fit_scale(w, h, inp);
            let (pw, ph) = (w * scale, h * scale);
            let width = (pw + 2.0 * H_MARGIN).max(vw);
            let height = (ph + 2.0 * inp.gap.max(8.0)).max(vh);
            rects[cur] = Some(Rect {
                x: ((width - pw) / 2.0).floor(),
                y: ((height - ph) / 2.0).floor(),
                w: pw,
                h: ph,
            });
            Layout {
                rects,
                width,
                height,
                scale,
            }
        }
        LayoutMode::Spread => {
            let sp = spreads(n, inp.cover_offset);
            let s = &sp[spread_index_of(&sp, inp.current.min(n - 1))];
            // A lone cover page sits on the right half; size the spread as if it had a partner.
            let (lw, lh) = inp.sizes[s.pages[0]];
            let (rw, rh) = s.pages.get(1).map(|&p| inp.sizes[p]).unwrap_or((lw, lh));
            let total_w = lw + SPINE_GAP + rw;
            let total_h = lh.max(rh);
            let scale = fit_scale(total_w, total_h, inp);
            let width = (total_w * scale + 2.0 * H_MARGIN).max(vw);
            let height = (total_h * scale + 2.0 * inp.gap.max(8.0)).max(vh);
            let x0 = ((width - total_w * scale) / 2.0).floor();
            let y_of = |h: f64| ((height - h * scale) / 2.0).floor();
            let lone_cover = s.pages.len() == 1 && inp.cover_offset && s.pages[0] == 0;
            if s.pages.len() == 2 {
                rects[s.pages[0]] = Some(Rect {
                    x: x0,
                    y: y_of(lh),
                    w: lw * scale,
                    h: lh * scale,
                });
                rects[s.pages[1]] = Some(Rect {
                    x: x0 + (lw + SPINE_GAP) * scale,
                    y: y_of(rh),
                    w: rw * scale,
                    h: rh * scale,
                });
            } else if lone_cover {
                rects[s.pages[0]] = Some(Rect {
                    x: x0 + (lw + SPINE_GAP) * scale,
                    y: y_of(lh),
                    w: lw * scale,
                    h: lh * scale,
                });
            } else {
                rects[s.pages[0]] = Some(Rect {
                    x: x0,
                    y: y_of(lh),
                    w: lw * scale,
                    h: lh * scale,
                });
            }
            Layout {
                rects,
                width,
                height,
                scale,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn inp<'a>(sizes: &'a [(f64, f64)], mode: LayoutMode) -> LayoutInput<'a> {
        LayoutInput {
            sizes,
            mode,
            cover_offset: true,
            zoom_mode: ZoomMode::FitWidth,
            zoom_scale: 1.0,
            viewport: (632.0, 800.0),
            gap: 8.0,
            current: 0,
        }
    }

    #[test]
    fn zoom_steps() {
        assert_eq!(zoom_in(1.0), 1.10);
        assert_eq!(zoom_out(1.0), 0.90);
        assert_eq!(zoom_in(8.0), 8.0);
        assert_eq!(zoom_out(0.1), 0.1);
        assert_eq!(zoom_in(1.05), 1.10);
    }

    #[test]
    fn spread_pairing() {
        let s = spreads(5, true);
        assert_eq!(
            s.iter().map(|s| s.pages.clone()).collect::<Vec<_>>(),
            vec![vec![0], vec![1, 2], vec![3, 4]]
        );
        let s = spreads(5, false);
        assert_eq!(
            s.iter().map(|s| s.pages.clone()).collect::<Vec<_>>(),
            vec![vec![0, 1], vec![2, 3], vec![4]]
        );
    }

    #[test]
    fn continuous_fit_width() {
        let sizes = vec![(600.0, 800.0); 3];
        let l = compute(&inp(&sizes, LayoutMode::Continuous));
        assert!((l.scale - 1.0).abs() < 1e-9);
        let r1 = l.rects[1].unwrap();
        assert_eq!(r1.y, 8.0 + 800.0 + 8.0);
        assert_eq!(r1.x, 16.0);
        assert_eq!(l.page_at_y(900.0), Some(1));
        assert_eq!(
            l.visible_pages(&Rect {
                x: 0.0,
                y: 700.0,
                w: 632.0,
                h: 200.0
            }),
            vec![0, 1]
        );
    }

    #[test]
    fn fit_page_and_custom() {
        let sizes = vec![(600.0, 800.0)];
        let mut i = inp(&sizes, LayoutMode::Single);
        i.zoom_mode = ZoomMode::FitPage;
        let l = compute(&i);
        assert!(l.rects[0].unwrap().h <= 800.0 - 16.0 + 1e-9);
        i.zoom_mode = ZoomMode::Custom;
        i.zoom_scale = 2.0;
        assert_eq!(compute(&i).scale, 2.0);
    }

    #[test]
    fn spread_cover_on_right() {
        let sizes = vec![(300.0, 400.0); 4];
        let mut i = inp(&sizes, LayoutMode::Spread);
        let l = compute(&i);
        let r = l.rects[0].unwrap();
        assert!(r.x > l.width / 2.0 - 1.0, "cover on right half");
        i.current = 2;
        let l = compute(&i);
        assert!(l.rects[1].is_some() && l.rects[2].is_some() && l.rects[0].is_none());
        assert!(
            (l.rects[1].unwrap().x + l.rects[1].unwrap().w - l.rects[2].unwrap().x).abs() < 1e-6,
            "spine gap 0"
        );
    }
}
