//! Manual crop editor (spec 2.3.3, P1): the current page uncropped with a
//! draggable crop box; "Apply to odd / even / all pages" sets
//! `crop_mode = manual`. Box math lives in `folio_core::crop`.

use super::Reader;
use adw::prelude::*;
use folio_core::crop::{drag, hit_handle, Handle};
use folio_core::models::{CropBox, CropMode};
use folio_render::theme::PixelTheme;
use folio_render::{Job, Priority, RenderRequest};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

/// Longest side of the page preview in the editor (logical px).
const PREVIEW: f64 = 560.0;
/// Grab distance for edges/corners (logical px).
const GRAB: f64 = 10.0;

#[derive(Clone, Copy)]
enum Target {
    Odd,
    Even,
    All,
}

struct Editor {
    area: gtk::DrawingArea,
    texture: RefCell<Option<gtk::gdk::Texture>>,
    crop: Cell<CropBox>,
    drag_from: Cell<Option<(Handle, CropBox)>>,
    /// Preview size in logical px.
    size: (f64, f64),
}

impl Editor {
    fn norm(&self, x: f64, y: f64) -> (f64, f64) {
        (x / self.size.0, y / self.size.1)
    }

    fn handle_at(&self, x: f64, y: f64) -> Option<Handle> {
        let (nx, ny) = self.norm(x, y);
        hit_handle(
            self.crop.get(),
            nx,
            ny,
            (GRAB / self.size.0, GRAB / self.size.1),
        )
    }

    fn draw(&self, cr: &gtk::cairo::Context) {
        let (w, h) = self.size;
        if let Some(t) = self.texture.borrow().as_ref() {
            let sx = w / t.width() as f64;
            let sy = h / t.height() as f64;
            cr.save().ok();
            cr.scale(sx, sy);
            // Texture → cairo via a downloaded image surface.
            if let Some(surf) = texture_surface(t) {
                let _ = cr.set_source_surface(&surf, 0.0, 0.0);
                let _ = cr.paint();
            }
            cr.restore().ok();
        } else {
            cr.set_source_rgb(1.0, 1.0, 1.0);
            cr.rectangle(0.0, 0.0, w, h);
            let _ = cr.fill();
        }
        let c = self.crop.get();
        let (l, t, r, b) = (c.x * w, c.y * h, (c.x + c.w) * w, (c.y + c.h) * h);
        // Dim the cropped-away margins.
        cr.set_source_rgba(0.0, 0.0, 0.0, 0.45);
        cr.set_fill_rule(gtk::cairo::FillRule::EvenOdd);
        cr.rectangle(0.0, 0.0, w, h);
        cr.rectangle(l, t, r - l, b - t);
        let _ = cr.fill();
        cr.set_fill_rule(gtk::cairo::FillRule::Winding);
        // Box outline and handles.
        cr.set_source_rgb(0.21, 0.52, 0.89);
        cr.set_line_width(2.0);
        cr.rectangle(l, t, r - l, b - t);
        let _ = cr.stroke();
        let mx = (l + r) / 2.0;
        let my = (t + b) / 2.0;
        for (hx, hy) in [
            (l, t),
            (mx, t),
            (r, t),
            (l, my),
            (r, my),
            (l, b),
            (mx, b),
            (r, b),
        ] {
            cr.rectangle(hx - 5.0, hy - 5.0, 10.0, 10.0);
            cr.set_source_rgb(1.0, 1.0, 1.0);
            let _ = cr.fill_preserve();
            cr.set_source_rgb(0.21, 0.52, 0.89);
            cr.set_line_width(1.5);
            let _ = cr.stroke();
        }
    }
}

fn texture_surface(t: &gtk::gdk::Texture) -> Option<gtk::cairo::ImageSurface> {
    let (w, h) = (t.width(), t.height());
    let mut surf = gtk::cairo::ImageSurface::create(gtk::cairo::Format::ARgb32, w, h).ok()?;
    let stride = surf.stride() as usize;
    {
        let mut data = surf.data().ok()?;
        t.download(&mut data, stride);
    }
    Some(surf)
}

fn cursor_for(h: Option<Handle>) -> &'static str {
    match h {
        Some(Handle::Move) => "move",
        Some(Handle::N) => "n-resize",
        Some(Handle::S) => "s-resize",
        Some(Handle::E) => "e-resize",
        Some(Handle::W) => "w-resize",
        Some(Handle::NE) => "ne-resize",
        Some(Handle::NW) => "nw-resize",
        Some(Handle::SE) => "se-resize",
        Some(Handle::SW) => "sw-resize",
        None => "default",
    }
}

