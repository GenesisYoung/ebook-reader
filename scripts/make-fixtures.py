#!/usr/bin/env python3
"""Generate Folio test PDFs (spec 6.4). Shared by the macOS and Linux versions.

Usage:
    python3 scripts/make-fixtures.py [--out shared/fixtures] [--quick] [--only NAME ...]

Dependencies: pip install pillow img2pdf reportlab   (numpy optional, speeds up noise)

All output is deterministic (fixed seeds). Large files are not committed to git.
  --quick   makes fixture-scanned-500.pdf with 60 small pages instead (for CI smoke tests).
"""
import argparse
import io
import json
import os
import random
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_OUT = os.path.join(HERE, "..", "shared", "fixtures")


# ---------------------------------------------------------------- scanned-500
def make_scanned(path, pages=500, size=(2480, 3508), quality=85):
    from PIL import Image, ImageDraw
    import img2pdf

    try:
        import numpy as np
    except ImportError:  # pragma: no cover
        np = None

    import tempfile

    rnd = random.Random(500)
    w, h = size
    tmpdir = tempfile.mkdtemp(prefix="folio-scan-")
    jpegs = []
    meta = []
    for i in range(pages):
        img = Image.new("L", (w, h), 250)
        d = ImageDraw.Draw(img)
        # asymmetric 8–12% margins, mirrored on odd/even pages like a real book
        ml, mr = rnd.uniform(0.08, 0.12), rnd.uniform(0.08, 0.12)
        mt, mb = rnd.uniform(0.08, 0.12), rnd.uniform(0.08, 0.12)
        if i % 2:
            ml, mr = mr, ml
        x0, x1 = int(w * ml), int(w * (1 - mr))
        y0, y1 = int(h * mt), int(h * (1 - mb))
        line_h = int(h * 0.018)
        gap = int(line_h * 0.7)
        y = y0
        while y + line_h <= y1:
            # a "text line" = run of word blocks
            x = x0
            end = x1 if rnd.random() > 0.15 else int(x0 + (x1 - x0) * rnd.uniform(0.3, 0.9))
            while x < end:
                ww = int(w * rnd.uniform(0.015, 0.06))
                d.rectangle([x, y, min(x + ww, end), y + line_h], fill=rnd.randint(15, 60))
                x += ww + int(w * 0.008)
            y += line_h + gap
        border = i % 7 == 3
        if border:
            bw = int(w * 0.02)
            side = rnd.choice(["left", "right", "top", "bottom"])
            box = {"left": [0, 0, bw, h], "right": [w - bw, 0, w, h], "top": [0, 0, w, bw], "bottom": [0, h - bw, w, h]}[side]
            d.rectangle(box, fill=8)
        if np is not None:
            a = np.asarray(img, dtype=np.int16)
            noise = np.random.default_rng(i).normal(0, 1.3, a.shape).astype(np.int16)
            img = Image.fromarray(np.clip(a + noise, 0, 255).astype("uint8"), "L")
        jp = os.path.join(tmpdir, f"{i:04d}.jpg")
        img.save(jp, "JPEG", quality=quality)
        jpegs.append(jp)
        meta.append({"page_index": i, "content_px": [x0, y0, x1, y1], "black_border": border})
        if (i + 1) % 50 == 0:
            print(f"  scanned: {i + 1}/{pages}", file=sys.stderr)
    layout = img2pdf.get_layout_fun((img2pdf.mm_to_pt(210), img2pdf.mm_to_pt(297)))
    with open(path, "wb") as f:
        img2pdf.convert(jpegs, layout_fun=layout, outputstream=f)  # streams; low memory
    for jp in jpegs:
        os.remove(jp)
    os.rmdir(tmpdir)
    with open(path.replace(".pdf", ".expected.json"), "w") as f:
        json.dump({"page_px": [w, h], "pages": meta}, f)


