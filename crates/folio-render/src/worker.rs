//! The render thread: sole owner of the PDF backend (spec 5.4).
//!
//! Jobs are closures executed on the render thread with `&mut dyn PdfBackend`.
//! They carry a priority, a distance from the current page (tie-breaker), a
//! generation (for cancellation) and an optional dedup key.

use crate::backend::PdfBackend;
use std::collections::{BinaryHeap, HashMap};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Priority {
    Visible = 0,
    Prefetch = 1,
    Thumbnail = 2,
    Analysis = 3,
    Search = 4,
}

pub type JobFn = Box<dyn FnOnce(&mut dyn PdfBackend) + Send>;

pub struct Job {
    pub priority: Priority,
    pub distance: u32,
    pub generation: u64,
    /// Only the latest job per key is run (deduplication).
    pub key: Option<u64>,
    pub run: JobFn,
}

impl Job {
    pub fn new(priority: Priority, run: impl FnOnce(&mut dyn PdfBackend) + Send + 'static) -> Self {
        Job {
            priority,
            distance: 0,
            generation: 0,
            key: None,
            run: Box::new(run),
        }
    }
    pub fn distance(mut self, d: u32) -> Self {
        self.distance = d;
        self
    }
    pub fn generation(mut self, g: u64) -> Self {
        self.generation = g;
        self
    }
    pub fn key(mut self, k: u64) -> Self {
        self.key = Some(k);
        self
    }
}

struct Entry {
    priority: Priority,
    distance: u32,
    seq: u64,
    generation: u64,
    key: Option<u64>,
    run: JobFn,
}

impl PartialEq for Entry {
    fn eq(&self, o: &Self) -> bool {
        self.seq == o.seq
    }
}
impl Eq for Entry {}
impl PartialOrd for Entry {
    fn partial_cmp(&self, o: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(o))
    }
}
impl Ord for Entry {
    // BinaryHeap is a max-heap: "greater" = runs first.
    fn cmp(&self, o: &Self) -> std::cmp::Ordering {
        o.priority
            .cmp(&self.priority)
            .then(o.distance.cmp(&self.distance))
            .then(o.seq.cmp(&self.seq))
    }
}

#[derive(Default)]
struct Queue {
    heap: BinaryHeap<Entry>,
    latest: HashMap<u64, u64>,
    seq: u64,
    shutdown: bool,
}

struct Shared {
    q: Mutex<Queue>,
    cv: Condvar,
    generation: AtomicU64,
    stats: Stats,
}

#[derive(Default)]
pub struct Stats {
    pub run: AtomicU64,
    pub cancelled: AtomicU64,
    pub deduped: AtomicU64,
}

/// Handle to the render thread. Cloneable; the thread stops when the last
/// handle calls `shutdown` or is dropped via `RenderThread::drop`.
#[derive(Clone)]
pub struct RenderHandle {
    shared: Arc<Shared>,
}

pub struct RenderThread {
    handle: RenderHandle,
    join: Option<JoinHandle<()>>,
}

impl RenderHandle {
    pub fn submit(&self, job: Job) {
        let mut q = self.shared.q.lock().unwrap();
        q.seq += 1;
        let seq = q.seq;
        if let Some(k) = job.key {
            q.latest.insert(k, seq);
        }
        q.heap.push(Entry {
            priority: job.priority,
            distance: job.distance,
            seq,
            generation: job.generation,
            key: job.key,
            run: job.run,
        });
        drop(q);
        self.shared.cv.notify_one();
    }

    /// Bump the viewport generation; returns the new value.
    pub fn bump_generation(&self) -> u64 {
        self.shared.generation.fetch_add(1, Ordering::SeqCst) + 1
    }

    pub fn generation(&self) -> u64 {
        self.shared.generation.load(Ordering::SeqCst)
    }

    pub fn pending(&self) -> usize {
        self.shared.q.lock().unwrap().heap.len()
    }

    pub fn stats(&self) -> (u64, u64, u64) {
        let s = &self.shared.stats;
        (
            s.run.load(Ordering::Relaxed),
            s.cancelled.load(Ordering::Relaxed),
            s.deduped.load(Ordering::Relaxed),
        )
    }

    /// Remove queued jobs matching a predicate on (priority) — e.g. cancel a search.
    pub fn cancel_priority(&self, p: Priority) {
        let mut q = self.shared.q.lock().unwrap();
        let old = std::mem::take(&mut q.heap);
        q.heap = old.into_iter().filter(|e| e.priority != p).collect();
    }

    fn next(&self) -> Option<JobFn> {
        let mut q = self.shared.q.lock().unwrap();
        loop {
            if q.shutdown {
                return None;
            }
            while let Some(e) = q.heap.pop() {
                if let Some(k) = e.key {
                    if q.latest.get(&k) != Some(&e.seq) {
                        self.shared.stats.deduped.fetch_add(1, Ordering::Relaxed);
                        continue;
                    }
                    q.latest.remove(&k);
                }
                let current = self.shared.generation.load(Ordering::SeqCst);
                if e.priority >= Priority::Prefetch
                    && e.priority <= Priority::Thumbnail
                    && e.generation < current
                {
                    self.shared.stats.cancelled.fetch_add(1, Ordering::Relaxed);
                    continue;
                }
                return Some(e.run);
            }
            q = self.shared.cv.wait(q).unwrap();
        }
    }
}

