use folio_render::pdfium_backend::PdfiumBackend;
use folio_render::*;
fn main() {
    let a: Vec<String> = std::env::args().collect();
    let mut b = PdfiumBackend::new().unwrap();
    let d = b.open(std::path::Path::new(&a[1]), None).unwrap();
    let page: usize = a[2].parse().unwrap();
    let t = match a[3].as_str() {
        "invert" => theme::PixelTheme::Invert,
        "sepia" => theme::PixelTheme::Sepia,
        "dim" => theme::PixelTheme::Dim,
        _ => theme::PixelTheme::None,
    };
    let pres = a.get(5).map(|s| s == "keep").unwrap_or(false);
    let g = b.page_size(d, page);
    let w = 600u32;
    let h = (g.height / g.width * 600.0) as u32;
    let bmp = b
        .render(
            d,
            &RenderRequest {
                page,
                width: w,
                height: h,
                crop: None,
                theme: t,
                preserve_images: pres,
                grayscale: false,
            },
        )
        .unwrap();
    std::fs::write(&a[4], analysis::encode_png(&bmp).unwrap()).unwrap();
    println!("images: {:?}", b.image_rects(d, page));
}
