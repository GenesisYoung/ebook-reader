//! Theme pixel processing on premultiplied BGRA8 buffers (spec 2.4 / 5.7).

/// Pixel processing applied to a rendered page.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
pub enum PixelTheme {
    /// Light theme, or dark with `dark_page_mode = off`.
    #[default]
    None,
    /// Multiply by #F4ECD8.
    Sepia,
    /// Hue-preserving lightness inversion mapped into [lo, hi].
    Invert,
    /// × 0.62 then × (1.0, 0.95, 0.85).
    Dim,
}

pub const SEPIA_TINT: (u8, u8, u8) = (0xF4, 0xEC, 0xD8);
pub const DARK_LO: u8 = 0x1E;
pub const DARK_HI: u8 = 0xD8;

/// Placeholder color for not-yet-rendered pages (spec 2.4: `lo` in dark).
pub fn placeholder_rgb(theme: PixelTheme) -> (u8, u8, u8) {
    match theme {
        PixelTheme::None => (255, 255, 255),
        PixelTheme::Sepia => SEPIA_TINT,
        PixelTheme::Invert => (DARK_LO, DARK_LO, DARK_LO),
        PixelTheme::Dim => dim_rgb(255, 255, 255),
    }
}

#[inline]
fn div255(v: u32) -> u8 {
    ((v + 127) / 255) as u8
}

/// Lightness inversion of one opaque RGB pixel, mapped into [lo, hi].
#[inline]
pub fn invert_rgb(r: u8, g: u8, b: u8) -> (u8, u8, u8) {
    let (r, g, b) = (r as i32, g as i32, b as i32);
    let k = 255 - (r.max(g).max(b) + r.min(g).min(b));
    let map = |c: i32| {
        let c1 = (c + k).clamp(0, 255) as u32;
        DARK_LO + div255(c1 * (DARK_HI - DARK_LO) as u32)
    };
    (map(r), map(g), map(b))
}

#[inline]
pub fn sepia_rgb(r: u8, g: u8, b: u8) -> (u8, u8, u8) {
    (
        div255(r as u32 * SEPIA_TINT.0 as u32),
        div255(g as u32 * SEPIA_TINT.1 as u32),
        div255(b as u32 * SEPIA_TINT.2 as u32),
    )
}

#[inline]
pub fn dim_rgb(r: u8, g: u8, b: u8) -> (u8, u8, u8) {
    let f = |c: u8, t: f32| (c as f32 * 0.62 * t).round().clamp(0.0, 255.0) as u8;
    (f(r, 1.0), f(g, 0.95), f(b, 0.85))
}

fn apply_fn(buf: &mut [u8], f: impl Fn(u8, u8, u8) -> (u8, u8, u8)) {
    for px in buf.as_chunks_mut::<4>().0 {
        let a = px[3];
        if a == 255 {
            let (r, g, b) = f(px[2], px[1], px[0]);
            px[0] = b;
            px[1] = g;
            px[2] = r;
        } else if a != 0 {
            // un-premultiply, transform, premultiply
            let un = |c: u8| ((c as u32 * 255 + a as u32 / 2) / a as u32).min(255) as u8;
            let (r, g, b) = f(un(px[2]), un(px[1]), un(px[0]));
            let pm = |c: u8| div255(c as u32 * a as u32);
            px[0] = pm(b);
            px[1] = pm(g);
            px[2] = pm(r);
        }
    }
}

/// Apply a theme to a premultiplied BGRA8 buffer in place. Large buffers are
/// split across up to 4 threads (pixel work only; no PDFium calls).
pub fn apply(theme: PixelTheme, buf: &mut [u8]) {
    let f: fn(u8, u8, u8) -> (u8, u8, u8) = match theme {
        PixelTheme::None => return,
        PixelTheme::Sepia => sepia_rgb,
        PixelTheme::Invert => invert_rgb,
        PixelTheme::Dim => dim_rgb,
    };
    const PAR_THRESHOLD: usize = 4 * 1024 * 1024;
    if buf.len() < PAR_THRESHOLD {
        apply_fn(buf, f);
        return;
    }
    let threads = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(2)
        .clamp(2, 4);
    let chunk = (buf.len() / threads + 3) & !3;
    std::thread::scope(|s| {
        for part in buf.chunks_mut(chunk) {
            s.spawn(move || apply_fn(part, f));
        }
    });
}

/// Apply `theme` only inside a pixel rectangle (used for dimming image regions).
pub fn apply_rect(
    theme: PixelTheme,
    buf: &mut [u8],
    stride: usize,
    x0: usize,
    y0: usize,
    x1: usize,
    y1: usize,
) {
    for y in y0..y1 {
        let row = &mut buf[y * stride + x0 * 4..y * stride + x1 * 4];
        match theme {
            PixelTheme::None => {}
            PixelTheme::Sepia => apply_fn(row, sepia_rgb),
            PixelTheme::Invert => apply_fn(row, invert_rgb),
            PixelTheme::Dim => apply_fn(row, dim_rgb),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invert_known_values() {
        // white → lo, black → hi
        assert_eq!(invert_rgb(255, 255, 255), (DARK_LO, DARK_LO, DARK_LO));
        assert_eq!(invert_rgb(0, 0, 0), (DARK_HI, DARK_HI, DARK_HI));
        // mid gray stays mid (L = 0.5 ↦ 0.5)
        let (r, _, _) = invert_rgb(128, 128, 128);
        assert!((r as i32 - (30 + (127 * 186 + 127) / 255)).abs() <= 1);
        // pure red keeps hue: L = 0.5 → unchanged before mapping
        let (r, g, b) = invert_rgb(255, 0, 0);
        assert_eq!((r, g, b), (DARK_HI, DARK_LO, DARK_LO));
        // dark red (128,0,0): L≈0.25 → 0.75 → (255,127,127) before mapping; still reddish
        let (r, g, b) = invert_rgb(128, 0, 0);
        assert!(r > g && g == b);
        assert_eq!(r, DARK_HI);
    }

    #[test]
    fn invert_is_involution_without_mapping() {
        let raw = |r: i32, g: i32, b: i32| {
            let k = 255 - (r.max(g).max(b) + r.min(g).min(b));
            (r + k, g + k, b + k)
        };
        for &(r, g, b) in &[(10, 200, 90), (255, 128, 0), (33, 33, 34)] {
            let (a, b2, c) = raw(r, g, b);
            assert_eq!(raw(a, b2, c), (r, g, b));
        }
    }

    #[test]
    fn sepia_and_dim() {
        assert_eq!(sepia_rgb(255, 255, 255), SEPIA_TINT);
        assert_eq!(sepia_rgb(0, 0, 0), (0, 0, 0));
        assert_eq!(dim_rgb(255, 255, 255), (158, 150, 134));
    }

    #[test]
    fn buffer_bgra_order_and_premultiplied() {
        // one opaque red pixel (B,G,R,A) and one half-transparent white pixel
        let mut buf = vec![0, 0, 255, 255, 128, 128, 128, 128];
        apply(PixelTheme::Sepia, &mut buf);
        assert_eq!(&buf[0..4], &[0, 0, 0xF4, 255]);
        // premultiplied white @ alpha 128 → sepia premultiplied
        assert_eq!(buf[7], 128);
        assert!((buf[6] as i32 - (0xF4 * 128 / 255)).abs() <= 1);
        let mut big = vec![255u8; 4 * 1024 * 1024 + 16];
        apply(PixelTheme::Invert, &mut big);
        assert!(big
            .as_chunks::<4>()
            .0
            .iter()
            .all(|p| *p == [DARK_LO, DARK_LO, DARK_LO, 255]));
    }
}