impl RenderThread {
    /// Spawn the render thread. `factory` creates the backend *on* that thread
    /// (PDFium never crosses threads). Returns an error if the backend fails.
    pub fn spawn<F>(factory: F) -> Result<Self, String>
    where
        F: FnOnce() -> Result<Box<dyn PdfBackend>, String> + Send + 'static,
    {
        let shared = Arc::new(Shared {
            q: Mutex::new(Queue::default()),
            cv: Condvar::new(),
            generation: AtomicU64::new(0),
            stats: Stats::default(),
        });
        let handle = RenderHandle { shared };
        let h2 = handle.clone();
        let (tx, rx) = std::sync::mpsc::sync_channel::<Result<(), String>>(1);
        let join = std::thread::Builder::new()
            .name("folio-render".into())
            .spawn(move || {
                let mut backend = match factory() {
                    Ok(b) => {
                        let _ = tx.send(Ok(()));
                        b
                    }
                    Err(e) => {
                        let _ = tx.send(Err(e));
                        return;
                    }
                };
                while let Some(job) = h2.next() {
                    let r = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        job(backend.as_mut())
                    }));
                    if r.is_err() {
                        tracing::error!("render job panicked");
                    }
                    h2.shared.stats.run.fetch_add(1, Ordering::Relaxed);
                }
            })
            .map_err(|e| e.to_string())?;
        rx.recv().map_err(|e| e.to_string())??;
        Ok(RenderThread {
            handle,
            join: Some(join),
        })
    }

    pub fn handle(&self) -> RenderHandle {
        self.handle.clone()
    }
}

impl Drop for RenderThread {
    fn drop(&mut self) {
        self.handle.shared.q.lock().unwrap().shutdown = true;
        self.handle.shared.cv.notify_all();
        if let Some(j) = self.join.take() {
            let _ = j.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mock::MockBackend;
    use std::sync::mpsc;

    fn spawn() -> RenderThread {
        RenderThread::spawn(|| Ok(Box::new(MockBackend::default()) as Box<dyn PdfBackend>)).unwrap()
    }

    /// Block the worker so jobs can be queued deterministically.
    fn gate(h: &RenderHandle) -> mpsc::Sender<()> {
        let (tx, rx) = mpsc::channel::<()>();
        let (started_tx, started_rx) = mpsc::channel::<()>();
        h.submit(Job::new(Priority::Visible, move |_| {
            started_tx.send(()).unwrap();
            rx.recv().unwrap();
        }));
        started_rx.recv().unwrap();
        tx
    }

    #[test]
    fn priority_then_distance_order() {
        let t = spawn();
        let h = t.handle();
        let release = gate(&h);
        let (tx, rx) = mpsc::channel();
        for (p, d, name) in [
            (Priority::Search, 0, "search"),
            (Priority::Analysis, 0, "analysis"),
            (Priority::Prefetch, 3, "prefetch-far"),
            (Priority::Visible, 1, "visible-1"),
            (Priority::Prefetch, 1, "prefetch-near"),
            (Priority::Visible, 0, "visible-0"),
            (Priority::Thumbnail, 0, "thumb"),
        ] {
            let tx = tx.clone();
            h.submit(Job::new(p, move |_| tx.send(name).unwrap()).distance(d));
        }
        release.send(()).unwrap();
        let order: Vec<&str> = (0..7).map(|_| rx.recv().unwrap()).collect();
        assert_eq!(
            order,
            [
                "visible-0",
                "visible-1",
                "prefetch-near",
                "prefetch-far",
                "thumb",
                "analysis",
                "search"
            ]
        );
    }

    #[test]
    fn stale_prefetch_cancelled_visible_kept() {
        let t = spawn();
        let h = t.handle();
        let release = gate(&h);
        let (tx, rx) = mpsc::channel();
        let g = h.generation();
        let tx1 = tx.clone();
        h.submit(
            Job::new(Priority::Prefetch, move |_| {
                tx1.send("stale-prefetch").unwrap()
            })
            .generation(g),
        );
        let tx2 = tx.clone();
        h.submit(
            Job::new(Priority::Visible, move |_| tx2.send("old-visible").unwrap()).generation(g),
        );
        let g2 = h.bump_generation();
        let tx3 = tx.clone();
        h.submit(
            Job::new(Priority::Prefetch, move |_| {
                tx3.send("fresh-prefetch").unwrap()
            })
            .generation(g2),
        );
        release.send(()).unwrap();
        let mut got = vec![rx.recv().unwrap(), rx.recv().unwrap()];
        got.sort();
        assert_eq!(got, ["fresh-prefetch", "old-visible"]);
        assert!(rx
            .recv_timeout(std::time::Duration::from_millis(100))
            .is_err());
        assert_eq!(h.stats().1, 1);
    }

    #[test]
    fn dedup_keeps_latest_per_key() {
        let t = spawn();
        let h = t.handle();
        let release = gate(&h);
        let (tx, rx) = mpsc::channel();
        for i in 0..5 {
            let tx = tx.clone();
            h.submit(Job::new(Priority::Visible, move |_| tx.send(i).unwrap()).key(42));
        }
        release.send(()).unwrap();
        assert_eq!(rx.recv().unwrap(), 4);
        assert!(rx
            .recv_timeout(std::time::Duration::from_millis(100))
            .is_err());
        assert_eq!(h.stats().2, 4);
    }

    #[test]
    fn backend_failure_reported() {
        let r = RenderThread::spawn(|| Err("no pdfium".into()));
        assert_eq!(r.err().unwrap(), "no pdfium");
    }
}
