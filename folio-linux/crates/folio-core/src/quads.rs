//! Highlight quad generation (spec 3.4).
//!
//! Character boxes are in PDF page user space (points, bottom-left origin,
//! y up, before /Rotate, MediaBox origin not subtracted).

use crate::models::Quad;
use crate::round3;
use crate::text;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct CharBox {
    pub ch: char,
    pub left: f64,
    pub bottom: f64,
    pub right: f64,
    pub top: f64,
}

impl CharBox {
    pub fn has_area(&self) -> bool {
        self.right > self.left && self.top > self.bottom
    }
    fn center_y(&self) -> f64 {
        (self.top + self.bottom) / 2.0
    }
    fn height(&self) -> f64 {
        self.top - self.bottom
    }
}

/// One visual line of a selection: union box + its text.
#[derive(Debug, Clone, PartialEq)]
pub struct Line {
    pub left: f64,
    pub bottom: f64,
    pub right: f64,
    pub top: f64,
    pub text: String,
}

/// Group characters into lines (rule 2): adjacent characters whose vertical
/// centers differ by < 50% of the character height (larger of the two) share
/// a line. Characters without area (generated spaces/newlines) contribute text
/// only; CR/LF are dropped (line joining is done by `selected_text`).
pub fn group_lines(chars: &[CharBox]) -> Vec<Line> {
    let mut lines: Vec<Line> = Vec::new();
    let mut prev: Option<CharBox> = None;
    for c in chars {
        if !c.has_area() {
            if c.ch != '\r' && c.ch != '\n' {
                if let Some(l) = lines.last_mut() {
                    l.text.push(c.ch);
                }
            }
            continue;
        }
        let same = prev.is_some_and(|p| {
            (p.center_y() - c.center_y()).abs() < 0.5 * p.height().max(c.height())
        });
        if same {
            let l = lines.last_mut().unwrap();
            l.left = l.left.min(c.left);
            l.right = l.right.max(c.right);
            l.bottom = l.bottom.min(c.bottom);
            l.top = l.top.max(c.top);
            l.text.push(c.ch);
        } else {
            lines.push(Line {
                left: c.left,
                bottom: c.bottom,
                right: c.right,
                top: c.top,
                text: c.ch.to_string(),
            });
        }
        prev = Some(*c);
    }
    lines
}

/// Character range of the word around `i` (spec 2.8: double-click selects a
/// word). Letters, digits, `_`, `'` and `’` form words; a CJK ideograph or
/// kana is a word by itself (no dictionary segmentation); anything else
/// selects just that character.
pub fn word_range(chars: &[CharBox], i: usize) -> (usize, usize) {
    if i >= chars.len() {
        return (i, i);
    }
    let wordy =
        |c: char| !text::is_cjk(c) && (c.is_alphanumeric() || c == '_' || c == '\'' || c == '’');
    if !wordy(chars[i].ch) {
        return (i, i);
    }
    let mut a = i;
    while a > 0 && wordy(chars[a - 1].ch) && chars[a - 1].has_area() {
        a -= 1;
    }
    let mut b = i;
    while b + 1 < chars.len() && wordy(chars[b + 1].ch) && chars[b + 1].has_area() {
        b += 1;
    }
    (a, b)
}

/// Character range of the visual line containing `i` (triple-click), using
/// the same rule as [`group_lines`]; generated characters without area at
/// the ends are excluded.
pub fn line_range(chars: &[CharBox], i: usize) -> (usize, usize) {
    if i >= chars.len() {
        return (i, i);
    }
    let Some(anchor) = (0..=i)
        .rev()
        .chain(i + 1..chars.len())
        .find(|&k| chars[k].has_area())
    else {
        return (i, i);
    };
    let same = |p: &CharBox, c: &CharBox| {
        (p.center_y() - c.center_y()).abs() < 0.5 * p.height().max(c.height())
    };
    let (mut a, mut b) = (anchor, anchor);
    let mut prev = chars[anchor];
    for k in (0..anchor).rev() {
        if !chars[k].has_area() {
            if matches!(chars[k].ch, '\n' | '\r') {
                break;
            }
            continue;
        }
        if !same(&prev, &chars[k]) {
            break;
        }
        prev = chars[k];
        a = k;
    }
    prev = chars[anchor];
    for (k, c) in chars.iter().enumerate().skip(anchor + 1) {
        if !c.has_area() {
            if matches!(c.ch, '\n' | '\r') {
                break;
            }
            continue;
        }
        if !same(&prev, c) {
            break;
        }
        prev = *c;
        b = k;
    }
    (a, b)
}

/// Quad for a line: [x1,y1 TL, x2,y2 TR, x3,y3 BL, x4,y4 BR], rounded to 3 dp.
pub fn line_quad(l: &Line) -> Quad {
    let (x0, x1, y0, y1) = (
        round3(l.left),
        round3(l.right),
        round3(l.bottom),
        round3(l.top),
    );
    [x0, y1, x1, y1, x0, y0, x1, y0]
}

/// Quads + selected_text for a selection.
pub fn selection(chars: &[CharBox]) -> (Vec<Quad>, String) {
    let lines = group_lines(chars);
    let quads = lines.iter().map(line_quad).collect();
    let texts: Vec<&str> = lines.iter().map(|l| l.text.as_str()).collect();
    (quads, text::join_lines(&texts))
}

