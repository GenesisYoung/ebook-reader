//! Input handling: keys, scroll/zoom gestures, selection, links, resize.

use super::{Reader, Selection};
use folio_core::models::{LayoutMode, ZoomMode};
use folio_render::LinkTarget;
use gtk::prelude::*;
use std::rc::Rc;

pub fn install(r: &Rc<Reader>) {
    // Scroll position changes → visible pages / progress.
    let w = Rc::downgrade(r);
    r.scroller.vadjustment().connect_value_changed(move |_| {
        if let Some(r) = w.upgrade() {
            r.after_viewport_change();
        }
    });
    let w = Rc::downgrade(r);
    r.scroller.hadjustment().connect_value_changed(move |_| {
        if let Some(r) = w.upgrade() {
            r.request_visible();
            r.canvas.queue_draw();
        }
    });
    // Resize: fit modes recompute; keep position (spec 2.3.2).
    let w = Rc::downgrade(r);
    let last = std::cell::Cell::new((0, 0));
    r.canvas.add_tick_callback(move |_, _| {
        let Some(r) = w.upgrade() else {
            return glib::ControlFlow::Break;
        };
        let sz = (r.scroller.width(), r.scroller.height());
        if sz != last.get() && sz.0 > 1 {
            last.set(sz);
            if r.is_open() {
                let pos = r.position();
                r.relayout();
                r.restore_position(pos);
            }
        }
        glib::ControlFlow::Continue
    });
    // HiDPI scale changes → re-render at new resolution (spec 5.5).
    let w = Rc::downgrade(r);
    r.canvas.connect_scale_factor_notify(move |_| {
        if let Some(r) = w.upgrade() {
            r.request_visible();
        }
    });

    // Reading keys (unmodified) on the canvas; not active while an entry has focus (spec 2.8 conflict rule).
    let keys = gtk::EventControllerKey::new();
    let w = Rc::downgrade(r);
    keys.connect_key_pressed(move |_, key, _, mods| {
        let Some(r) = w.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if !r.is_open()
            || mods
                .intersects(gtk::gdk::ModifierType::CONTROL_MASK | gtk::gdk::ModifierType::ALT_MASK)
        {
            return glib::Propagation::Proceed;
        }
        let shift = mods.contains(gtk::gdk::ModifierType::SHIFT_MASK);
        let mode = r
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        use gtk::gdk::Key;
        match key {
            Key::Right => r.next_page(1),
            Key::Left => r.next_page(-1),
            Key::Down if mode == LayoutMode::Continuous => r.scroll_by(40.0),
            Key::Up if mode == LayoutMode::Continuous => r.scroll_by(-40.0),
            Key::Down => r.next_page(1),
            Key::Up => r.next_page(-1),
            Key::space if shift => r.next_screen(-1),
            Key::space | Key::Page_Down => r.next_screen(1),
            Key::Page_Up => r.next_screen(-1),
            Key::Home => r.first_last(false),
            Key::End => r.first_last(true),
            _ if r.annot_key(key) => {}
            _ => return glib::Propagation::Proceed,
        }
        glib::Propagation::Stop
    });
    r.canvas.add_controller(keys);

    // The annotation popover takes keyboard focus; keep 1–5 / Delete working there.
    let pkeys = gtk::EventControllerKey::new();
    pkeys.set_propagation_phase(gtk::PropagationPhase::Capture);
    let w = Rc::downgrade(r);
    pkeys.connect_key_pressed(move |_, key, _, mods| {
        let Some(r) = w.upgrade() else {
            return glib::Propagation::Proceed;
        };
        use gtk::gdk::ModifierType as M;
        // App accels are not delivered while the popover holds focus.
        if mods & (M::CONTROL_MASK | M::SHIFT_MASK | M::ALT_MASK) == M::CONTROL_MASK | M::SHIFT_MASK
        {
            let action = match key.to_lower() {
                gtk::gdk::Key::h => "win.highlight",
                gtk::gdk::Key::n => "win.add-note",
                _ => return glib::Propagation::Proceed,
            };
            let _ = r.canvas.activate_action(action, None);
            return glib::Propagation::Stop;
        }
        if mods.intersects(M::CONTROL_MASK | M::ALT_MASK | M::SHIFT_MASK) || !r.annot_key(key) {
            return glib::Propagation::Proceed;
        }
        glib::Propagation::Stop
    });
    r.annot_popover.add_controller(pkeys);

    // Note preview on hover (spec 2.7). Canvas coords are document coords.
    r.canvas.set_has_tooltip(true);
    let w = Rc::downgrade(r);
    r.canvas.connect_query_tooltip(move |_, x, y, kb, tip| {
        if kb {
            return false;
        }
        let Some(r) = w.upgrade() else { return false };
        match r.note_tooltip(x as f64, y as f64) {
            Some(t) => {
                tip.set_text(Some(&t));
                true
            }
            None => false,
        }
    });

    // Scroll: Ctrl+wheel zoom at pointer; paginated over-scroll page turn; horizontal swipe.
    let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::BOTH_AXES);
    scroll.set_propagation_phase(gtk::PropagationPhase::Capture);
    let w = Rc::downgrade(r);
    let pointer = Rc::new(std::cell::Cell::new((0.0, 0.0)));
    let p2 = pointer.clone();
    scroll.connect_scroll(move |c, dx, dy| {
        let Some(r) = w.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if !r.is_open() {
            return glib::Propagation::Proceed;
        }
        if c.current_event_state()
            .contains(gtk::gdk::ModifierType::CONTROL_MASK)
        {
            let s = r.state.borrow().layout.scale;
            let unit = if c.unit() == gtk::gdk::ScrollUnit::Surface {
                0.01
            } else {
                1.0
            };
            let ns = s * 1.1f64.powf(-dy * unit);
            r.set_zoom(ZoomMode::Custom, Some(ns), Some(p2.get()));
            return glib::Propagation::Stop;
        }
        let mode = r
            .state
            .borrow()
            .view
            .as_ref()
            .map(|v| v.layout_mode)
            .unwrap_or_default();
        if mode == LayoutMode::Continuous {
            return glib::Propagation::Proceed;
        }
        let unit = if c.unit() == gtk::gdk::ScrollUnit::Surface {
            1.0
        } else {
            40.0
        };
        // Horizontal swipe turns pages (P1): accumulate.
        if dx.abs() > dy.abs() {
            let mut st = r.state.borrow_mut();
            st.hswipe += dx * unit;
            let turn = if st.hswipe > 120.0 {
                1
            } else if st.hswipe < -120.0 {
                -1
            } else {
                0
            };
            if turn != 0 {
                st.hswipe = 0.0;
                drop(st);
                r.next_page(turn);
            }
            return glib::Propagation::Stop;
        }
        let va = r.scroller.vadjustment();
        let at_bottom = va.value() >= va.upper() - va.page_size() - 0.5;
        let at_top = va.value() <= 0.5;
        let page_h = r
            .state
            .borrow()
            .layout
            .rects
            .iter()
            .flatten()
            .map(|x| x.h)
            .fold(0.0, f64::max);
        if (dy > 0.0 && at_bottom) || (dy < 0.0 && at_top) {
            let mut st = r.state.borrow_mut();
            st.overscroll += dy * unit;
            let thr = 0.15 * page_h.max(100.0);
            let turn = if st.overscroll >= thr {
                1
            } else if st.overscroll <= -thr {
                -1
            } else {
                0
            };
            if turn != 0 {
                st.overscroll = 0.0;
                drop(st);
                r.next_page(turn);
            }
            return glib::Propagation::Stop;
        }
        r.state.borrow_mut().overscroll = 0.0;
        glib::Propagation::Proceed
    });
    r.scroller.add_controller(scroll);

    let motion = gtk::EventControllerMotion::new();
    let w = Rc::downgrade(r);
    motion.connect_motion(move |_, x, y| {
        pointer.set((x, y));
        let Some(r) = w.upgrade() else { return };
        r.hover(x, y);
        r.maybe_reveal_bars(y);
    });
    r.scroller.add_controller(motion);

    // Pinch zoom anchored at the gesture center.
    let zoom = gtk::GestureZoom::new();
    let w = Rc::downgrade(r);
    zoom.connect_begin(move |_, _| {
        if let Some(r) = w.upgrade() {
            let s = r.state.borrow().layout.scale;
            r.state.borrow_mut().zoom_base = Some(s);
        }
    });
    let w = Rc::downgrade(r);
    zoom.connect_scale_changed(move |g, scale| {
        let Some(r) = w.upgrade() else { return };
        let Some(base) = r.state.borrow().zoom_base else {
            return;
        };
        let anchor = g.bounding_box_center();
        r.set_zoom(ZoomMode::Custom, Some(base * scale), anchor);
    });
    r.scroller.add_controller(zoom);

    // Text selection by drag; click on links.
    let drag = gtk::GestureDrag::new();
    drag.set_button(gtk::gdk::BUTTON_PRIMARY);
    let w = Rc::downgrade(r);
    drag.connect_drag_begin(move |_, x, y| {
        let Some(r) = w.upgrade() else { return };
        r.canvas.grab_focus();
        if r.n_press.get() >= 2 {
            return; // double/triple click: handled by the click gesture
        }
        r.selection_begin(x, y);
    });
    let w = Rc::downgrade(r);
    drag.connect_drag_update(move |g, dx, dy| {
        let Some(r) = w.upgrade() else { return };
        if r.n_press.get() >= 2 {
            return;
        }
        if let Some((x, y)) = g.start_point() {
            r.selection_update(x + dx, y + dy);
        }
    });
    let w = Rc::downgrade(r);
    drag.connect_drag_end(move |g, dx, dy| {
        let Some(r) = w.upgrade() else { return };
        if r.n_press.replace(1) >= 2 {
            return;
        }
        if dx.abs() < 3.0 && dy.abs() < 3.0 {
            if let Some((x, y)) = g.start_point() {
                r.state.borrow_mut().selection = None;
                r.click(x, y);
                r.canvas.queue_draw();
            }
        } else if let Some((x, y)) = g.start_point() {
            // Text selected → floating highlight menu (spec 2.7).
            let has = r
                .state
                .borrow()
                .selection
                .as_ref()
                .is_some_and(|s| s.range.is_some());
            if !has && r.state.borrow().selection.is_some() {
                // Page text still loading: show the menu once it arrives.
                r.sel_menu_pending.set(true);
            }
            if has {
                let head = r
                    .state
                    .borrow()
                    .selection
                    .as_ref()
                    .map(|s| s.head)
                    .unwrap_or((x + dx, y + dy));
                r.show_selection_menu(head.0, head.1);
            }
        }
    });
    r.canvas.add_controller(drag);

    // Double-click selects a word, triple-click a line (spec 2.8, P1). Runs in
    // the capture phase so the drag gesture above sees the press count.
    let multi = gtk::GestureClick::builder()
        .button(gtk::gdk::BUTTON_PRIMARY)
        .propagation_phase(gtk::PropagationPhase::Capture)
        .build();
    let w = Rc::downgrade(r);
    multi.connect_pressed(move |_, n, x, y| {
        let Some(r) = w.upgrade() else { return };
        r.n_press.set(n);
        if n >= 2 {
            r.select_unit_at(x, y, n >= 3);
        }
    });
    r.canvas.add_controller(multi);

    // Mouse back/forward side buttons → history (P1).
    let side = gtk::GestureClick::new();
    side.set_button(0);
    let w = Rc::downgrade(r);
    side.connect_pressed(move |g, _, _, _| {
        let Some(r) = w.upgrade() else { return };
        match g.current_button() {
            8 => r.history_nav(false),
            9 => r.history_nav(true),
            _ => {}
        }
    });
    r.scroller.add_controller(side);
}

