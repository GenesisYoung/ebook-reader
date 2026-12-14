//! Auto-crop algorithm (spec 2.3.3, steps 2–8). Pure Rust, no dependencies.
//!
//! Input: 8-bit grayscale buffer (row-major, `w*h` bytes, no stride padding),
//! rendered at long side 512 px, white background, no theme, no crop, in
//! display orientation (after /Rotate). Output: normalized box in display
//! coordinates (spec 3.5).

use crate::models::CropBox;

pub const OTSU_MIN: u8 = 128;
pub const OTSU_MAX: u8 = 230;
pub const BORDER_INK_RATIO: f64 = 0.60;
pub const BORDER_MAX_FRACTION: f64 = 0.08;
pub const BLANK_INK_RATIO: f64 = 0.002;
pub const RUN: usize = 3;
pub const EXPAND: f64 = 0.02;
pub const MIN_AREA: f64 = 0.20;
pub const MAX_SAMPLES: usize = 40;
pub const PERCENTILE: f64 = 0.10;

/// Otsu threshold over a 256-bin histogram, clamped to [128, 230].
pub fn otsu_threshold(gray: &[u8]) -> u8 {
    let mut hist = [0u64; 256];
    for &g in gray {
        hist[g as usize] += 1;
    }
    let total = gray.len() as f64;
    if total == 0.0 {
        return OTSU_MAX;
    }
    let sum_all: f64 = hist
        .iter()
        .enumerate()
        .map(|(i, &c)| i as f64 * c as f64)
        .sum();
    let (mut w_b, mut sum_b) = (0.0f64, 0.0f64);
    let (mut best_t, mut best_var) = (0usize, -1.0f64);
    // Threshold t splits classes {g < t} and {g >= t}; ink is g < t.
    for t in 1..256 {
        w_b += hist[t - 1] as f64;
        sum_b += (t - 1) as f64 * hist[t - 1] as f64;
        let w_f = total - w_b;
        if w_b == 0.0 || w_f == 0.0 {
            continue;
        }
        let m_b = sum_b / w_b;
        let m_f = (sum_all - sum_b) / w_f;
        let var = w_b * w_f * (m_b - m_f) * (m_b - m_f);
        if var > best_var {
            best_var = var;
            best_t = t;
        }
    }
    if best_var < 0.0 {
        // Uniform image: no meaningful split.
        return OTSU_MAX;
    }
    (best_t as u8).clamp(OTSU_MIN, OTSU_MAX)
}

