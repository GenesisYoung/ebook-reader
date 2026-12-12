//! Performance instrumentation (spec 2.10): values logged with target "perf".

use std::sync::OnceLock;
use std::time::Instant;

static START: OnceLock<Instant> = OnceLock::new();

/// Call first thing in `main`: the reference for launch metrics (PERF-8).
pub fn mark_start() {
    START.get_or_init(Instant::now);
}

pub fn process_start() -> Instant {
    *START.get_or_init(Instant::now)
}

pub fn log(metric: &str, start: Instant) -> f64 {
    log_ms(metric, start.elapsed().as_secs_f64() * 1000.0)
}

pub fn log_ms(metric: &str, ms: f64) -> f64 {
    tracing::info!(target: "perf", "perf.{metric}_ms={ms:.1}");
    ms
}