impl Reader {
    /// Canvas coordinates are document coordinates (canvas is the scrolled child).
    fn selection_begin(&self, x: f64, y: f64) {
        self.sel_menu_pending.set(false);
        let page = self.state.borrow().layout.page_at(x, y);
        let Some(page) = page else {
            self.state.borrow_mut().selection = None;
            return;
        };
        self.ensure_text(page);
        self.state.borrow_mut().selection = Some(Selection {
            page,
            anchor: (x, y),
            head: (x, y),
            range: None,
            fixed: false,
        });
    }

    fn selection_update(&self, x: f64, y: f64) {
        {
            let mut st = self.state.borrow_mut();
            let Some(page) = st.selection.as_ref().map(|s| s.page) else {
                return;
            };
            // Truncate to the starting page (spec 2.7: no cross-page selection in v1).
            let r = st.layout.rects[page];
            let (mut x, mut y) = (x, y);
            if let Some(r) = r {
                x = x.clamp(r.x, r.x + r.w - 0.01);
                y = y.clamp(r.y, r.y + r.h - 0.01);
            }
            st.selection.as_mut().unwrap().head = (x, y);
        }
        self.recompute_selection();
    }

    pub fn selection_text_arrived(self: &Rc<Self>, page: usize) {
        if self
            .state
            .borrow()
            .selection
            .as_ref()
            .is_some_and(|s| s.page == page)
        {
            self.recompute_selection();
            let ready = self
                .state
                .borrow()
                .selection
                .as_ref()
                .and_then(|s| s.range.map(|_| s.head));
            if self.sel_menu_pending.get() {
                if let Some(head) = ready {
                    self.sel_menu_pending.set(false);
                    self.show_selection_menu(head.0, head.1);
                }
            }
        }
        self.canvas.queue_draw();
    }

