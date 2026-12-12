//! Back/forward navigation history (spec 2.5). In memory, per book.

pub const MAX_DEPTH: usize = 100;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Position {
    pub page_index: usize,
    pub offset_in_page: f64,
}

#[derive(Debug, Default)]
pub struct History {
    back: Vec<Position>,
    forward: Vec<Position>,
}

impl History {
    pub fn new() -> Self {
        Self::default()
    }
    /// Record a jump: push the pre-jump position, clear forward.
    pub fn push_jump(&mut self, before: Position) {
        self.back.push(before);
        if self.back.len() > MAX_DEPTH {
            self.back.remove(0);
        }
        self.forward.clear();
    }
    /// Go back; `current` goes onto the forward stack.
    pub fn back(&mut self, current: Position) -> Option<Position> {
        let p = self.back.pop()?;
        self.forward.push(current);
        if self.forward.len() > MAX_DEPTH {
            self.forward.remove(0);
        }
        Some(p)
    }
    pub fn forward(&mut self, current: Position) -> Option<Position> {
        let p = self.forward.pop()?;
        self.back.push(current);
        if self.back.len() > MAX_DEPTH {
            self.back.remove(0);
        }
        Some(p)
    }
    pub fn can_back(&self) -> bool {
        !self.back.is_empty()
    }
    pub fn can_forward(&self) -> bool {
        !self.forward.is_empty()
    }
    pub fn clear(&mut self) {
        self.back.clear();
        self.forward.clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn p(i: usize) -> Position {
        Position {
            page_index: i,
            offset_in_page: 0.0,
        }
    }
    #[test]
    fn rules() {
        let mut h = History::new();
        assert!(h.back(p(0)).is_none());
        h.push_jump(p(1));
        h.push_jump(p(5));
        assert_eq!(h.back(p(9)), Some(p(5)));
        assert_eq!(h.back(p(5)), Some(p(1)));
        assert!(h.can_forward());
        assert_eq!(h.forward(p(1)), Some(p(5)));
        // a new jump clears forward
        h.push_jump(p(5));
        assert!(!h.can_forward());
        for i in 0..150 {
            h.push_jump(p(i));
        }
        let mut n = 0;
        while h.back(p(0)).is_some() {
            n += 1;
        }
        assert_eq!(n, MAX_DEPTH);
    }
}
