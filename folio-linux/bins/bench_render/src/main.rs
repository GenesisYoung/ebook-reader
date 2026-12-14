//! Rendering benchmark (spec: "open + first page render time" and "average
//! time for rendering 50 pages in a row"). Runs the real PDFium backend on
//! the calling thread exactly as the app's render thread does.
//!
//! Usage:
//!   bench_render <file.pdf> [--width PX] [--pages N] [--start I] [--runs R]
//!                [--drop-caches] [--json]
//!
//! `--width` is the output bitmap width in device pixels (default 1200,
//! a fit-width page on a 1280-px-wide window at scale 1; use 2400 for a
//! 2x display). `--drop-caches` (root only) empties the OS page cache
//! before each cold-open run so file I/O is included.

use folio_render::backend::{PdfBackend, RenderRequest};
use folio_render::pdfium_backend::PdfiumBackend;
use folio_render::theme::PixelTheme;
use std::path::PathBuf;
use std::time::Instant;

struct Args {
    file: PathBuf,
    width: u32,
    pages: usize,
    start: usize,
    runs: usize,
    drop_caches: bool,
    json: bool,
}

fn parse() -> Result<Args, String> {
    let mut it = std::env::args().skip(1);
    let mut a = Args {
        file: PathBuf::new(),
        width: 1200,
        pages: 50,
        start: 0,
        runs: 5,
        drop_caches: false,
        json: false,
    };
    let mut file = None;
    while let Some(s) = it.next() {
        let mut num = |name: &str| -> Result<usize, String> {
            it.next()
                .and_then(|v| v.parse().ok())
                .ok_or(format!("{name} needs a number"))
        };
        match s.as_str() {
            "--width" => a.width = num("--width")? as u32,
            "--pages" => a.pages = num("--pages")?,
            "--start" => a.start = num("--start")?,
            "--runs" => a.runs = num("--runs")?.max(1),
            "--drop-caches" => a.drop_caches = true,
            "--json" => a.json = true,
            "-h" | "--help" => return Err(String::new()),
            _ if file.is_none() => file = Some(PathBuf::from(s)),
            _ => return Err(format!("unexpected argument {s}")),
        }
    }
    a.file = file.ok_or("missing PDF path")?;
    Ok(a)
}

fn ms(t: Instant) -> f64 {
    t.elapsed().as_secs_f64() * 1000.0
}

#[derive(Default)]
struct Stats {
    v: Vec<f64>,
}
impl Stats {
    fn push(&mut self, x: f64) {
        self.v.push(x);
    }
    fn sorted(&self) -> Vec<f64> {
        let mut s = self.v.clone();
        s.sort_by(|a, b| a.partial_cmp(b).unwrap());
        s
    }
    fn mean(&self) -> f64 {
        self.v.iter().sum::<f64>() / self.v.len().max(1) as f64
    }
    fn pct(&self, p: f64) -> f64 {
        let s = self.sorted();
        if s.is_empty() {
            return 0.0;
        }
        // nearest-rank
        let r = ((p / 100.0) * s.len() as f64).ceil().max(1.0) as usize;
        s[r.min(s.len()) - 1]
    }
    fn max(&self) -> f64 {
        self.sorted().last().copied().unwrap_or(0.0)
    }
    fn json(&self) -> serde_json::Value {
        serde_json::json!({
            "n": self.v.len(),
            "mean_ms": r2(self.mean()),
            "p50_ms": r2(self.pct(50.0)),
            "p95_ms": r2(self.pct(95.0)),
            "max_ms": r2(self.max()),
        })
    }
    fn line(&self, name: &str) -> String {
        format!(
            "{name:<34} n={:<3} mean {:>8.1} ms   p50 {:>8.1}   p95 {:>8.1}   max {:>8.1}",
            self.v.len(),
            self.mean(),
            self.pct(50.0),
            self.pct(95.0),
            self.max()
        )
    }
}

fn r2(x: f64) -> f64 {
    (x * 100.0).round() / 100.0
}

fn drop_caches() {
    // Best effort; requires root. sync first so dirty pages can be dropped.
    let _ = std::process::Command::new("sync").status();
    if std::fs::write("/proc/sys/vm/drop_caches", "3\n").is_err() {
        eprintln!("warning: could not drop page cache (not root?) - cold numbers are warm");
    }
}

fn req(page: usize, w: u32, h: u32) -> RenderRequest {
    RenderRequest {
        page,
        width: w,
        height: h,
        crop: None,
        theme: PixelTheme::None,
        preserve_images: false,
        grayscale: false,
    }
}