    fn recompute_selection(&self) {
        let mut st = self.state.borrow_mut();
        let Some(sel) = st.selection.clone() else {
            return;
        };
        if sel.fixed {
            return;
        }
        let Some(text) = st.texts.get(&sel.page).cloned() else {
            return;
        };
        if text.chars.is_empty() {
            return; // scanned page: no selection (spec 2.9)
        }
        let a = self
            .doc_to_pdf(&st, sel.page, sel.anchor.0, sel.anchor.1)
            .map(|p| nearest_char(&text.chars, p));
        let b = self
            .doc_to_pdf(&st, sel.page, sel.head.0, sel.head.1)
            .map(|p| nearest_char(&text.chars, p));
        if let (Some(a), Some(b)) = (a, b) {
            st.selection.as_mut().unwrap().range = Some((a.min(b), a.max(b)));
        }
        drop(st);
        self.canvas.queue_draw();
    }

    /// Select the word (or with `line`, the visual line) under a point.
    fn select_unit_at(self: &Rc<Self>, x: f64, y: f64, line: bool) {
        let page = self.state.borrow().layout.page_at(x, y);
        let Some(page) = page else { return };
        self.ensure_text(page);
        let range = {
            let st = self.state.borrow();
            let Some(text) = st.texts.get(&page) else {
                return; // text not loaded yet: ignore this multi-click
            };
            if text.chars.is_empty() {
                return; // scanned page (spec 2.9)
            }
            let Some(p) = self.doc_to_pdf(&st, page, x, y) else {
                return;
            };
            let i = nearest_char(&text.chars, p);
            if line {
                folio_core::quads::line_range(&text.chars, i)
            } else {
                folio_core::quads::word_range(&text.chars, i)
            }
        };
        self.state.borrow_mut().selection = Some(Selection {
            page,
            anchor: (x, y),
            head: (x, y),
            range: Some(range),
            fixed: true,
        });
        self.canvas.queue_draw();
        self.show_selection_menu(x, y);
    }

