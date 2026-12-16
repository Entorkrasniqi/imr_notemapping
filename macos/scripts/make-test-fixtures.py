#!/usr/bin/env python3
"""Regenerates the Word / PowerPoint / EPUB fixtures in NoteMapTests/Fixtures.

These are real files written by real tools, so the zip reader, the Word
importer and Quick Look are tested against what other software produces, not
against files this project wrote itself.

    python3 -m venv /tmp/fixture-venv
    /tmp/fixture-venv/bin/pip install python-docx python-pptx
    /tmp/fixture-venv/bin/python macos/scripts/make-test-fixtures.py
"""
import base64
import os
import struct
import zipfile
import zlib

from docx import Document
from pptx import Presentation

OUT = os.path.join(os.path.dirname(__file__), "..", "NoteMapTests", "Fixtures")
os.makedirs(OUT, exist_ok=True)


def png(width=8, height=8, color=(0, 94, 218)):
    """A tiny solid-colour PNG."""
    raw = b"".join(b"\x00" + bytes(color) * width for _ in range(height))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )


# --- Word -----------------------------------------------------------------
doc = Document()
doc.add_heading("Quarterly Research Notes", level=1)
paragraph = doc.add_paragraph("This paragraph has ")
paragraph.add_run("bold text").bold = True
paragraph.add_run(" and ")
paragraph.add_run("italic text").italic = True
paragraph.add_run(", followed by an ordinary sentence about sampling methods.")
doc.add_heading("Findings", level=2)
doc.add_paragraph("Responses rose in every cohort.", style="List Bullet")
doc.add_paragraph("Attrition stayed under two percent.", style="List Bullet")
table = doc.add_table(rows=2, cols=2)
table.cell(0, 0).text = "Cohort"
table.cell(0, 1).text = "Rate"
table.cell(1, 0).text = "Spring"
table.cell(1, 1).text = "41%"
doc.save(os.path.join(OUT, "sample.docx"))

# --- PowerPoint -----------------------------------------------------------
deck = Presentation()
first = deck.slides.add_slide(deck.slide_layouts[0])
first.shapes.title.text = "Sampling Methods"
first.placeholders[1].text = "A short introduction"
second = deck.slides.add_slide(deck.slide_layouts[1])
second.shapes.title.text = "Why it matters"
body = second.placeholders[1].text_frame
body.text = "Representative samples"
body.add_paragraph().text = "Cheaper than a census"
second.notes_slide.notes_text_frame.text = "Mention the 2019 study."
deck.save(os.path.join(OUT, "sample.pptx"))

# --- EPUB -----------------------------------------------------------------
XHTML = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>{title}</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
<body>{body}</body></html>"""

CHAPTER_ONE = """<h1>Chapter One</h1>
<p>It was the best of times. This is the first chapter of the sample book, long enough to wrap across a couple of lines in the reader.</p>
<p><img src="images/dot.png" alt="a blue square" width="48" height="48"/></p>
<p id="js">script did not run</p>
<script type="text/javascript">document.getElementById('js').textContent = 'SCRIPT RAN';</script>
<p><a href="Chapter%20Two.xhtml">Go to chapter two</a> &#183; <a href="https://example.com/outside">an outside link</a></p>
<p><img src="https://tracker.invalid/pixel.png" alt="remote"/></p>"""

CHAPTER_TWO = """<h1>Chapter Two</h1><p>The second chapter&#160;has a non-breaking space in its text, which strict XML would reject if written as an entity.</p>"""
CHAPTER_THREE = """<h1>Chapter Three</h1><p>Final words.</p>"""
CSS = "body { font-family: Georgia, serif; line-height: 1.5; margin: 1em; } h1 { color: #7c2d12; }"

CONTAINER = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"""


def write_epub(name, epub3):
    path = os.path.join(OUT, name)
    version = "3.0" if epub3 else "2.0"
    nav_item = '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>' if epub3 else ""
    ncx_item = "" if epub3 else '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
    spine_toc = "" if epub3 else ' toc="ncx"'
    opf = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="{version}" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>The Sample Book</dc:title><dc:identifier id="id">sample-1</dc:identifier><dc:language>en</dc:language></metadata>
<manifest>
{nav_item}{ncx_item}
<item id="c1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
<item id="c2" href="Chapter%20Two.xhtml" media-type="application/xhtml+xml"/>
<item id="c3" href="chapter3.xhtml" media-type="application/xhtml+xml"/>
<item id="css" href="style.css" media-type="text/css"/>
<item id="dot" href="images/dot.png" media-type="image/png"/>
</manifest>
<spine{spine_toc}><itemref idref="c1"/><itemref idref="c2"/><itemref idref="c3" linear="no"/></spine>
</package>"""
    nav = """<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
<body><nav epub:type="toc"><ol>
<li><a href="chapter1.xhtml">Chapter One: The&#160;Beginning</a></li>
<li><a href="Chapter%20Two.xhtml#start">Chapter Two</a></li>
</ol></nav></body></html>"""
    ncx = """<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><navMap>
<navPoint id="n1" playOrder="1"><navLabel><text>Old Chapter One</text></navLabel><content src="chapter1.xhtml"/></navPoint>
<navPoint id="n2" playOrder="2"><navLabel><text>Old Chapter Two</text></navLabel><content src="Chapter%20Two.xhtml"/></navPoint>
</navMap></ncx>"""
    with zipfile.ZipFile(path, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", CONTAINER, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        if epub3:
            z.writestr("OEBPS/nav.xhtml", nav, compress_type=zipfile.ZIP_DEFLATED)
        else:
            z.writestr("OEBPS/toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/chapter1.xhtml", XHTML.format(title="One", body=CHAPTER_ONE), compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/Chapter Two.xhtml", XHTML.format(title="Two", body=CHAPTER_TWO), compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/chapter3.xhtml", XHTML.format(title="Three", body=CHAPTER_THREE), compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/style.css", CSS, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("OEBPS/images/dot.png", png(), compress_type=zipfile.ZIP_STORED)


write_epub("sample.epub", epub3=True)
write_epub("sample-ncx.epub", epub3=False)
print("wrote", sorted(os.listdir(OUT)))