# ---------------------------------------------------------------- text-300
def make_text(path, pages=300):
    from reportlab.lib import colors
    from reportlab.lib.pagesizes import A4
    from reportlab.pdfbase import pdfmetrics
    from reportlab.pdfbase.cidfonts import UnicodeCIDFont
    from reportlab.pdfgen import canvas
    from PIL import Image

    pdfmetrics.registerFont(UnicodeCIDFont("STSong-Light"))
    rnd = random.Random(300)
    W, H = A4
    c = canvas.Canvas(path, pagesize=A4, pageCompression=1)
    c.setTitle("Folio Text Fixture")
    c.setAuthor("Folio Test Suite")
    words = ("locality cache memory processor virtual address register pipeline "
             "instruction compiler linker program data structure algorithm").split()
    zh = "程序局部性原理缓存存储器处理器虚拟地址寄存器流水线指令编译器链接器数据结构算法"
    # chart image (color) reused on chapter pages
    chart = Image.new("RGB", (400, 260), (255, 255, 255))
    for k, col in enumerate([(220, 40, 40), (40, 160, 60), (40, 90, 220), (240, 180, 0)]):
        for x in range(30 + k * 90, 90 + k * 90):
            for y in range(240 - (k + 2) * 45, 240):
                chart.putpixel((x, y), col)
    chart_path = path + ".chart.png"
    chart.save(chart_path)
    chapters = 10
    per = pages // chapters
    for p in range(pages):
        ch = p // per
        sec = (p % per) // 10
        if p % per == 0:
            c.bookmarkPage(f"ch{ch}")
            c.addOutlineEntry(f"Chapter {ch + 1} 第{ch + 1}章", f"ch{ch}", level=0)
            c.setFont("Helvetica-Bold", 20)
            c.drawString(72, H - 90, f"Chapter {ch + 1}")
            c.setFont("STSong-Light", 16)
            c.drawString(72, H - 115, f"第{ch + 1}章 计算机系统")
            c.drawImage(chart_path, 72, H - 400, width=300, height=195)
            c.setFillColor(colors.HexColor("#1f77b4"))
            c.rect(400, H - 400, 120, 150, fill=1, stroke=0)
            c.setFillColor(colors.black)
            top = H - 420
        else:
            top = H - 72
        if p % 10 == 0 and p % per != 0:
            c.bookmarkPage(f"ch{ch}s{sec}")
            c.addOutlineEntry(f"Section {ch + 1}.{sec + 1}", f"ch{ch}s{sec}", level=1)
        y = top
        line = 0
        while y > 90:
            if line % 3 == 2:
                c.setFont("STSong-Light", 11)
                n = rnd.randint(18, 34)
                s = "".join(rnd.choice(zh) for _ in range(n))
            else:
                c.setFont("Times-Roman", 11)
                s = " ".join(rnd.choice(words) for _ in range(rnd.randint(9, 13)))
            if p == 42 and line == 0:
                c.setFont("Times-Roman", 11)
                s = "The principle of locality states that programs tend to reuse data."
            c.drawString(72, y, s)
            y -= 15
            line += 1
        # internal link: footer "Back to contents" → page 0; on page 5 a link to chapter 3
        c.setFont("Helvetica", 9)
        c.drawString(72, 50, "Back to start")
        c.linkAbsolute("start", "ch0", Rect=(72, 46, 140, 58))
        if p == 5:
            c.drawString(300, 50, "Go to Chapter 3")
            c.linkAbsolute("ch3", "ch2", Rect=(300, 46, 380, 58))
        c.showPage()
    c.save()
    os.remove(chart_path)
    _add_page_labels(path)


def _add_page_labels(path):
    """Append /PageLabels (roman i..x for the first 10 pages, then decimal from 1)
    via an incremental update of the Catalog."""
    data = open(path, "rb").read()
    import re

    root = re.search(rb"/Root (\d+) 0 R", data[data.rfind(b"trailer"):]).group(1)
    root_num = int(root)
    m = re.search(rb"\n%d 0 obj\s*(<<.*?>>)\s*endobj" % root_num, data, re.S)
    cat = m.group(1)
    cat = cat[:-2] + b" /PageLabels << /Nums [0 << /S /r >> 10 << /S /D /St 1 >> ] >> >>"
    sx = int(re.findall(rb"startxref\s+(\d+)", data)[-1])
    size = int(re.findall(rb"/Size (\d+)", data)[-1])
    off = len(data)
    upd = b"\n%d 0 obj\n" % root_num + cat + b"\nendobj\n"
    xref_off = off + len(upd)
    upd += b"xref\n0 1\n0000000000 65535 f \n%d 1\n%010d 00000 n \n" % (root_num, off + 1)
    upd += b"trailer\n<< /Size %d /Root %d 0 R /Prev %d >>\nstartxref\n%d\n%%%%EOF\n" % (size, root_num, sx, xref_off)
    with open(path, "ab") as f:
        f.write(upd)


# ---------------------------------------------------------------- rotated-offset
HELV_WIDTHS = {"A": 667, "N": 722, "C": 722, "H": 722, "O": 778, "R": 722}
HELV_ASCENT, HELV_DESCENT = 718, -207  # Helvetica AFM Ascender / Descender


