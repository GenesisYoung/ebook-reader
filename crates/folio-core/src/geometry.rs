//! Page geometry: mapping between PDF user space (spec 3.4) and display
//! space (spec 3.5: points, top-left origin, y down, after /Rotate,
//! relative to the CropBox).

use serde::{Deserialize, Serialize};

/// Rectangle in PDF user space: left, bottom, right, top.
#[derive(Debug, Clone, Copy, PartialEq, Default, Serialize, Deserialize)]
pub struct PdfRect {
    pub left: f64,
    pub bottom: f64,
    pub right: f64,
    pub top: f64,
}

impl PdfRect {
    pub fn width(&self) -> f64 {
        self.right - self.left
    }
    pub fn height(&self) -> f64 {
        self.top - self.bottom
    }
}

/// Geometry of one page.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct PageGeometry {
    /// Display width/height in points (after /Rotate).
    pub width: f64,
    pub height: f64,
    /// /Rotate in quarter turns clockwise (0..=3).
    pub rotation: u8,
    /// Effective CropBox in PDF user space (None if not loaded yet).
    pub crop_box: Option<PdfRect>,
}

impl PageGeometry {
    /// Display point (x right, y down) from PDF user space. Needs `crop_box`.
    pub fn pdf_to_display(&self, x: f64, y: f64) -> (f64, f64) {
        let c = self.crop_box.unwrap_or(PdfRect {
            left: 0.0,
            bottom: 0.0,
            right: self.width,
            top: self.height,
        });
        match self.rotation & 3 {
            0 => (x - c.left, c.top - y),
            1 => (y - c.bottom, x - c.left),
            2 => (c.right - x, y - c.bottom),
            _ => (c.top - y, c.right - x),
        }
    }

    /// Inverse of [`pdf_to_display`].
    pub fn display_to_pdf(&self, dx: f64, dy: f64) -> (f64, f64) {
        let c = self.crop_box.unwrap_or(PdfRect {
            left: 0.0,
            bottom: 0.0,
            right: self.width,
            top: self.height,
        });
        match self.rotation & 3 {
            0 => (dx + c.left, c.top - dy),
            1 => (dy + c.left, dx + c.bottom),
            2 => (c.right - dx, dy + c.bottom),
            _ => (c.right - dy, c.top - dx),
        }
    }

    /// Display-space rectangle (x, y, w, h) covering a PDF-space rectangle.
    pub fn pdf_rect_to_display(&self, r: &PdfRect) -> (f64, f64, f64, f64) {
        let (ax, ay) = self.pdf_to_display(r.left, r.bottom);
        let (bx, by) = self.pdf_to_display(r.right, r.top);
        (ax.min(bx), ay.min(by), (ax - bx).abs(), (ay - by).abs())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn geom(rot: u8) -> PageGeometry {
        let c = PdfRect {
            left: 100.0,
            bottom: 200.0,
            right: 712.0,
            top: 992.0,
        };
        let (w, h) = if rot.is_multiple_of(2) {
            (c.width(), c.height())
        } else {
            (c.height(), c.width())
        };
        PageGeometry {
            width: w,
            height: h,
            rotation: rot,
            crop_box: Some(c),
        }
    }

    #[test]
    fn corners_and_round_trip() {
        for rot in 0..4u8 {
            let g = geom(rot);
            for &(x, y) in &[
                (100.0, 200.0),
                (712.0, 992.0),
                (172.0, 900.0),
                (400.0, 500.0),
            ] {
                let (dx, dy) = g.pdf_to_display(x, y);
                assert!(
                    dx >= -1e-9 && dx <= g.width + 1e-9 && dy >= -1e-9 && dy <= g.height + 1e-9,
                    "rot {rot}"
                );
                let (px, py) = g.display_to_pdf(dx, dy);
                assert!((px - x).abs() < 1e-9 && (py - y).abs() < 1e-9);
            }
        }
        // rot 0: top-left of crop box is display origin
        assert_eq!(geom(0).pdf_to_display(100.0, 992.0), (0.0, 0.0));
        // rot 90 (clockwise): bottom-left becomes top-left
        assert_eq!(geom(1).pdf_to_display(100.0, 200.0), (0.0, 0.0));
        // rot 180: top-right → bottom-left … bottom-right becomes top-left
        assert_eq!(geom(2).pdf_to_display(712.0, 200.0), (0.0, 0.0));
        // rot 270: top-right becomes top-left
        assert_eq!(geom(3).pdf_to_display(712.0, 992.0), (0.0, 0.0));
    }
}