    pub fn selected_text(&self) -> Option<String> {
        let st = self.state.borrow();
        let sel = st.selection.as_ref()?;
        let (a, b) = sel.range?;
        let t = st.texts.get(&sel.page)?;
        Some(folio_core::quads::copy_text(&t.chars[a..=b]))
    }

    fn link_at(&self, x: f64, y: f64) -> Option<LinkTarget> {
        let st = self.state.borrow();
        let p = st.layout.page_at(x, y)?;
        let (px, py) = self.doc_to_pdf(&st, p, x, y)?;
        let links = st.links.get(&p)?;
        links
            .iter()
            .find(|l| {
                px >= l.rect.left && px <= l.rect.right && py >= l.rect.bottom && py <= l.rect.top
            })
            .map(|l| l.target.clone())
    }

    fn hover(&self, vx: f64, vy: f64) {
        let vr = self.view_rect();
        let (x, y) = (vr.x + vx, vr.y + vy);
        let page = self.state.borrow().layout.page_at(x, y);
        if let Some(p) = page {
            self.ensure_text(p);
        }
        let cursor = if self.link_at(x, y).is_some() {
            "pointer"
        } else if page.is_some() {
            "text"
        } else {
            "default"
        };
        self.canvas.set_cursor_from_name(Some(cursor));
    }

    fn click(self: &Rc<Self>, x: f64, y: f64) {
        if let Some(id) = self.highlight_at(x, y) {
            self.show_highlight_menu(&id, x, y);
            return;
        }
        if self.state.borrow_mut().annots.active.take().is_some() {
            self.canvas.queue_draw();
        }
        match self.link_at(x, y) {
            Some(LinkTarget::Page { page, y }) => self.go_to(page, y, true),
            Some(LinkTarget::Uri(u)) => {
                gtk::UriLauncher::new(&u).launch(
                    Some(&self.ctx().window),
                    gio::Cancellable::NONE,
                    |_| {},
                );
            }
            None => {}
        }
    }

