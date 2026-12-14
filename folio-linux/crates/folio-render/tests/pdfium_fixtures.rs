//! Integration tests against the shared fixtures (need libpdfium + generated fixtures:
//! `./scripts/fetch-pdfium.sh && python3 scripts/make-fixtures.py --quick`).

use folio_core::book_id;
use folio_core::quads;
use folio_render::analysis;
use folio_render::pdfium_backend::PdfiumBackend;
use folio_render::*;
use std::path::PathBuf;
use std::sync::Mutex;

static LOCK: Mutex<()> = Mutex::new(());

fn fixture(name: &str) -> Option<PathBuf> {
    let p = PathBuf::from(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../shared/fixtures"
    ))
    .join(name);
    if p.exists() {
        Some(p)
    } else {
        eprintln!("skipping: fixture {name} missing (run scripts/make-fixtures.py)");
        None
    }
}

fn backend() -> PdfiumBackend {
    PdfiumBackend::new().expect("libpdfium not found; run scripts/fetch-pdfium.sh")
}

#[test]
fn rotated_offset_geometry_and_anchor_quads() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-rotated-offset.pdf") else {
        return;
    };
    let expected: serde_json::Value = serde_json::from_str(
        &std::fs::read_to_string(path.with_extension("expected.json")).unwrap(),
    )
    .unwrap();
    let mut b = backend();
    let doc = b.open(&path, None).unwrap();
    assert_eq!(b.page_count(doc), 3);
    for (i, exp) in expected["pages"].as_array().unwrap().iter().enumerate() {
        let size = b.page_size(doc, i);
        let ds = exp["display_size"].as_array().unwrap();
        assert!(
            (size.width - ds[0].as_f64().unwrap()).abs() < 0.01,
            "page {i} width {}",
            size.width
        );
        assert!(
            (size.height - ds[1].as_f64().unwrap()).abs() < 0.01,
            "page {i} height {}",
            size.height
        );
        let geo = b.page_geometry(doc, i);
        assert_eq!(geo.rotation as i64 * 90, exp["rotate"].as_i64().unwrap());
        let cb = geo.crop_box.unwrap();
        let ec: Vec<f64> = exp["crop_box"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_f64().unwrap())
            .collect();
        assert_eq!(
            [cb.left, cb.bottom, cb.right, cb.top],
            [ec[0], ec[1], ec[2], ec[3]]
        );

        let text = b.page_text(doc, i);
        let s: String = text.chars.iter().map(|c| c.ch).collect();
        let start = s.find("ANCHOR").expect("ANCHOR text");
        let (q, sel) = quads::selection(&text.chars[start..start + 6]);
        assert_eq!(sel, "ANCHOR");
        assert_eq!(q.len(), 1);
        let eq: Vec<f64> = exp["quad"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_f64().unwrap())
            .collect();
        let (xt, yt) = (
            expected["x_tolerance"].as_f64().unwrap(),
            expected["y_tolerance"].as_f64().unwrap(),
        );
        for k in 0..8 {
            let tol = if k % 2 == 0 { xt } else { yt };
            assert!(
                (q[0][k] - eq[k]).abs() <= tol,
                "page {i} quad[{k}] = {} expected {} ({:?})",
                q[0][k],
                eq[k],
                q[0]
            );
        }
        // display mapping agrees with what the user sees: ANCHOR at its position after /Rotate
        let (dx, dy) = geo.pdf_to_display(172.0, 900.0);
        assert!(dx >= 0.0 && dy >= 0.0 && dx <= geo.width && dy <= geo.height);
    }
}

#[test]
fn text_fixture_outline_labels_links_search() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-text-300.pdf") else {
        return;
    };
    let mut b = backend();
    let doc = b.open(&path, None).unwrap();
    assert_eq!(b.page_count(doc), 300);
    let md = b.metadata(doc);
    assert_eq!(md.title.as_deref(), Some("Folio Text Fixture"));
    assert_eq!(md.author.as_deref(), Some("Folio Test Suite"));
    let outline = b.outline(doc);
    assert_eq!(outline.len(), 10);
    assert_eq!(outline[2].page, Some(60));
    assert!(!outline[0].children.is_empty(), "multi-level outline");
    let labels = b.page_labels(doc);
    assert_eq!(labels[0].as_deref(), Some("i"));
    assert_eq!(labels[9].as_deref(), Some("x"));
    assert_eq!(labels[10].as_deref(), Some("1"));
    let links = b.links(doc, 5);
    assert!(
        links
            .iter()
            .any(|l| matches!(l.target, LinkTarget::Page { page: 60, .. })),
        "{links:?}"
    );
    let q = SearchQuery {
        text: "principle of locality".into(),
        match_case: false,
        whole_word: false,
    };
    let m = b.search_page(doc, 42, &q);
    assert_eq!(m.len(), 1);
    assert_eq!(m[0].snippet.1, "principle of locality");
    assert!(!m[0].rects.is_empty());
    let zh = b.page_text(doc, 0);
    assert!(
        zh.chars.iter().any(|c| folio_core::text::is_cjk(c.ch)),
        "CJK text extracted"
    );
    assert!(!analysis::is_scanned(&mut b, doc));
    assert!(analysis::has_text_layer(&mut b, doc));
    assert!(
        !b.image_rects(doc, 0).is_empty(),
        "chapter page has an image"
    );
}