/// Plain text for clipboard copy (spec 2.9): lines joined with '\n'.
pub fn copy_text(chars: &[CharBox]) -> String {
    group_lines(chars)
        .iter()
        .map(|l| l.text.trim_end().to_string())
        .collect::<Vec<_>>()
        .join("\n")
}

/// Bounding rectangle (left, bottom, right, top) of a set of quads.
pub fn quads_bounds(quads: &[Quad]) -> Option<(f64, f64, f64, f64)> {
    let mut it = quads
        .iter()
        .flat_map(|q| q.as_chunks::<2>().0.iter().map(|p| (p[0], p[1])));
    let (x, y) = it.next()?;
    let mut b = (x, y, x, y);
    for (x, y) in it {
        b.0 = b.0.min(x);
        b.1 = b.1.min(y);
        b.2 = b.2.max(x);
        b.3 = b.3.max(y);
    }
    Some(b)
}

/// Top edge (max y) of the first quad; used for Markdown export ordering.
pub fn first_quad_top(quads: &[Quad]) -> f64 {
    quads
        .first()
        .map(|q| q[1].max(q[3]).max(q[5]).max(q[7]))
        .unwrap_or(0.0)
}

#[cfg(test)]
mod tests {
    use super::{line_range, word_range};

    fn chars_of(lines: &[&str]) -> Vec<CharBox> {
        let mut v = Vec::new();
        for (li, l) in lines.iter().enumerate() {
            let y = 700.0 - li as f64 * 14.0;
            for (ci, ch) in l.chars().enumerate() {
                let x = 72.0 + ci as f64 * 6.0;
                v.push(CharBox {
                    ch,
                    left: x,
                    right: x + 5.0,
                    bottom: y,
                    top: y + 10.0,
                });
            }
            if li + 1 < lines.len() {
                v.push(CharBox {
                    ch: '\n',
                    left: 0.0,
                    right: 0.0,
                    bottom: 0.0,
                    top: 0.0,
                });
            }
        }
        v
    }

    #[test]
    fn word_and_line_ranges() {
        let c = chars_of(&["The cache's line", "第二行 text"]);
        let s: String = c.iter().map(|c| c.ch).collect();
        let at = |pat: &str| s.find(pat).map(|b| s[..b].chars().count()).unwrap();
        // "cache's" from its middle
        let (a, b) = word_range(&c, at("ach"));
        assert_eq!(c[a..=b].iter().map(|c| c.ch).collect::<String>(), "cache's");
        // space selects itself; CJK ideograph is a word by itself
        assert_eq!(word_range(&c, at(" cache")), (at(" cache"), at(" cache")));
        assert_eq!(word_range(&c, at("二")), (at("二"), at("二")));
        // lines stop at the generated newline
        let (a, b) = line_range(&c, at("ach"));
        assert_eq!(
            c[a..=b].iter().map(|c| c.ch).collect::<String>(),
            "The cache's line"
        );
        let (a, b) = line_range(&c, at("text"));
        assert_eq!(
            c[a..=b].iter().map(|c| c.ch).collect::<String>(),
            "第二行 text"
        );
    }

    use super::*;

    fn word(s: &str, x: f64, y: f64, size: f64) -> Vec<CharBox> {
        s.chars()
            .enumerate()
            .map(|(i, ch)| {
                let l = x + i as f64 * size * 0.6;
                if ch == ' ' {
                    CharBox {
                        ch,
                        left: 0.0,
                        bottom: 0.0,
                        right: 0.0,
                        top: 0.0,
                    }
                } else {
                    CharBox {
                        ch,
                        left: l,
                        bottom: y,
                        right: l + size * 0.6,
                        top: y + size,
                    }
                }
            })
            .collect()
    }

    #[test]
    fn two_lines() {
        let mut c = word("Hello world", 72.0, 700.0, 12.0);
        c.push(CharBox {
            ch: '\n',
            left: 0.0,
            bottom: 0.0,
            right: 0.0,
            top: 0.0,
        });
        c.extend(word("next", 72.0, 685.5, 12.0));
        let (q, t) = selection(&c);
        assert_eq!(q.len(), 2);
        assert_eq!(t, "Hello world next");
        let q0 = q[0];
        assert_eq!((q0[0], q0[1], q0[4], q0[5]), (72.0, 712.0, 72.0, 700.0));
        assert!(q0[0] == q0[4] && q0[2] == q0[6] && q0[1] == q0[3] && q0[5] == q0[7]);
        assert!(q0[0] < q0[2] && q0[1] > q0[5]);
        assert_eq!(copy_text(&c), "Hello world\nnext");
        assert_eq!(first_quad_top(&q), 712.0);
    }

    #[test]
    fn small_baseline_shift_same_line() {
        let mut c = word("ab", 72.0, 700.0, 12.0);
        c.extend(word("x", 90.0, 703.0, 8.0)); // superscript-ish, center diff < 6
        assert_eq!(group_lines(&c).len(), 1);
    }

    #[test]
    fn rounding() {
        let c = vec![CharBox {
            ch: 'a',
            left: 1.23456,
            bottom: 2.0004,
            right: 3.9999,
            top: 4.5,
        }];
        let (q, _) = selection(&c);
        assert_eq!(q[0], [1.235, 4.5, 4.0, 4.5, 1.235, 2.0, 4.0, 2.0]);
    }
}
