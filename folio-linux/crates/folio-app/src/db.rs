//! Database thread (spec 5.4 rule 9): owns the rusqlite connection; the main
//! thread sends closures and awaits results over async channels.

use folio_core::db::Library;
use std::sync::mpsc;

type Task = Box<dyn FnOnce(&mut Library) + Send>;

#[derive(Clone)]
pub struct Db {
    tx: mpsc::Sender<Task>,
    pub read_only: bool,
    pub migration_error: Option<String>,
}

impl Db {
    pub fn open() -> anyhow::Result<Self> {
        let dir = crate::paths::data_dir();
        let lib = Library::open_dir(&dir)?;
        let read_only = lib.read_only;
        let migration_error = lib.migration_error.clone();
        let (tx, rx) = mpsc::channel::<Task>();
        std::thread::Builder::new()
            .name("folio-db".into())
            .spawn(move || {
                let mut lib = lib;
                while let Ok(t) = rx.recv() {
                    t(&mut lib);
                }
            })?;
        Ok(Db {
            tx,
            read_only,
            migration_error,
        })
    }

    /// Run a closure on the DB thread and await its result.
    pub async fn call<R: Send + 'static>(
        &self,
        f: impl FnOnce(&mut Library) -> R + Send + 'static,
    ) -> R {
        let (tx, rx) = async_channel::bounded(1);
        let _ = self.tx.send(Box::new(move |lib| {
            let _ = tx.send_blocking(f(lib));
        }));
        rx.recv().await.expect("db thread gone")
    }

    /// Fire-and-forget write (errors logged).
    pub fn exec<E: std::fmt::Display>(
        &self,
        f: impl FnOnce(&mut Library) -> Result<(), E> + Send + 'static,
    ) {
        if self.read_only {
            return;
        }
        let _ = self.tx.send(Box::new(move |lib| {
            if let Err(e) = f(lib) {
                tracing::error!("db write failed: {e}");
            }
        }));
    }

    /// Run synchronously (used at shutdown to flush progress).
    pub fn exec_blocking(&self, f: impl FnOnce(&mut Library) + Send + 'static) {
        let (tx, rx) = mpsc::channel();
        let _ = self.tx.send(Box::new(move |lib| {
            f(lib);
            let _ = tx.send(());
        }));
        let _ = rx.recv_timeout(std::time::Duration::from_secs(3));
    }
}