/// Content box of one page, or `None` if nearly blank / failed (step 7).
pub fn content_box(gray: &[u8], w: usize, h: usize) -> Option<CropBox> {
    if w < RUN || h < RUN || gray.len() < w * h {
        return None;
    }
    let t = otsu_threshold(&gray[..w * h]);
    let ink = |x: usize, y: usize| gray[y * w + x] < t;

    // Step 3: strip scanner black borders (counted as margin).
    let row_ratio = |y: usize, x0: usize, x1: usize| {
        (x0..x1).filter(|&x| ink(x, y)).count() as f64 / (x1 - x0).max(1) as f64
    };
    let col_ratio = |x: usize, y0: usize, y1: usize| {
        (y0..y1).filter(|&y| ink(x, y)).count() as f64 / (y1 - y0).max(1) as f64
    };
    let max_dy = (h as f64 * BORDER_MAX_FRACTION).floor() as usize;
    let max_dx = (w as f64 * BORDER_MAX_FRACTION).floor() as usize;
    let (mut top, mut bottom, mut left, mut right) = (0usize, h, 0usize, w);
    while top < max_dy && row_ratio(top, 0, w) >= BORDER_INK_RATIO {
        top += 1;
    }
    while h - bottom < max_dy && row_ratio(bottom - 1, 0, w) >= BORDER_INK_RATIO {
        bottom -= 1;
    }
    while left < max_dx && col_ratio(left, top, bottom) >= BORDER_INK_RATIO {
        left += 1;
    }
    while w - right < max_dx && col_ratio(right - 1, top, bottom) >= BORDER_INK_RATIO {
        right -= 1;
    }
    if bottom - top < RUN || right - left < RUN {
        return None;
    }

    // Step 4: per-row/column ink counts inside the border-stripped region.
    let rw = right - left;
    let rh = bottom - top;
    let mut rows = vec![0usize; rh];
    let mut cols = vec![0usize; rw];
    for y in top..bottom {
        for x in left..right {
            if ink(x, y) {
                rows[y - top] += 1;
                cols[x - left] += 1;
            }
        }
    }
    let row_blank: Vec<bool> = rows
        .iter()
        .map(|&c| (c as f64) / (rw as f64) < BLANK_INK_RATIO)
        .collect();
    let col_blank: Vec<bool> = cols
        .iter()
        .map(|&c| (c as f64) / (rh as f64) < BLANK_INK_RATIO)
        .collect();

    // Step 5: first run of 3 consecutive non-blank lines from each edge.
    let first_run = |blank: &[bool]| {
        (0..=blank.len().saturating_sub(RUN)).find(|&i| blank[i..i + RUN].iter().all(|b| !b))
    };
    let last_run = |blank: &[bool]| {
        (RUN - 1..blank.len())
            .rev()
            .find(|&i| blank[i + 1 - RUN..=i].iter().all(|b| !b))
            .map(|i| i + 1)
    };
    let y0 = top + first_run(&row_blank)?;
    let y1 = top + last_run(&row_blank)?;
    let x0 = left + first_run(&col_blank)?;
    let x1 = left + last_run(&col_blank)?;
    if y1 <= y0 || x1 <= x0 {
        return None;
    }

    // Step 6: expand by 2% of page width/height and clamp.
    let (fw, fh) = (w as f64, h as f64);
    let nx0 = (x0 as f64 / fw - EXPAND).max(0.0);
    let ny0 = (y0 as f64 / fh - EXPAND).max(0.0);
    let nx1 = (x1 as f64 / fw + EXPAND).min(1.0);
    let ny1 = (y1 as f64 / fh + EXPAND).min(1.0);
    let b = CropBox {
        x: nx0,
        y: ny0,
        w: nx1 - nx0,
        h: ny1 - ny0,
    };

    // Step 7.
    if b.w * b.h < MIN_AREA {
        return None;
    }
    Some(b)
}

/// Page indices to sample for book-wide crop (step 8): skip first 2 and last 2
/// pages, then up to 40 evenly spaced. Books with ≤ 4 pages sample all pages.
pub fn sample_pages(page_count: usize) -> Vec<usize> {
    let (lo, hi) = if page_count > 4 {
        (2, page_count - 2)
    } else {
        (0, page_count)
    };
    let n = hi - lo;
    if n <= MAX_SAMPLES {
        return (lo..hi).collect();
    }
    let mut v: Vec<usize> = (0..MAX_SAMPLES)
        .map(|i| lo + ((i as f64 + 0.5) * n as f64 / MAX_SAMPLES as f64).floor() as usize)
        .collect();
    v.dedup();
    v
}

/// Nearest-rank percentile on a sorted slice: rank = ceil(p*n), 1-based.
fn nearest_rank(sorted: &[f64], p: f64) -> f64 {
    let n = sorted.len();
    let rank = ((p * n as f64).ceil() as usize).clamp(1, n);
    sorted[rank - 1]
}

/// Combine per-page boxes into one shared box: per edge, the 10th percentile
/// toward the outside (left/top: low end; right/bottom: high end).
pub fn combine(boxes: &[CropBox]) -> Option<CropBox> {
    if boxes.is_empty() {
        return None;
    }
    let mut l: Vec<f64> = boxes.iter().map(|b| b.x).collect();
    let mut t: Vec<f64> = boxes.iter().map(|b| b.y).collect();
    let mut r: Vec<f64> = boxes.iter().map(|b| b.x + b.w).collect();
    let mut btm: Vec<f64> = boxes.iter().map(|b| b.y + b.h).collect();
    for v in [&mut l, &mut t, &mut r, &mut btm] {
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    }
    let x0 = nearest_rank(&l, PERCENTILE);
    let y0 = nearest_rank(&t, PERCENTILE);
    let x1 = top_rank(&r);
    let y1 = top_rank(&btm);
    Some(
        CropBox {
            x: x0,
            y: y0,
            w: (x1 - x0).max(0.0),
            h: (y1 - y0).max(0.0),
        }
        .rounded(),
    )
}

