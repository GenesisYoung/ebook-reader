#!/usr/bin/env python3
"""
Folio Test Fixture Generator (Section 6.4).

Generates:
  - fixture-scanned-500.pdf   (500 A4 @300dpi grayscale JPEG pages, ~200 MB)
  - fixture-text-300.pdf      (300 mixed CN/EN pages, multi-level outline, Roman PageLabels, links, color images)
  - fixture-rotated-offset.pdf + fixture-rotated-offset.expected.json
  - fixture-encrypted.pdf     (user password: folio)
  - fixture-corrupt.pdf       (truncated invalid PDF)

Dependencies:
  pip install pillow img2pdf reportlab pypdf
"""

import argparse
import io
import json
import os
import random
import struct
import sys
import time
from pathlib import Path


def make_corrupt_pdf(out_dir: Path) -> None:
    path = out_dir / "fixture-corrupt.pdf"
    path.write_bytes(b"%PDF-1.7\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [3")
    print(f"[ok] {path.name} ({path.stat().st_size} bytes)")


def make_rotated_offset_pdf(out_dir: Path) -> None:
    """
    Pure-PDF writer for exact MediaBox/CropBox/Rotate/text-origin guarantees (Section 6.4):
      Page 1: MediaBox [100 200 712 992], Rotate 0
      Page 2: MediaBox [100 200 712 992], Rotate 90
      Page 3: MediaBox [100 200 712 992], CropBox [140 240 672 952], Rotate 270
    Draws "ANCHOR" in Helvetica 12pt at PDF user-space (172, 900) on all 3 pages.
    """
    # Helvetica AFM widths (in 1/1000 em): A=667, N=722, C=722, H=722, O=778, R=722 -> sum = 4333 -> 51.996 pt at 12pt
    # Helvetica ascender ~ 718 (8.616 pt), descender ~ -207 (-2.484 pt) -> bounding height ~ 11.1-12 pt
    text_x = 172.0
    text_y = 900.0
    font_size = 12.0
    width_pt = (667 + 722 + 722 + 722 + 778 + 722) / 1000.0 * font_size  # 51.996
    ascent_pt = 0.718 * font_size   # 8.616
    descent_pt = 0.207 * font_size  # 2.484

    stream_content = (
        f"BT\n"
        f"/F1 {font_size:.0f} Tf\n"
        f"1 0 0 1 {text_x:.1f} {text_y:.1f} Tm\n"
        f"(ANCHOR) Tj\n"
        f"ET\n"
        f"BT\n"
        f"/F1 10 Tf\n"
        f"1 0 0 1 172 860 Tm\n"
        f"(Coordinate space verification text for Folio section 3.4) Tj\n"
        f"ET\n"
    ).encode("ascii")

    objects = []

    def add_obj(body: bytes) -> int:
        objects.append(body)
        return len(objects)

    catalog_id = add_obj(b"<< /Type /Catalog /Pages 2 0 R >>")
    pages_id = add_obj(b"<< /Type /Pages /Kids [4 0 R 5 0 R 6 0 R] /Count 3 >>")
    font_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    # Reserve page object IDs 4, 5, 6 and content stream ID 7
    page1_id = add_obj(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [100 200 712 992] /Rotate 0 "
        b"/Resources << /Font << /F1 3 0 R >> >> /Contents 7 0 R >>"
    )
    page2_id = add_obj(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [100 200 712 992] /Rotate 90 "
        b"/Resources << /Font << /F1 3 0 R >> >> /Contents 7 0 R >>"
    )
    page3_id = add_obj(
        b"<< /Type /Page /Parent 2 0 R /MediaBox [100 200 712 992] /CropBox [140 240 672 952] /Rotate 270 "
        b"/Resources << /Font << /F1 3 0 R >> >> /Contents 7 0 R >>"
    )
    _ = (catalog_id, pages_id, font_id, page1_id, page2_id, page3_id)
    add_obj(
        f"<< /Length {len(stream_content)} >>\nstream\n".encode("ascii")
        + stream_content
        + b"endstream"
    )

    buf = io.BytesIO()
    buf.write(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for i, obj in enumerate(objects, start=1):
        offsets.append(buf.tell())
        buf.write(f"{i} 0 obj\n".encode("ascii"))
        buf.write(obj)
        buf.write(b"\nendobj\n")

    xref_pos = buf.tell()
    buf.write(f"xref\n0 {len(objects) + 1}\n".encode("ascii"))
    buf.write(b"0000000000 65535 f \n")
    for off in offsets[1:]:
        buf.write(f"{off:010d} 00000 n \n".encode("ascii"))
    buf.write(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii")
    )

    pdf_path = out_dir / "fixture-rotated-offset.pdf"
    pdf_path.write_bytes(buf.getvalue())

    # Acrobat QuadPoints order: [x1, y1, x2, y2, x3, y3, x4, y4] (TL, TR, BL, BR)
    # "ANCHOR" is all-uppercase (no descenders), so tight glyph vertical bounds span [baseline, baseline + capHeight].
    x_min = round(text_x, 3)
    x_max = round(text_x + width_pt, 3)
    y_top = round(text_y + ascent_pt, 3)
    y_bot = round(text_y, 3)
    expected_quad = [x_min, y_top, x_max, y_top, x_min, y_bot, x_max, y_bot]

    expected = {
        "text": "ANCHOR",
        "tolerance_pt": 1.0,
        "pages": [
            {"page_index": 0, "media_box": [100, 200, 712, 992], "crop_box": [100, 200, 712, 992], "rotate": 0, "quad": expected_quad},
            {"page_index": 1, "media_box": [100, 200, 712, 992], "crop_box": [100, 200, 712, 992], "rotate": 90, "quad": expected_quad},
            {"page_index": 2, "media_box": [100, 200, 712, 992], "crop_box": [140, 240, 672, 952], "rotate": 270, "quad": expected_quad},
        ],
    }
    json_path = out_dir / "fixture-rotated-offset.expected.json"
    json_path.write_text(json.dumps(expected, indent=2) + "\n", encoding="utf-8")
    print(f"[ok] {pdf_path.name} + {json_path.name}")


def make_encrypted_pdf(out_dir: Path) -> None:
    from pypdf import PdfReader, PdfWriter

    src = out_dir / "fixture-rotated-offset.pdf"
    if not src.exists():
        make_rotated_offset_pdf(out_dir)

    reader = PdfReader(str(src))
    writer = PdfWriter()
    for page in reader.pages:
        writer.add_page(page)
    writer.encrypt(user_password="folio", owner_password="folio-owner", algorithm="RC4-128")
    out_path = out_dir / "fixture-encrypted.pdf"
    with open(out_path, "wb") as f:
        writer.write(f)
    print(f"[ok] {out_path.name} (password: folio)")


def _register_cjk_font():
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.cidfonts import UnicodeCIDFont

    pdfmetrics.registerFont(UnicodeCIDFont("STSong-Light"))
    return "STSong-Light"


def make_text_300_pdf(out_dir: Path, pages: int = 300) -> None:
    from PIL import Image, ImageDraw
    from pypdf import PdfReader, PdfWriter
    from pypdf.generic import ArrayObject, DictionaryObject, NameObject, NumberObject
    from reportlab.lib.pagesizes import A4
    from reportlab.lib.utils import ImageReader
    from reportlab.pdfgen import canvas

    cjk_font = _register_cjk_font()
    raw_buf = io.BytesIO()
    c = canvas.Canvas(raw_buf, pagesize=A4)
    c.setTitle("Folio Sample Technical Book / 电子书测试样本")
    c.setAuthor("Folio Test Suite")

    # Create a small colorful sample chart image
    chart_img = Image.new("RGB", (320, 180), (248, 248, 252))
    draw = ImageDraw.Draw(chart_img)
    colors = [(220, 50, 47), (38, 139, 210), (133, 153, 0), (181, 137, 0), (108, 113, 196)]
    for i, col in enumerate(colors):
        h = 30 + i * 24
        draw.rectangle([25 + i * 56, 160 - h, 65 + i * 56, 160], fill=col)
    draw.rectangle([10, 10, 310, 170], outline=(80, 80, 90), width=2)
    chart_buf = io.BytesIO()
    chart_img.save(chart_buf, format="PNG")
    chart_buf.seek(0)
    chart_reader = ImageReader(chart_buf)

    width, height = A4
    chapters = max(1, (pages - 10) // 25)

    for idx in range(pages):
        is_front_matter = idx < 10
        page_label = ["i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x"][idx] if is_front_matter else str(idx - 9)

        if idx == 0:
            c.bookmarkPage("front_matter")
            c.addOutlineEntry("Front Matter / 前言", "front_matter", level=0)
        elif not is_front_matter and (idx - 10) % 25 == 0:
            chap_num = (idx - 10) // 25 + 1
            key = f"chap_{chap_num}"
            c.bookmarkPage(key)
            c.addOutlineEntry(f"Chapter {chap_num}: Systems & Locality / 第{chap_num}章", key, level=0)
        elif not is_front_matter and (idx - 10) % 25 == 12:
            chap_num = (idx - 10) // 25 + 1
            sub_key = f"chap_{chap_num}_sec_2"
            c.bookmarkPage(sub_key)
            c.addOutlineEntry(f"Section {chap_num}.2 Deep Dive / 深入分析", sub_key, level=1)

        c.setFont("Helvetica-Bold", 15)
        c.drawString(72, height - 72, f"Folio Text Fixture — Page {page_label}")
        c.setFont(cjk_font, 12)
        c.drawString(72, height - 96, f"混合中英文排版测试：第 {page_label} 页，计算机系统与局部性原理。")

        y = height - 130
        c.setFont("Helvetica", 11)
        paragraphs = [
            f"Page index {idx}: The principle of locality states that programs tend to reference data items",
            "that are near other recently referenced data items or that were recently referenced themselves.",
            "Temporal locality and spatial locality are fundamental to modern cache hierarchies and virtual memory.",
            f"Searchable marker keyword: FOLIO_SEARCH_TARGET_{idx:03d} and common term locality.",
        ]
        for line in paragraphs:
            c.drawString(72, y, line)
            y -= 18

        c.setFont(cjk_font, 11)
        cn_lines = [
            "时间局部性是指被引用过一次的存储器位置很可能在不远的将来再次被多次引用。",
            "空间局部性是指如果一个存储器位置被引用了一次，那么程序很可能在不远的将来引用附近的一个位置。",
            "本段文字用于验证全文搜索、中英文选区复制以及深色模式下保留图片原色的功能。",
        ]
        for line in cn_lines:
            c.drawString(72, y, line)
            y -= 20

        # Internal link on page 0 jumping to Chapter 1
        if idx == 0 and pages > 10:
            c.setFillColorRGB(0.1, 0.3, 0.8)
            c.setFont("Helvetica", 11)
            c.drawString(72, y - 10, "Jump to Chapter 1 (Internal Link)")
            c.linkAbsolute("Jump to Chapter 1", "chap_1", Rect=(72, y - 14, 260, y + 2))
            c.setFillColorRGB(0, 0, 0)

        # Embed color chart on every 10th page (and page 1)
        if idx == 1 or idx % 10 == 0:
            c.drawImage(chart_reader, 72, 220, width=280, height=157)

        c.setFont("Helvetica", 9)
        c.drawRightString(width - 72, 42, page_label)
        c.showPage()

    c.save()
    raw_buf.seek(0)

    # Inject PDF /PageLabels: pages 0..9 lowercase Roman (r), pages 10..end Decimal (D) starting at 1
    reader = PdfReader(raw_buf)
    writer = PdfWriter()
    writer.append(reader)

    nums = ArrayObject([
        NumberObject(0),
        DictionaryObject({NameObject("/S"): NameObject("/r")}),
        NumberObject(10),
        DictionaryObject({NameObject("/S"): NameObject("/D"), NameObject("/St"): NumberObject(1)}),
    ])
    page_labels = DictionaryObject({NameObject("/Nums"): nums})
    writer._root_object[NameObject("/PageLabels")] = page_labels

    out_path = out_dir / "fixture-text-300.pdf"
    with open(out_path, "wb") as f:
        writer.write(f)
    print(f"[ok] {out_path.name} ({out_path.stat().st_size / (1024*1024):.2f} MiB, {pages} pages)")


def make_scanned_500_pdf(out_dir: Path, pages: int = 500, target_mb: float = 200.0) -> None:
    """
    Generates a realistic scanned book PDF (~200 MB at 500 pages, A4 @ 300 dpi = 2480x3508 px).
    Uses a small pool of high-entropy scanned page templates with slight per-page variations so generation
    finishes quickly (~15-30 s) while producing authentic ~400 KB/page JPEG streams and asymmetric margins.
    """
    import img2pdf
    from PIL import Image, ImageDraw

    t0 = time.time()
    w, h = 2480, 3508  # A4 @ 300 dpi
    rng = random.Random(20261211)

    # Pre-generate gentle low-frequency scan paper texture (256x256 -> upscaled 2x)
    # tuned so 500 A4@300dpi pages land near ~200 MiB (~410 KB/page) per Section 6.4.
    grain_size = 128
    grain_bytes = bytes(rng.randint(248, 255) for _ in range(grain_size * grain_size))
    grain_tile = Image.frombytes("L", (grain_size, grain_size), grain_bytes).resize((256, 256), Image.BILINEAR)
    tile_step = 256

    def render_scanned_page(page_idx: int) -> bytes:
        img = Image.new("L", (w, h), 252)
        for ty in range(0, h, tile_step):
            for tx in range(0, w, tile_step):
                img.paste(grain_tile, (tx, ty))

        draw = ImageDraw.Draw(img)
        # Asymmetric margins: odd human pages (even idx) have wider left margin (12% left, 8% right);
        # even human pages (odd idx) have wider right margin (8% left, 12% right).
        if page_idx % 2 == 0:
            left_frac, right_frac = 0.12, 0.08
        else:
            left_frac, right_frac = 0.08, 0.12
        top_frac, bottom_frac = 0.09, 0.10

        x0 = int(w * left_frac)
        x1 = int(w * (1.0 - right_frac))
        y0 = int(h * top_frac)
        y1 = int(h * (1.0 - bottom_frac))

        # Every 5th page has a 2%-wide black scanner border on one edge
        if page_idx % 5 == 0:
            border_w = int(w * 0.02)
            if page_idx % 2 == 0:
                draw.rectangle([0, 0, border_w, h], fill=12)
            else:
                draw.rectangle([w - border_w, 0, w, h], fill=12)
        if page_idx % 7 == 0:
            border_h = int(h * 0.02)
            draw.rectangle([0, 0, w, border_h], fill=14)

        # Draw realistic synthetic "text lines" inside content area
        y = y0
        line_num = 0
        while y + 32 < y1:
            x = x0
            if line_num % 7 == 0:
                x += 80  # paragraph indent
            line_end = x1 - (rng.randint(0, 350) if (line_num % 7 == 6) else rng.randint(0, 60))
            while x + 40 < line_end:
                word_w = rng.randint(45, 220)
                if x + word_w > line_end:
                    word_w = line_end - x
                ink = rng.randint(24, 52)
                draw.rectangle([x, y + 4, x + word_w, y + 28], fill=ink)
                x += word_w + rng.randint(18, 34)
            y += 62 if (line_num % 7 == 6) else 52
            line_num += 1

        buf = io.BytesIO()
        img.save(buf, format="JPEG", quality=52)
        return buf.getvalue()

    # Build a pool of 20 distinct odd/even pages (10 odd, 10 even) and reuse them across 500 pages
    # with unique per-page JPEG comment bytes so each page is a distinct ~400 KB stream.
    pool_count = min(pages, 20)
    print(f"Rendering {pool_count} base A4@300dpi scanned page templates...")
    pool = [render_scanned_page(i) for i in range(pool_count)]
    avg_kb = sum(len(p) for p in pool) / len(pool) / 1024.0
    print(f"Base template avg JPEG size: {avg_kb:.1f} KB (projected {pages} pages: {avg_kb * pages / 1024.0:.1f} MiB)")

    # Write each page as a distinct JPEG stream into img2pdf
    jpeg_pages = []
    for i in range(pages):
        base = pool[i % pool_count]
        # Insert a small JPEG COM marker right after SOI (0xFFD8) to make every page uniquely identifiable
        comment = f"Folio scanned fixture page {i + 1:04d}".encode("ascii")
        com_marker = b"\xff\xfe" + struct.pack(">H", len(comment) + 2) + comment
        jpeg_pages.append(base[:2] + com_marker + base[2:])

    out_path = out_dir / "fixture-scanned-500.pdf"
    a4_layout = img2pdf.get_layout_fun((img2pdf.mm_to_pt(210), img2pdf.mm_to_pt(297)))
    with open(out_path, "wb") as f:
        f.write(img2pdf.convert(jpeg_pages, layout_fun=a4_layout))

    size_mb = out_path.stat().st_size / (1024 * 1024)
    print(f"[ok] {out_path.name} ({size_mb:.1f} MiB, {pages} pages) in {time.time() - t0:.1f}s")


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Folio PDF test fixtures (Section 6.4)")
    parser.add_argument("--output", "-o", default="shared/fixtures/generated", help="Output directory")
    parser.add_argument("--quick", action="store_true", help="Generate smaller 30-page scanned fixture for quick smoke tests")
    parser.add_argument("--scanned-pages", type=int, default=None, help="Override scanned page count (default 500)")
    parser.add_argument("--skip-scanned", action="store_true", help="Skip generating fixture-scanned-500.pdf")
    args = parser.parse_args()

    out_dir = Path(args.output)
    out_dir.mkdir(parents=True, exist_ok=True)

    make_corrupt_pdf(out_dir)
    make_rotated_offset_pdf(out_dir)
    make_encrypted_pdf(out_dir)
    make_text_300_pdf(out_dir, pages=30 if args.quick else 300)

    if not args.skip_scanned:
        scanned_pages = args.scanned_pages if args.scanned_pages is not None else (30 if args.quick else 500)
        make_scanned_500_pdf(out_dir, pages=scanned_pages)

    print("All requested fixtures generated in:", out_dir.resolve())
    return 0


if __name__ == "__main__":
    sys.exit(main())