#[test]
fn render_bgra_themes_and_crop() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-text-300.pdf") else {
        return;
    };
    let mut b = backend();
    let doc = b.open(&path, None).unwrap();
    let req = RenderRequest {
        page: 1,
        width: 300,
        height: 424,
        crop: None,
        theme: theme::PixelTheme::None,
        preserve_images: false,
        grayscale: false,
    };
    let bmp = b.render(doc, &req).unwrap();
    assert_eq!(
        (bmp.width, bmp.height, bmp.data.len()),
        (300, 424, 300 * 424 * 4)
    );
    assert_eq!(&bmp.data[0..4], &[255, 255, 255, 255], "white corner");
    assert!(
        bmp.data.as_chunks::<4>().0.iter().any(|p| p[0] < 100),
        "has ink"
    );
    let dark = b
        .render(
            doc,
            &RenderRequest {
                theme: theme::PixelTheme::Invert,
                ..req.clone()
            },
        )
        .unwrap();
    assert_eq!(
        &dark.data[0..4],
        &[0x1E, 0x1E, 0x1E, 255],
        "dark background is lo"
    );
    let crop = folio_core::models::CropBox {
        x: 0.5,
        y: 0.5,
        w: 0.5,
        h: 0.5,
    };
    let c = b
        .render(
            doc,
            &RenderRequest {
                crop: Some(crop),
                width: 150,
                height: 212,
                ..req.clone()
            },
        )
        .unwrap();
    // bottom-right quadrant of the full render ≈ cropped render
    let full = b
        .render(
            doc,
            &RenderRequest {
                width: 300,
                height: 424,
                ..req.clone()
            },
        )
        .unwrap();
    let mut diff = 0u64;
    for y in 0..212usize {
        for x in 0..150usize {
            let a = full.data[((y + 212) * 300 + x + 150) * 4] as i64;
            let bb = c.data[(y * 150 + x) * 4] as i64;
            diff += (a - bb).unsigned_abs();
        }
    }
    assert!(
        (diff as f64 / (150.0 * 212.0)) < 8.0,
        "crop render matches region (mean diff {})",
        diff as f64 / (150.0 * 212.0)
    );
    // preserve images: chapter page 0 has a colored chart
    let p = b
        .render(
            doc,
            &RenderRequest {
                page: 0,
                theme: theme::PixelTheme::Invert,
                preserve_images: true,
                ..req.clone()
            },
        )
        .unwrap();
    assert!(
        p.data
            .as_chunks::<4>()
            .0
            .iter()
            .any(|px| px[2] as i32 - px[1] as i32 > 60),
        "red chart kept reddish"
    );
}

#[test]
fn password_flow() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-encrypted.pdf") else {
        return;
    };
    let mut b = backend();
    assert!(matches!(
        b.open(&path, None),
        Err(OpenError::PasswordRequired)
    ));
    assert!(matches!(
        b.open(&path, Some("nope")),
        Err(OpenError::WrongPassword)
    ));
    let d = b.open(&path, Some("folio")).unwrap();
    assert_eq!(b.page_count(d), 3);
}

#[test]
fn corrupt_file_reports_error() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-corrupt.pdf") else {
        return;
    };
    let mut b = backend();
    match b.open(&path, None) {
        Err(OpenError::Corrupt(_)) => {}
        Ok(d) => {
            // PDFium may repair truncated files; then rendering of missing pages must fail gracefully.
            let n = b.page_count(d);
            let req = RenderRequest {
                page: n - 1,
                width: 50,
                height: 70,
                crop: None,
                theme: theme::PixelTheme::None,
                preserve_images: false,
                grayscale: false,
            };
            let _ = b.render(d, &req);
        }
        Err(e) => panic!("unexpected {e:?}"),
    }
}