impl Reader {
    /// Open the manual crop editor on the current page.
    pub fn manual_crop_dialog(self: &Rc<Self>) {
        let (page, handle, (pw, ph), label, initial) = {
            let st = self.state.borrow();
            let Some(d) = &st.doc else { return };
            let page = st.current.min(d.page_count.saturating_sub(1));
            let initial = st.crop_for(page).unwrap_or(CropBox {
                x: 0.05,
                y: 0.05,
                w: 0.9,
                h: 0.9,
            });
            (page, d.handle, d.sizes[page], d.label(page), initial)
        };
        let k = PREVIEW / pw.max(ph);
        let size = ((pw * k).round(), (ph * k).round());
        let area = gtk::DrawingArea::builder()
            .content_width(size.0 as i32)
            .content_height(size.1 as i32)
            .halign(gtk::Align::Center)
            .build();
        area.update_property(&[gtk::accessible::Property::Label(
            "Page preview with crop box",
        )]);
        let ed = Rc::new(Editor {
            area: area.clone(),
            texture: RefCell::new(None),
            crop: Cell::new(initial),
            drag_from: Cell::new(None),
            size,
        });
        let e2 = ed.clone();
        area.set_draw_func(move |_, cr, _, _| e2.draw(cr));

        // Drag the box, its edges or corners.
        let g = gtk::GestureDrag::new();
        let e2 = ed.clone();
        g.connect_drag_begin(move |g, x, y| match e2.handle_at(x, y) {
            Some(h) => e2.drag_from.set(Some((h, e2.crop.get()))),
            None => {
                e2.drag_from.set(None);
                g.set_state(gtk::EventSequenceState::Denied);
            }
        });
        let e2 = ed.clone();
        g.connect_drag_update(move |_, dx, dy| {
            if let Some((h, start)) = e2.drag_from.get() {
                let (nx, ny) = e2.norm(dx, dy);
                e2.crop.set(drag(start, h, nx, ny));
                e2.area.queue_draw();
            }
        });
        let e2 = ed.clone();
        g.connect_drag_end(move |_, _, _| e2.drag_from.set(None));
        area.add_controller(g);
        let motion = gtk::EventControllerMotion::new();
        let e2 = ed.clone();
        motion.connect_motion(move |_, x, y| {
            if e2.drag_from.get().is_none() {
                e2.area
                    .set_cursor_from_name(Some(cursor_for(e2.handle_at(x, y))));
            }
        });
        area.add_controller(motion);

        // Uncropped, unthemed render of the page at preview size.
        let sf = self.surface_scale();
        let req = RenderRequest {
            page,
            width: (size.0 * sf).round() as u32,
            height: (size.1 * sf).round() as u32,
            crop: None,
            theme: PixelTheme::None,
            preserve_images: false,
            grayscale: false,
        };
        let (tx, rx) = async_channel::bounded(1);
        self.ctx()
            .render
            .submit(Job::new(Priority::Visible, move |b| {
                let _ = tx.send_blocking(b.render(handle, &req));
            }));
        let e2 = ed.clone();
        glib::spawn_future_local(async move {
            if let Ok(Ok(bmp)) = rx.recv().await {
                let bytes = glib::Bytes::from_owned(bmp.data);
                let tex: gtk::gdk::Texture = gtk::gdk::MemoryTexture::new(
                    bmp.width as i32,
                    bmp.height as i32,
                    gtk::gdk::MemoryFormat::B8g8r8a8Premultiplied,
                    &bytes,
                    bmp.stride as usize,
                )
                .upcast();
                *e2.texture.borrow_mut() = Some(tex);
                e2.area.queue_draw();
            }
        });

        let parity = if page % 2 == 0 { "odd" } else { "even" };
        let hint = gtk::Label::builder()
            .label(format!(
                "Page {label} ({parity} page). Drag the edges or corners to set the margins."
            ))
            .wrap(true)
            .css_classes(["dim-label"])
            .build();
        let mk = |l: &str| gtk::Button::builder().label(l).build();
        let reset = mk("Reset");
        let odd = mk("Odd Pages");
        let even = mk("Even Pages");
        let all = mk("All Pages");
        all.add_css_class("suggested-action");
        let apply_label = gtk::Label::builder()
            .label("Apply to:")
            .css_classes(["dim-label"])
            .build();
        let buttons = gtk::Box::builder()
            .spacing(8)
            .halign(gtk::Align::Center)
            .build();
        buttons.append(&reset);
        buttons.append(&gtk::Separator::new(gtk::Orientation::Vertical));
        buttons.append(&apply_label);
        buttons.append(&odd);
        buttons.append(&even);
        buttons.append(&all);
        let body = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(12)
            .margin_start(18)
            .margin_end(18)
            .margin_top(6)
            .margin_bottom(18)
            .build();
        body.append(&area);
        body.append(&hint);
        body.append(&buttons);
        let tv = adw::ToolbarView::new();
        tv.add_top_bar(&adw::HeaderBar::new());
        tv.set_content(Some(&body));
        let dialog = adw::Dialog::builder()
            .title("Crop Margins")
            .child(&tv)
            .build();

        let e2 = ed.clone();
        reset.connect_clicked(move |_| {
            e2.crop.set(CropBox::FULL);
            e2.area.queue_draw();
        });
        for (b, target) in [(odd, Target::Odd), (even, Target::Even), (all, Target::All)] {
            let (w, e2, d2) = (Rc::downgrade(self), ed.clone(), dialog.clone());
            b.connect_clicked(move |_| {
                if let Some(r) = w.upgrade() {
                    r.apply_manual_crop(e2.crop.get().rounded(), target);
                }
                d2.close();
            });
        }
        dialog.present(Some(&self.ctx().window));
    }

    fn apply_manual_crop(&self, b: CropBox, target: Target) {
        let b = (b != CropBox::FULL).then_some(b);
        self.modify_view(|v| {
            match target {
                Target::Odd => v.crop_odd = b,
                Target::Even => v.crop_even = b,
                Target::All => {
                    v.crop_odd = b;
                    v.crop_even = b;
                }
            }
            v.crop_mode = if v.crop_odd.is_none() && v.crop_even.is_none() {
                CropMode::None
            } else {
                CropMode::Manual
            };
        });
        self.save_progress_now();
        self.request_visible();
        self.sidebar.thumbs_refresh();
    }
}
