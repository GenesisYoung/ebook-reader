mod actions;
mod application;
mod db;
mod library;
mod paths;
mod perf;
mod reader;
mod window;

fn main() -> glib::ExitCode {
    perf::mark_start();
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_env("FOLIO_LOG")
                .unwrap_or_else(|_| "info".into()),
        )
        .init();
    let app = application::FolioApplication::new();
    app.run()
}
