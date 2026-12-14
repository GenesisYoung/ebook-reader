//! Markdown annotation export (spec 2.7). Output must match the macOS version word for word.

use crate::models::{Book, Bookmark, Highlight, Note};
use crate::quads::first_quad_top;

/// Local time formatted as `YYYY-MM-DD HH:mm`.
pub fn format_local(ms: i64) -> String {
    use chrono::{Local, TimeZone};
    Local
        .timestamp_millis_opt(ms)
        .single()
        .map(|t| t.format("%Y-%m-%d %H:%M").to_string())
        .unwrap_or_default()
}

/// Render the Markdown export for one book.
///
/// * `label(page_index)` returns the page label (or `page_index + 1`).
/// * `exported` is the already formatted local export time (injected for tests).
/// * Soft-deleted bookmarks/highlights/notes are skipped.
pub fn render(
    book: &Book,
    bookmarks: &[Bookmark],
    highlights: &[Highlight],
    notes: &[Note],
    label: &dyn Fn(i64) -> String,
    exported: &str,
) -> String {
    let mut out = String::new();
    out.push_str(&format!("# {}\n\n", book.title));
    let author = book
        .author
        .as_deref()
        .filter(|a| !a.trim().is_empty())
        .unwrap_or("Unknown");
    out.push_str(&format!("- Author: {author}\n"));
    out.push_str(&format!("- Pages: {}\n", book.page_count));
    out.push_str(&format!("- Exported: {exported}\n"));

    let mut bms: Vec<&Bookmark> = bookmarks
        .iter()
        .filter(|b| b.deleted_at.is_none())
        .collect();
    bms.sort_by(|a, b| {
        a.page_index
            .cmp(&b.page_index)
            .then(a.created_at.cmp(&b.created_at))
            .then(a.id.cmp(&b.id))
    });
    if !bms.is_empty() {
        out.push_str("\n## Bookmarks\n\n");
        for b in bms {
            out.push_str(&format!("- Page {}: {}\n", label(b.page_index), b.title));
        }
    }

    let mut hls: Vec<&Highlight> = highlights
        .iter()
        .filter(|h| h.deleted_at.is_none())
        .collect();
    hls.sort_by(|a, b| {
        a.page_index
            .cmp(&b.page_index)
            .then(
                first_quad_top(&b.quads)
                    .partial_cmp(&first_quad_top(&a.quads))
                    .unwrap_or(std::cmp::Ordering::Equal),
            )
            .then(a.created_at.cmp(&b.created_at))
            .then(a.id.cmp(&b.id))
    });
    if !hls.is_empty() {
        out.push_str("\n## Highlights and Notes\n");
        for h in hls {
            out.push_str(&format!("\n### Page {}\n\n", label(h.page_index)));
            let text = h
                .selected_text
                .replace("\r\n", " ")
                .replace(['\n', '\r'], " ");
            out.push_str(&format!("> {text}\n\n"));
            if let Some(n) = notes
                .iter()
                .find(|n| n.highlight_id == h.id && n.deleted_at.is_none())
            {
                let body = n.body.replace("\r\n", "\n");
                out.push_str(&body);
                out.push_str("\n\n");
            }
            out.push_str(&format!(
                "<!-- folio:highlight id={} color={} -->\n",
                h.id,
                h.color.as_str()
            ));
        }
    }
    // Exactly one trailing newline.
    while out.ends_with("\n\n") {
        out.pop();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Library;
    use crate::export::json;

    /// Fixed export time used to produce shared/export_example.md.
    pub const FIXED_EXPORTED: &str = "2026-12-11 08:00";

    #[test]
    fn matches_shared_example_word_for_word() {
        let mut lib = Library::open_in_memory().unwrap();
        let doc = json::parse(include_str!("../../../../shared/example.folio.json")).unwrap();
        json::import(&mut lib, &doc).unwrap();
        let id = &doc.books[0].book_id;
        let book = lib.book(id).unwrap().unwrap();
        let md = render(
            &book,
            &lib.bookmarks(id, true).unwrap(),
            &lib.highlights(id, true).unwrap(),
            &lib.notes(id).unwrap(),
            &|i| (i + 1).to_string(),
            FIXED_EXPORTED,
        );
        assert_eq!(md, include_str!("../../../../shared/export_example.md"));
        assert!(md.ends_with("-->\n") && !md.ends_with("\n\n"));
    }

    #[test]
    fn omits_empty_sections() {
        let book = Book {
            id: "a".repeat(64),
            title: "T".into(),
            author: None,
            page_count: 3,
            file_size: 1,
            is_scanned: false,
            has_outline: false,
            added_at: 0,
            last_opened_at: None,
            updated_at: 0,
            deleted_at: None,
        };
        let md = render(&book, &[], &[], &[], &|i| (i + 1).to_string(), "X");
        assert_eq!(md, "# T\n\n- Author: Unknown\n- Pages: 3\n- Exported: X\n");
    }
}