#[test]
fn export_annotated_copy_round_trip() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-rotated-offset.pdf") else {
        return;
    };
    let before = book_id::book_id_of_file(&path).unwrap();
    let dir = tempfile::tempdir().unwrap();
    let dest = dir.path().join("x (annotated).pdf");
    let mut b = backend();
    let quad = [
        172.0, 908.616, 223.996, 908.616, 172.0, 897.516, 223.996, 897.516,
    ];
    let annots = vec![
        ExportAnnot::Highlight {
            page: 1,
            quads: vec![quad],
            rgb: (0xFF, 0xD6, 0x0A),
            contents: Some("note 笔记".into()),
            uuid: "3f2b8c1e-9d4a-4f7e-8b21-6a0c5d9e7f13".into(),
        },
        ExportAnnot::Bookmark {
            page: 0,
            title: "Start".into(),
        },
    ];
    assert_eq!(b.export_annotated(&path, None, &annots, &dest).unwrap(), 2);
    assert_eq!(
        book_id::book_id_of_file(&path).unwrap(),
        before,
        "original unchanged"
    );
    let d = b.open(&dest, None).unwrap();
    assert_eq!(b.count_annotations(d), 2);
    let raw = std::fs::read(&dest).unwrap();
    let s = String::from_utf8_lossy(&raw);
    assert!(
        s.contains("/Highlight") && s.contains("/QuadPoints"),
        "highlight written"
    );
    poppler_shows_highlight(&path, &dest, 2);
}

/// Render page `page` (1-based) with poppler, the engine behind Evince/Papers,
/// before and after export; the pixels that changed must be the yellow
/// highlight. Skipped when `pdftoppm` is not installed.
fn poppler_shows_highlight(orig: &std::path::Path, annotated: &std::path::Path, page: u32) {
    fn ppm(pdf: &std::path::Path, page: u32) -> Option<(usize, usize, Vec<u8>)> {
        let out = std::process::Command::new("pdftoppm")
            .args(["-r", "72", "-f", &page.to_string(), "-l", &page.to_string()])
            .arg(pdf)
            .output()
            .ok()?;
        assert!(out.status.success(), "pdftoppm failed");
        // P6\n<w> <h>\n255\n<rgb...>
        let d = out.stdout;
        let mut fields = Vec::new();
        let mut i = 0;
        while fields.len() < 4 {
            while d[i].is_ascii_whitespace() {
                i += 1;
            }
            let st = i;
            while !d[i].is_ascii_whitespace() {
                i += 1;
            }
            fields.push(String::from_utf8_lossy(&d[st..i]).to_string());
        }
        assert_eq!(fields[0], "P6");
        let (w, h) = (fields[1].parse().unwrap(), fields[2].parse().unwrap());
        Some((w, h, d[i + 1..].to_vec()))
    }
    let Some((w, h, a)) = ppm(orig, page) else {
        eprintln!("pdftoppm not installed; poppler check skipped");
        return;
    };
    let (w2, h2, b) = ppm(annotated, page).unwrap();
    assert_eq!((w, h), (w2, h2));
    let (mut changed, mut yellow) = (0usize, 0usize);
    for (pa, pb) in a.as_chunks::<3>().0.iter().zip(b.as_chunks::<3>().0) {
        if pa != pb {
            changed += 1;
            // Yellow over paper: red stays high, blue drops the most.
            if pb[0] > 200 && u16::from(pb[2]) + 40 < u16::from(pb[0]) {
                yellow += 1;
            }
        }
    }
    assert!(
        changed > 100,
        "poppler drew no highlight ({changed} px changed)"
    );
    assert!(
        yellow * 2 > changed,
        "changed pixels are not yellow ({yellow}/{changed})"
    );
}

#[test]
fn scanned_fixture_detection_and_crop() {
    let _g = LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let Some(path) = fixture("fixture-scanned-500.pdf") else {
        return;
    };
    let mut b = backend();
    let doc = b.open(&path, None).unwrap();
    assert!(analysis::is_scanned(&mut b, doc));
    assert!(!analysis::has_text_layer(&mut b, doc));
    let mut ac = analysis::AutoCrop::new(b.page_count(doc));
    let (odd, even) = loop {
        if let Some(r) = ac.step(&mut b, doc) {
            break r;
        }
    };
    let (odd, even) = (odd.unwrap(), even.unwrap());
    for c in [odd, even] {
        // content margins are 8–12%, expanded by 2% → box edges within [0.04, 0.12]
        assert!(
            c.x > 0.03 && c.x < 0.12 && c.y > 0.03 && c.y < 0.12,
            "{c:?}"
        );
        assert!(c.x + c.w > 0.86 && c.y + c.h > 0.86, "{c:?}");
    }
    assert!(analysis::cover_png(&mut b, doc)
        .unwrap()
        .starts_with(b"\x89PNG"));
}
