"""Build docs/SMARTCHARGE_Engineering_Explained.pdf from the HTML parts in this folder.

    python build.py

Pass 1 renders the document with headless Chrome and reads, from the PDF's
internal links, on which page every chapter/section starts. Pass 2 renders it
again with those page numbers in the table of contents. Then page footers and
PDF bookmarks are added with PyMuPDF.
"""
import html
import re
import subprocess
import sys
from pathlib import Path

import fitz  # PyMuPDF

HERE = Path(__file__).resolve().parent
OUT = HERE.parent / "SMARTCHARGE_Engineering_Explained.pdf"
PARTS = ["part0_head.html", "part1_ch1_4.html", "part2_ch5_6.html", "part3_ch7_8.html",
         "part4a_ch9.html", "part4b_ch9.html", "part5_ch10_11.html"]
CHROME_CANDIDATES = [
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
]
HEAD_RE = re.compile(r'<h([12]) id="([^"]+)"[^>]*>(.*?)</h\1>', re.S)


def text_of(fragment: str) -> str:
    t = re.sub(r"<[^>]+>", " ", fragment)
    return re.sub(r"\s+", " ", html.unescape(t)).strip()


def headings(src: str):
    out = []
    for level, hid, inner in HEAD_RE.findall(src):
        if hid == "toc":
            continue
        out.append((int(level), hid, text_of(inner)))
    return out


def toc_html(heads, pages):
    rows = []
    for level, hid, title in heads:
        cls = "l1" if level == 1 else "l2"
        pg = pages.get(hid, "")
        rows.append(f'<li class="{cls}"><a href="#{hid}"><span class="t">{html.escape(title)}</span>'
                    f'<span class="d"></span><span class="p">{pg}</span></a></li>')
    return "<ol>\n" + "\n".join(rows) + "\n</ol>"


def render(src: str, pdf: Path):
    page = HERE / "_full.html"
    page.write_text(src, encoding="utf-8")
    chrome = next((c for c in CHROME_CANDIDATES if Path(c).exists()), None)
    if not chrome:
        sys.exit("Chrome/Edge not found")
    if pdf.exists():
        pdf.unlink()
    subprocess.run([chrome, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                    "--run-all-compositor-stages-before-draw", f"--print-to-pdf={pdf}",
                    page.as_uri()], check=True, capture_output=True, timeout=180)
    if not pdf.exists():
        sys.exit("PDF was not produced")


def toc_pages(pdf: Path, heads):
    """Physical page (1-based) of every heading, read from the TOC links in order."""
    doc = fitz.open(pdf)
    targets = []
    for pno in range(1, min(6, doc.page_count)):  # TOC starts on page 2
        for ln in doc[pno].get_links():
            if ln.get("page", -1) >= 0 and ln.get("kind") in (fitz.LINK_GOTO, fitz.LINK_NAMED):
                targets.append(ln["page"] + 1)
    doc.close()
    if len(targets) < len(heads):
        sys.exit(f"found {len(targets)} TOC links for {len(heads)} headings")
    return {hid: targets[i] for i, (_, hid, _) in enumerate(heads)}


def finish(pdf: Path, heads, pages):
    doc = fitz.open(pdf)
    n = doc.page_count
    for i, page in enumerate(doc):
        if i == 0:
            continue  # cover
        r = page.rect
        y = r.height - 10 * 72 / 25.4
        page.insert_text((19 * 72 / 25.4, y), "SMARTCHARGE — Engineering Explained",
                         fontsize=7.5, fontname="helv", color=(0.42, 0.47, 0.53))
        label = f"Page {i + 1} of {n}"
        w = fitz.get_text_length(label, fontname="helv", fontsize=7.5)
        page.insert_text((r.width - 19 * 72 / 25.4 - w, y), label,
                         fontsize=7.5, fontname="helv", color=(0.42, 0.47, 0.53))
    outline = [[1, "Cover", 1], [1, "Contents", 2]]
    for level, hid, title in heads:
        outline.append([level, title, pages[hid]])
    doc.set_toc(outline)
    doc.set_metadata({"title": "SMARTCHARGE — Engineering Explained",
                      "subject": "Design, implementation and verification of the SMARTCHARGE smart EV wallbox",
                      "keywords": "EV charging, ESP32, Mode 2, contactor, RFID, metering, digital twin, AI",
                      "creator": "SMARTCHARGE documentation build"})
    doc.save(OUT, garbage=4, deflate=True)
    doc.close()


def main():
    src = "\n".join((HERE / p).read_text(encoding="utf-8") for p in PARTS)
    heads = headings(src)
    pass1 = HERE / "_pass1.pdf"
    render(src.replace("<!--TOC-->", toc_html(heads, {h[1]: "000" for h in heads})), pass1)
    pages = toc_pages(pass1, heads)
    pass2 = HERE / "_pass2.pdf"
    render(src.replace("<!--TOC-->", toc_html(heads, pages)), pass2)
    check = toc_pages(pass2, heads)
    if check != pages:
        print("warning: page numbers shifted between passes; re-running once")
        pages = check
        render(src.replace("<!--TOC-->", toc_html(heads, pages)), pass2)
    finish(pass2, heads, pages)
    with fitz.open(OUT) as d:
        print(f"wrote {OUT} ({d.page_count} pages, {OUT.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