fn main() {
    let a = match parse() {
        Ok(a) => a,
        Err(e) => {
            if !e.is_empty() {
                eprintln!("error: {e}");
            }
            eprintln!("usage: bench_render <file.pdf> [--width PX] [--pages N] [--start I] [--runs R] [--drop-caches] [--json]");
            std::process::exit(2);
        }
    };
    let size = std::fs::metadata(&a.file).map(|m| m.len()).unwrap_or(0);

    // Library load is a one-time process cost; measure separately.
    let t = Instant::now();
    let mut b = match PdfiumBackend::new() {
        Ok(b) => b,
        Err(e) => {
            eprintln!("cannot load PDFium: {e}");
            std::process::exit(1);
        }
    };
    let lib_ms = ms(t);

    // ---- open + first page (PERF-1 path, minus GTK upload) ----------------
    let mut open = Stats::default();
    let mut first_full = Stats::default();
    let mut first_preview = Stats::default();
    let mut open_to_first = Stats::default();
    let mut page_count = 0;
    for run in 0..a.runs {
        if a.drop_caches {
            drop_caches();
        }
        let t0 = Instant::now();
        let d = b.open(&a.file, None).unwrap_or_else(|e| {
            eprintln!("open failed: {e:?}");
            std::process::exit(1);
        });
        open.push(ms(t0));
        page_count = b.page_count(d);
        let g = b.page_size(d, 0);
        let h = (g.height / g.width * a.width as f64).round() as u32;
        // The app requests the 1/4 preview first, then full resolution.
        let t1 = Instant::now();
        let pw = (a.width / 4).max(1);
        b.render(d, &req(0, pw, (h / 4).max(1)))
            .expect("render preview");
        first_preview.push(ms(t1));
        let t2 = Instant::now();
        let bmp = b.render(d, &req(0, a.width, h)).expect("render page 1");
        first_full.push(ms(t2));
        open_to_first.push(ms(t0));
        if run == 0 && !a.json {
            println!(
                "file: {} ({:.1} MB, {} pages), first page {}x{} px",
                a.file.display(),
                size as f64 / 1048576.0,
                page_count,
                bmp.width,
                bmp.height
            );
        }
        b.close(d);
    }

    // ---- N consecutive pages (PERF-5 cache-miss path) ---------------------
    let d = b.open(&a.file, None).expect("reopen");
    let end = (a.start + a.pages).min(page_count);
    let mut full = Stats::default();
    let mut preview = Stats::default();
    let mut hidpi = Stats::default();
    for p in a.start..end {
        let g = b.page_size(d, p);
        let h = (g.height / g.width * a.width as f64).round() as u32;
        let t = Instant::now();
        b.render(d, &req(p, (a.width / 4).max(1), (h / 4).max(1)))
            .expect("preview");
        preview.push(ms(t));
        let t = Instant::now();
        b.render(d, &req(p, a.width, h)).expect("full");
        full.push(ms(t));
    }
    // Same pages at 2x (HiDPI), fewer of them to bound run time.
    for p in a.start..(a.start + 10).min(end) {
        let g = b.page_size(d, p);
        let w2 = a.width * 2;
        let h = (g.height / g.width * w2 as f64).round() as u32;
        let t = Instant::now();
        b.render(d, &req(p, w2, h)).expect("hidpi");
        hidpi.push(ms(t));
    }
    // Dark (invert) theme cost on top of a plain render.
    let mut dark = Stats::default();
    for p in a.start..(a.start + 10).min(end) {
        let g = b.page_size(d, p);
        let h = (g.height / g.width * a.width as f64).round() as u32;
        let mut r = req(p, a.width, h);
        r.theme = PixelTheme::Invert;
        let t = Instant::now();
        b.render(d, &r).expect("dark");
        dark.push(ms(t));
    }
    b.close(d);

    if a.json {
        let out = serde_json::json!({
            "file": a.file.display().to_string(),
            "size_bytes": size,
            "pages": page_count,
            "width_px": a.width,
            "drop_caches": a.drop_caches,
            "pdfium_load_ms": r2(lib_ms),
            "open": open.json(),
            "first_preview": first_preview.json(),
            "first_full": first_full.json(),
            "open_plus_first_page": open_to_first.json(),
            "consecutive_full": full.json(),
            "consecutive_preview": preview.json(),
            "hidpi_2x": hidpi.json(),
            "dark_invert": dark.json(),
        });
        println!("{}", serde_json::to_string_pretty(&out).unwrap());
        return;
    }
    println!(
        "width {} px, runs {}, page cache {}",
        a.width,
        a.runs,
        if a.drop_caches {
            "dropped before each open"
        } else {
            "warm"
        }
    );
    println!("PDFium library load                 {lib_ms:.1} ms (once per process)");
    println!("{}", open.line("open document"));
    println!("{}", first_preview.line("first page preview (1/4 res)"));
    println!("{}", first_full.line("first page full res"));
    println!("{}", open_to_first.line("open + preview + first page"));
    println!(
        "{}",
        preview.line(&format!("pages {}-{} preview", a.start + 1, end))
    );
    println!(
        "{}",
        full.line(&format!("pages {}-{} full res", a.start + 1, end))
    );
    println!(
        "{}",
        hidpi.line(&format!("2x ({} px) full res", a.width * 2))
    );
    println!("{}", dark.line("full res + dark invert"));
}
