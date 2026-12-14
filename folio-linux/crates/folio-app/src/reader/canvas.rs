//! PageCanvas: custom widget that only draws textures (spec 5.5). It is sized
//! to the full document layout and placed in a ScrolledWindow (via Viewport);
//! drawing is delegated to a callback that culls to the visible area.

use gtk::prelude::*;
use gtk::subclass::prelude::*;
use std::cell::{Cell, RefCell};

type DrawFn = Box<dyn Fn(&gtk::Snapshot)>;

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct PageCanvas {
        pub size: Cell<(i32, i32)>,
        pub draw: RefCell<Option<DrawFn>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for PageCanvas {
        const NAME: &'static str = "FolioPageCanvas";
        type Type = super::PageCanvas;
        type ParentType = gtk::Widget;
        fn class_init(klass: &mut Self::Class) {
            klass.set_accessible_role(gtk::AccessibleRole::Document);
        }
    }

    impl ObjectImpl for PageCanvas {
        fn constructed(&self) {
            self.parent_constructed();
            self.obj().set_focusable(true);
            self.obj().set_overflow(gtk::Overflow::Hidden);
        }
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for PageCanvas {
        fn measure(&self, orientation: gtk::Orientation, _for_size: i32) -> (i32, i32, i32, i32) {
            let (w, h) = self.size.get();
            let v = if orientation == gtk::Orientation::Horizontal {
                w
            } else {
                h
            };
            (v, v, -1, -1)
        }
        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            self.parent_size_allocate(width, height, baseline);
            // Popovers parented to a custom widget must be presented by it.
            let mut c = self.obj().first_child();
            while let Some(ch) = c {
                if let Some(p) = ch.downcast_ref::<gtk::Popover>() {
                    p.present();
                }
                c = ch.next_sibling();
            }
        }
        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            if let Some(f) = self.draw.borrow().as_ref() {
                f(snapshot);
            }
        }
    }
}

glib::wrapper! {
    pub struct PageCanvas(ObjectSubclass<imp::PageCanvas>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Default for PageCanvas {
    fn default() -> Self {
        glib::Object::new()
    }
}

impl PageCanvas {
    pub fn set_doc_size(&self, w: f64, h: f64) {
        let s = (w.ceil() as i32, h.ceil() as i32);
        if self.imp().size.replace(s) != s {
            self.queue_resize();
        }
    }
    pub fn set_draw_func(&self, f: impl Fn(&gtk::Snapshot) + 'static) {
        *self.imp().draw.borrow_mut() = Some(Box::new(f));
    }
}