/// 10th percentile counted from the high end: the element at rank ceil(0.1*n) from the top.
fn top_rank(sorted: &[f64]) -> f64 {
    let n = sorted.len();
    let rank = ((PERCENTILE * n as f64).ceil() as usize).clamp(1, n);
    sorted[n - rank]
}

/// Odd/even shared boxes from (page_index, box) samples. Returns (crop_odd, crop_even):
/// crop_odd for even page_index (human pages 1, 3, …), crop_even for odd page_index.
/// If one parity has no samples, it borrows the other's box.
pub fn book_boxes(samples: &[(usize, CropBox)]) -> (Option<CropBox>, Option<CropBox>) {
    let odd: Vec<CropBox> = samples
        .iter()
        .filter(|(i, _)| i % 2 == 0)
        .map(|(_, b)| *b)
        .collect();
    let even: Vec<CropBox> = samples
        .iter()
        .filter(|(i, _)| i % 2 == 1)
        .map(|(_, b)| *b)
        .collect();
    let o = combine(&odd);
    let e = combine(&even);
    (o.or(e), e.or(o))
}

/// Synthetic test-image generator shared with the macOS implementation
/// (documented in shared/fixtures/README.md).
/// Part of the crop box grabbed in the manual-crop editor (spec 2.3.3).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Handle {
    Move,
    N,
    S,
    E,
    W,
    NE,
    NW,
    SE,
    SW,
}

/// Smallest manual crop box, as a fraction of the page in each direction.
pub const MIN_MANUAL: f64 = 0.1;

/// Which handle is under normalized point `(x, y)`; `tol` is the grab
/// distance in normalized units (per axis). Corners win over edges, edges
/// over the interior. `None` outside the box.
pub fn hit_handle(b: CropBox, x: f64, y: f64, tol: (f64, f64)) -> Option<Handle> {
    let (l, t, r, bt) = (b.x, b.y, b.x + b.w, b.y + b.h);
    let near = |v: f64, e: f64, tl: f64| (v - e).abs() <= tl;
    let in_x = x >= l - tol.0 && x <= r + tol.0;
    let in_y = y >= t - tol.1 && y <= bt + tol.1;
    if !(in_x && in_y) {
        return None;
    }
    let (nl, nr) = (near(x, l, tol.0), near(x, r, tol.0));
    let (nt, nb) = (near(y, t, tol.1), near(y, bt, tol.1));
    Some(match (nl, nr, nt, nb) {
        (true, _, true, _) => Handle::NW,
        (_, true, true, _) => Handle::NE,
        (true, _, _, true) => Handle::SW,
        (_, true, _, true) => Handle::SE,
        (true, _, _, _) => Handle::W,
        (_, true, _, _) => Handle::E,
        (_, _, true, _) => Handle::N,
        (_, _, _, true) => Handle::S,
        _ => Handle::Move,
    })
}

/// Apply a drag of `(dx, dy)` (normalized) on `h` to the box `start`.
/// The result stays inside the page and at least [`MIN_MANUAL`] in size;
/// a moved box keeps its size.
pub fn drag(start: CropBox, h: Handle, dx: f64, dy: f64) -> CropBox {
    let (mut l, mut t, mut r, mut b) = (start.x, start.y, start.x + start.w, start.y + start.h);
    if h == Handle::Move {
        let nx = (l + dx).clamp(0.0, 1.0 - start.w);
        let ny = (t + dy).clamp(0.0, 1.0 - start.h);
        return CropBox {
            x: nx,
            y: ny,
            w: start.w,
            h: start.h,
        };
    }
    let west = matches!(h, Handle::W | Handle::NW | Handle::SW);
    let east = matches!(h, Handle::E | Handle::NE | Handle::SE);
    let north = matches!(h, Handle::N | Handle::NE | Handle::NW);
    let south = matches!(h, Handle::S | Handle::SE | Handle::SW);
    if west {
        l = (l + dx).clamp(0.0, r - MIN_MANUAL);
    }
    if east {
        r = (r + dx).clamp(l + MIN_MANUAL, 1.0);
    }
    if north {
        t = (t + dy).clamp(0.0, b - MIN_MANUAL);
    }
    if south {
        b = (b + dy).clamp(t + MIN_MANUAL, 1.0);
    }
    CropBox {
        x: l,
        y: t,
        w: r - l,
        h: b - t,
    }
}