    /// Full screen / focus mode: reveal toolbars when the pointer is near the top (spec 2.3.4).
    fn maybe_reveal_bars(&self, y: f64) {
        let ctx = self.ctx();
        let hidden_mode = ctx.window.is_fullscreen() || self.focus_mode.get();
        if !hidden_mode {
            return;
        }
        if y <= 4.0 {
            self.widget.set_reveal_top_bars(true);
            if let Some(id) = self.reveal_timeout.take() {
                id.remove();
            }
        } else if self.widget.reveals_top_bars()
            && y > 80.0
            && self.reveal_timeout.borrow().is_none()
        {
            let w = ctx.reader.borrow().as_ref().map(Rc::downgrade);
            let id =
                glib::timeout_add_local_once(std::time::Duration::from_millis(800), move || {
                    if let Some(r) = w.and_then(|w| w.upgrade()) {
                        r.reveal_timeout.take();
                        let ctx = r.ctx();
                        if ctx.window.is_fullscreen() || r.focus_mode.get() {
                            r.widget.set_reveal_top_bars(false);
                        }
                    }
                });
            *self.reveal_timeout.borrow_mut() = Some(id);
        }
    }

    pub fn set_fullscreen(&self, on: bool) {
        let ctx = self.ctx();
        if on {
            ctx.window.fullscreen();
        } else {
            ctx.window.unfullscreen();
        }
        self.widget
            .set_reveal_top_bars(!on && !self.focus_mode.get());
    }

    pub fn set_focus_mode(&self, on: bool) {
        self.focus_mode.set(on);
        let full = self.ctx().window.is_fullscreen();
        self.widget.set_reveal_top_bars(!on && !full);
        if on {
            self.split.set_show_sidebar(false);
        }
    }

    /// Escape: selection → search → full screen / focus (spec 2.8.3).
    /// 1–5 with a selection → highlight in that color (spec 2.8.4);
    /// Delete with an active highlight → delete it. Returns whether handled.
    pub fn annot_key(self: &Rc<Self>, key: gtk::gdk::Key) -> bool {
        use gtk::gdk::Key;
        match key {
            Key::_1
            | Key::_2
            | Key::_3
            | Key::_4
            | Key::_5
            | Key::KP_1
            | Key::KP_2
            | Key::KP_3
            | Key::KP_4
            | Key::KP_5 => {
                let has_sel = self
                    .state
                    .borrow()
                    .selection
                    .as_ref()
                    .is_some_and(|s| s.range.is_some());
                let active = self.state.borrow().annots.active.clone();
                let n = key.to_unicode().and_then(|c| c.to_digit(10)).unwrap_or(1) as usize;
                let c = folio_core::models::HighlightColor::ALL[n.clamp(1, 5) - 1];
                if has_sel {
                    self.highlight_selection(Some(c), None);
                } else if let Some(id) = active {
                    self.set_highlight_color(&id, c);
                } else {
                    return false;
                }
                true
            }
            Key::Delete | Key::KP_Delete => {
                let Some(id) = self.state.borrow().annots.active.clone() else {
                    return false;
                };
                self.delete_highlight(&id);
                true
            }
            _ => false,
        }
    }

    pub fn escape(&self) {
        if self.state.borrow_mut().annots.active.take().is_some() {
            self.annot_popover.popdown();
            self.canvas.queue_draw();
        } else if self.state.borrow().selection.is_some() {
            self.state.borrow_mut().selection = None;
            self.canvas.queue_draw();
        } else if self.search_bar.is_search_mode() {
            self.search_bar.set_search_mode(false);
            self.canvas.grab_focus();
        } else if self.focus_mode.get() {
            self.set_focus_mode(false);
        } else if self.ctx().window.is_fullscreen() {
            self.set_fullscreen(false);
        }
    }
}

/// Character nearest to a PDF point (character-level hit testing, spec 2.9).
pub fn nearest_char(chars: &[folio_core::quads::CharBox], (x, y): (f64, f64)) -> usize {
    let mut best = (f64::MAX, 0usize);
    for (i, c) in chars.iter().enumerate() {
        if !c.has_area() {
            continue;
        }
        let dx = if x < c.left {
            c.left - x
        } else if x > c.right {
            x - c.right
        } else {
            0.0
        };
        let dy = if y < c.bottom {
            c.bottom - y
        } else if y > c.top {
            y - c.top
        } else {
            0.0
        };
        // Vertical distance dominates so the pointer picks the right line.
        let d = dx + dy * 4.0;
        if d < best.0 {
            best = (d, i);
        }
    }
    best.1
}
