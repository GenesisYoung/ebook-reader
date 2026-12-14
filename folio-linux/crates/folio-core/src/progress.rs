//! Reading progress percentage (spec 2.2).

/// `fraction = (page_index + offset_in_page) / page_count`; last page displayed → 1.0.
pub fn fraction(
    page_index: usize,
    offset_in_page: f64,
    page_count: usize,
    last_page_visible: bool,
) -> f64 {
    if page_count == 0 {
        return 0.0;
    }
    if last_page_visible {
        return 1.0;
    }
    let off = offset_in_page.clamp(0.0, 0.999_999);
    ((page_index as f64 + off) / page_count as f64).clamp(0.0, 1.0)
}

pub fn percent(fraction: f64) -> u32 {
    (fraction * 100.0).round() as u32
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProgressLabel {
    Unread,
    Finished,
    Percent(u32),
}

/// Card label: never opened → Unread; ≥ 99.5% → Finished; else `N%`.
pub fn label(fraction: Option<f64>) -> ProgressLabel {
    match fraction {
        None => ProgressLabel::Unread,
        Some(f) if f >= 0.995 => ProgressLabel::Finished,
        Some(f) => ProgressLabel::Percent(percent(f)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fractions() {
        assert_eq!(fraction(0, 0.0, 10, false), 0.0);
        assert!((fraction(3, 0.5, 10, false) - 0.35).abs() < 1e-12);
        assert_eq!(fraction(9, 0.0, 10, true), 1.0);
        assert_eq!(percent(0.374), 37);
        assert_eq!(percent(0.375), 38);
        assert_eq!(label(None), ProgressLabel::Unread);
        assert_eq!(label(Some(0.995)), ProgressLabel::Finished);
        assert_eq!(label(Some(0.37)), ProgressLabel::Percent(37));
    }
}