def make_rotated(path):
    """3 pages, hand-written PDF so the boxes are exact.
    p1: MediaBox [100 200 712 992]
    p2: same + /Rotate 90
    p3: same + /Rotate 270 + CropBox [120 240 692 952]
    Each draws "ANCHOR" in Helvetica 12 pt at (172, 900)."""
    media = [100, 200, 712, 992]
    crop3 = [120, 240, 692, 952]
    content = b"BT /F1 12 Tf 172 900 Td (ANCHOR) Tj ET\n0 0 1 RG 100 200 612 792 re S\n"
    objs = []

    def add(b):
        objs.append(b)
        return len(objs)

    font = add(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
    stream = add(b"<< /Length %d >>\nstream\n" % len(content) + content + b"endstream")
    pages_num = len(objs) + 4  # pages object number after 3 page objects
    kids = []
    for extra in [b"", b" /Rotate 90", b" /Rotate 270 /CropBox [%d %d %d %d]" % tuple(crop3)]:
        kids.append(add(b"<< /Type /Page /Parent %d 0 R /MediaBox [%d %d %d %d]%s /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>"
                        % ((pages_num,) + tuple(media) + (extra, font, stream))))
    assert add(b"<< /Type /Pages /Count 3 /Kids [%s] >>" % b" ".join(b"%d 0 R" % k for k in kids)) == pages_num
    cat = add(b"<< /Type /Catalog /Pages %d 0 R >>" % pages_num)
    out = io.BytesIO()
    out.write(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offs = []
    for i, o in enumerate(objs, 1):
        offs.append(out.tell())
        out.write(b"%d 0 obj\n" % i + o + b"\nendobj\n")
    xref = out.tell()
    out.write(b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1))
    for o in offs:
        out.write(b"%010d 00000 n \n" % o)
    out.write(b"trailer\n<< /Size %d /Root %d 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, cat, xref))
    open(path, "wb").write(out.getvalue())

    width = sum(HELV_WIDTHS[c] for c in "ANCHOR") * 12 / 1000.0
    x0, x1 = 172.0, 172.0 + width
    top, bottom = 900 + HELV_ASCENT * 12 / 1000.0, 900 + HELV_DESCENT * 12 / 1000.0
    quad = [round(v, 3) for v in (x0, top, x1, top, x0, bottom, x1, bottom)]
    expected = {
        "note": "Quads are PDF user space (spec 3.4): unrotated, MediaBox origin NOT subtracted. "
                "x is exact (Helvetica widths), tolerance 1 pt. y uses AFM Ascender/Descender; the vertical "
                "extent of a character box depends on the PDF engine's font metrics (PDFium loose box uses "
                "FontBBox-derived 0.945/-0.224), so y tolerance is 3 pt.",
        "x_tolerance": 1.0,
        "y_tolerance": 3.0,
        "text": "ANCHOR",
        "pages": [
            {"page_index": 0, "rotate": 0, "media_box": media, "crop_box": media, "display_size": [612, 792], "quad": quad},
            {"page_index": 1, "rotate": 90, "media_box": media, "crop_box": media, "display_size": [792, 612], "quad": quad},
            {"page_index": 2, "rotate": 270, "media_box": media, "crop_box": crop3, "display_size": [712, 572], "quad": quad},
        ],
    }
    json.dump(expected, open(path.replace(".pdf", ".expected.json"), "w"), indent=2)


# ---------------------------------------------------------------- encrypted / corrupt
def make_encrypted(path):
    from reportlab.pdfgen import canvas
    from reportlab.lib.pdfencrypt import StandardEncryption

    enc = StandardEncryption("folio", ownerPassword="folio-owner", strength=128)
    c = canvas.Canvas(path, encrypt=enc)
    for i in range(3):
        c.setFont("Helvetica", 24)
        c.drawString(72, 700, f"Encrypted page {i + 1}")
        c.showPage()
    c.save()


def make_corrupt(path, src):
    data = open(src, "rb").read()
    open(path, "wb").write(data[: max(2048, len(data) // 3)])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--quick", action="store_true")
    ap.add_argument("--only", nargs="*")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    want = lambda n: not a.only or n in a.only
    p = lambda n: os.path.join(a.out, n)
    if want("rotated"):
        make_rotated(p("fixture-rotated-offset.pdf"))
    if want("encrypted"):
        make_encrypted(p("fixture-encrypted.pdf"))
    if want("text") or want("corrupt"):
        if want("text") or not os.path.exists(p("fixture-text-300.pdf")):
            make_text(p("fixture-text-300.pdf"))
        make_corrupt(p("fixture-corrupt.pdf"), p("fixture-text-300.pdf"))
    if want("scanned"):
        if a.quick:
            make_scanned(p("fixture-scanned-500.pdf"), pages=60, size=(620, 877), quality=70)
        else:
            make_scanned(p("fixture-scanned-500.pdf"))
    for f in sorted(os.listdir(a.out)):
        if f.endswith(".pdf"):
            print(f"{f}: {os.path.getsize(p(f)) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