pub mod synth {
    /// White page `w×h`; fill rect (x0,y0,x1,y1) in pixel coords with value `v`.
    pub fn page(w: usize, h: usize) -> Vec<u8> {
        vec![255u8; w * h]
    }
    pub fn fill(buf: &mut [u8], w: usize, x0: usize, y0: usize, x1: usize, y1: usize, v: u8) {
        for y in y0..y1 {
            for x in x0..x1 {
                buf[y * w + x] = v;
            }
        }
    }
    /// "Text lines": rows of dark bars every 12 px, 6 px tall, inside the content rect.
    pub fn text_block(buf: &mut [u8], w: usize, x0: usize, y0: usize, x1: usize, y1: usize) {
        let mut y = y0;
        while y + 6 <= y1 {
            fill(buf, w, x0, y, x1, y + 6, 20);
            y += 12;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{drag, hit_handle, Handle, MIN_MANUAL};

    const B: CropBox = CropBox {
        x: 0.1,
        y: 0.2,
        w: 0.6,
        h: 0.5,
    };

    fn same(a: CropBox, b: CropBox) -> bool {
        (a.x - b.x).abs() < 1e-9
            && (a.y - b.y).abs() < 1e-9
            && (a.w - b.w).abs() < 1e-9
            && (a.h - b.h).abs() < 1e-9
    }

    #[test]
    fn handle_hit_testing() {
        let tol = (0.02, 0.02);
        assert_eq!(hit_handle(B, 0.1, 0.2, tol), Some(Handle::NW));
        assert_eq!(hit_handle(B, 0.7, 0.7, tol), Some(Handle::SE));
        assert_eq!(hit_handle(B, 0.4, 0.21, tol), Some(Handle::N));
        assert_eq!(hit_handle(B, 0.69, 0.4, tol), Some(Handle::E));
        assert_eq!(hit_handle(B, 0.4, 0.45, tol), Some(Handle::Move));
        assert_eq!(hit_handle(B, 0.9, 0.9, tol), None);
    }

    #[test]
    fn drag_edges_corners_and_move_stay_in_bounds() {
        let r = drag(B, Handle::W, -0.05, 0.0);
        assert!(same(
            r,
            CropBox {
                x: 0.05,
                w: 0.65,
                ..B
            }
        ));
        // Corner past the page edge clamps to it.
        let r = drag(B, Handle::SE, 0.9, 0.9);
        assert!(same(
            r,
            CropBox {
                x: 0.1,
                y: 0.2,
                w: 0.9,
                h: 0.8
            }
        ));
        // Edges cannot cross: minimum size is kept.
        let r = drag(B, Handle::N, 0.0, 0.9);
        assert!((r.h - MIN_MANUAL).abs() < 1e-9 && (r.y + r.h - 0.7).abs() < 1e-9);
        // Moving keeps the size and stops at the page edge.
        let r = drag(B, Handle::Move, 0.9, -0.9);
        assert!(same(
            r,
            CropBox {
                x: 0.4,
                y: 0.0,
                ..B
            }
        ));
        assert!(r.is_valid());
    }

    use super::synth::*;
    use super::*;

    const W: usize = 362; // A4 at long side 512
    const H: usize = 512;

    fn close(a: f64, b: f64) -> bool {
        (a - b).abs() < 0.01
    }

    #[test]
    fn otsu_clamped() {
        let mut g = page(100, 100);
        fill(&mut g, 100, 0, 0, 50, 100, 0);
        let t = otsu_threshold(&g);
        assert!((OTSU_MIN..=OTSU_MAX).contains(&t));
        assert_eq!(otsu_threshold(&page(10, 10)), OTSU_MAX);
    }

    #[test]
    fn simple_margins() {
        let mut g = page(W, H);
        // content 10%..85% horizontally, 8%..90% vertically
        let (x0, x1, y0, y1) = (36, 308, 41, 461);
        text_block(&mut g, W, x0, y0, x1, y1);
        let b = content_box(&g, W, H).unwrap();
        assert!(close(b.x, x0 as f64 / W as f64 - 0.02), "{b:?}");
        assert!(close(b.y, y0 as f64 / H as f64 - 0.02), "{b:?}");
        // bottom ends at the last ink row
        let last_ink_row = {
            let mut y = y0;
            let mut last = y0;
            while y + 6 <= y1 {
                last = y + 6;
                y += 12;
            }
            last
        };
        assert!(
            close(b.y + b.h, last_ink_row as f64 / H as f64 + 0.02),
            "{b:?}"
        );
        assert!(close(b.x + b.w, x1 as f64 / W as f64 + 0.02), "{b:?}");
    }

    #[test]
    fn black_scanner_border_is_margin() {
        let mut g = page(W, H);
        // 2%-wide black border on the left and top
        fill(&mut g, W, 0, 0, 8, H, 0);
        fill(&mut g, W, 0, 0, W, 10, 0);
        text_block(&mut g, W, 60, 80, 300, 440);
        let b = content_box(&g, W, H).unwrap();
        assert!(close(b.x, 60.0 / W as f64 - 0.02), "{b:?}");
        assert!(close(b.y, 80.0 / H as f64 - 0.02), "{b:?}");
    }

    #[test]
    fn speckle_noise_ignored() {
        let mut g = page(W, H);
        text_block(&mut g, W, 60, 80, 300, 440);
        // isolated specks in the margin (single pixels in a row < 0.2% ink, 1 row only)
        g[5 * W + 5] = 0;
        g[500 * W + 350] = 0;
        let b = content_box(&g, W, H).unwrap();
        assert!(close(b.x, 60.0 / W as f64 - 0.02), "{b:?}");
    }

    #[test]
    fn blank_page_not_cropped() {
        assert!(content_box(&page(W, H), W, H).is_none());
        let mut g = page(W, H);
        text_block(&mut g, W, 150, 200, 200, 240); // tiny content < 20% area
        assert!(content_box(&g, W, H).is_none());
    }

    #[test]
    fn sampling() {
        assert_eq!(sample_pages(3), vec![0, 1, 2]);
        assert_eq!(sample_pages(10), vec![2, 3, 4, 5, 6, 7]);
        let s = sample_pages(500);
        assert_eq!(s.len(), 40);
        assert!(s[0] >= 2 && *s.last().unwrap() < 498);
    }

    #[test]
    fn combine_takes_outer_percentile() {
        let mut boxes: Vec<CropBox> = (0..10)
            .map(|i| CropBox {
                x: 0.10 + i as f64 * 0.01,
                y: 0.10,
                w: 0.70,
                h: 0.80,
            })
            .collect();
        boxes[9] = CropBox {
            x: 0.0,
            y: 0.0,
            w: 1.0,
            h: 1.0,
        }; // outlier (cover-like)
        let c = combine(&boxes).unwrap();
        // 10 samples: rank ceil(1) → most outside value… which is the outlier.
        assert!(close(c.x, 0.0));
        let c = combine(&boxes[..9]).unwrap();
        assert!(close(c.x, 0.10), "{c:?}");
        assert!(close(c.x + c.w, 0.88), "{c:?}");
    }

    #[test]
    fn parity_split() {
        let a = CropBox {
            x: 0.1,
            y: 0.1,
            w: 0.7,
            h: 0.8,
        };
        let b = CropBox {
            x: 0.2,
            y: 0.1,
            w: 0.7,
            h: 0.8,
        };
        let (o, e) = book_boxes(&[(2, a), (3, b), (4, a), (5, b)]);
        assert_eq!(o.unwrap().x, 0.1);
        assert_eq!(e.unwrap().x, 0.2);
        let (o, e) = book_boxes(&[(2, a)]);
        assert_eq!(o, e);
    }
}
