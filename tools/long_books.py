#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Makes whole books for tests/long out of plain texts from Project Gutenberg.

    python tools/long_books.py TEXTS OUT [name ...]

TEXTS is a folder with pg<number>.txt files somewhere below it, and tatoeba/hin.tsv.bz2
for the Hindi one. OUT must be outside this repository: the books don't belong in it.
Prints one line per book: name, words, chapters, bytes. The same texts give the same files.
"""
import bz2
import glob
import html
import os
import re
import sys
import zipfile

ROMAN = r"[IVXLC]+"
CHAPTER = rf"^(chapter|letter) +({ROMAN}|\d+|[a-z-]+)\b"

# texts: Gutenberg numbers, joined as volumes. head: what a heading looks like (first line
# of a paragraph). one: the whole book in one file. verse: lines stay lines. back: words of
# made-up pages after the end. flat: all paragraphs of the one file side by side, as
# converted texts have them, without a box for each chapter.
# head None: no chapters.
BOOKS = {
    "novel_long": dict(texts=[514], lang="en", head=CHAPTER, one=True, back=4000),
    "novel_flat": dict(texts=[1228], lang="en", head=CHAPTER, one=True, flat=True),
    "novel_chapters": dict(texts=[1400], lang="en", head=CHAPTER),
    "novel_middling": dict(texts=[84], lang="en", head=CHAPTER, back=2500),
    "novel_letters": dict(texts=[345], lang="en", head=CHAPTER),
    "stories": dict(texts=[1661], lang="en", head=rf"^{ROMAN}\. [A-Z][A-Z -]{{6,}}"),
    "songs": dict(texts=[40392], lang="hu", head=None, verse=True, group=6),
    "volumes": dict(texts=[1400, 98, 1342, 1228], lang="en", back=9000, head=CHAPTER),
    "one_file_es": dict(texts=[44584], lang="es", head=rf"^cap[ií]tulo +({ROMAN}|primero)", one=True),
    "sections_de": dict(texts=[65661], lang="de", head=r"^[A-ZÄÖÜ][^.,;:!?»«]{4,48}[.?!]?$", every=800),
    "greek": dict(texts=[27760], lang="el", head=r"^(ΜΕΡΟΣ|ΠΡΟΛΕΓΟΜΕΝΑ)"),
    "hindi": dict(texts=[], lang="hi"),
    "no_chapters": dict(texts=[217], lang="en", head=None, one=True),
}


def read_text(folder, number):
    found = glob.glob(os.path.join(folder, "**", "pg%d.txt" % number), recursive=True)
    if not found:
        sys.exit("pg%d.txt isn't there" % number)
    text = open(found[0], encoding="utf-8-sig", errors="replace").read().replace("\r", "")
    start = re.search(r"\*\*\* ?START OF.*?\*\*\*", text, re.S)
    end = re.search(r"\*\*\* ?END OF", text)
    return text[start.end() if start else 0:end.start() if end else None]


def chapters_of(text, head, every):
    """[title, paragraphs] in order. A heading soon after another belongs to a list of contents."""
    paragraphs = [p.strip("\n") for p in re.split(r"\n[ \t]*\n+", text) if p.strip()]
    found, words = [["", []]], 0
    for p in paragraphs:
        first = p.strip().split("\n")[0].strip(" _")
        if head and re.search(head, first, re.I if head.startswith("^(") or "cap" in head else 0) and len(p) < 160:
            if words < every and len(found) > 1:
                title, short = found.pop()
                found[-1][1].extend([title] + short)
            found.append([" ".join(p.replace("_", "").split())[:90], []])
            words = 0
        else:
            found[-1][1].append(p)
            words += len(p.split())
    if words < every and len(found) > 1:
        found[-2][1].extend(found.pop()[1])
    return found


def verses_of(text, group):
    """A chapter for every few stanzas, called by its first line, as in a book of poems."""
    stanzas = [p.strip("\n") for p in re.split(r"\n[ \t]*\n+", text) if p.strip()]
    return [[stanzas[i].strip().split("\n")[0][:60], stanzas[i:i + group]] for i in range(0, len(stanzas), group)]


def hindi(folder):
    path = os.path.join(folder, "tatoeba", "hin.tsv.bz2")
    lines = bz2.open(path, "rt", encoding="utf-8").read().strip().split("\n")
    sentences = [line.split("\t")[2] for line in lines]
    chapters, at, number = [], 0, 1
    while at < len(sentences):
        size = 150 + 97 * number % 700
        part = sentences[at:at + size]
        chapters.append(["अध्याय %d" % number, [" ".join(part[i:i + 6]) for i in range(0, len(part), 6)]])
        at, number = at + size, number + 1
    return chapters


def back_matter(chapters, count):
    """Notes and an index as long as asked for, out of the book's own words."""
    words = [w.strip(".,;:!?\"'()“”_—") for _, ps in chapters for p in ps[:3] for w in p.split()]
    words = sorted({w for w in words if len(w) > 5})
    notes = ["%d. %s" % (i + 1, " ".join(p.split()[:40])) for i, p in
             enumerate(q for _, ps in chapters for q in ps[5:9])][:count // 80]
    index = ["%s, %d, %d" % (w, 7 + i * 3 % 400, 11 + i * 7 % 430) for i, w in enumerate(words)][:count // 6]
    return [["Notes", notes], ["Index", index]]


def body(title, paragraphs, verse, level):
    out = ["<h%d>%s</h%d>" % (level, html.escape(title), level)] if title else []
    for p in paragraphs:
        text = html.escape(p.strip())
        text = re.sub(r"_([^_]+)_", r"<i>\1</i>", text)
        lines = [line.strip() for line in text.split("\n")]
        out.append("<p>%s</p>" % ("<br/>" if verse else " ").join(lines))
    return "\n".join(out)


PAGE = ('<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>-</title>'
        "<style>p { margin: 0; text-indent: 1.2em } h1, h2 { text-align: center; margin: 1.5em 0 }"
        " .c { page-break-before: always }</style></head><body>%s</body></html>")


def make(folder, name, out):
    book = BOOKS[name]
    if name == "hindi":
        volumes = [hindi(folder)]
    elif book.get("group"):
        volumes = [verses_of(read_text(folder, n), book["group"]) for n in book["texts"]]
    else:
        volumes = [chapters_of(read_text(folder, n), book["head"], book.get("every", 300)) for n in book["texts"]]
    if book.get("back"):
        volumes[-1] += back_matter(volumes[0], book["back"])

    files, points, number = [], [], 0
    whole = []
    for v, chapters in enumerate(volumes):
        children = []
        for c, (title, paragraphs) in enumerate(chapters):
            number += 1
            text = body(title, paragraphs, book.get("verse"), 2)
            if len(volumes) > 1 and c == 0:
                text = "<h1>Volume %d</h1>%s" % (v + 1, text)
            anchor = "c%d" % number
            if book.get("flat"):
                whole.append(text.replace("<h2>", '<h2 class="c" id="%s">' % anchor, 1))
            else:
                whole.append('<div class="c" id="%s">%s</div>' % (anchor, text))
            place = "all.html#" + anchor if book.get("one") else anchor + ".html"
            if not book.get("one"):
                files.append((anchor + ".html", PAGE % text))
            if title or c == 0 and len(volumes) > 1:
                children.append((title or "Beginning", place))
        first = "all.html" if book.get("one") else "c%d.html" % (number - len(chapters) + 1)
        points.append(("Volume %d" % (v + 1), first, children))
    if book.get("one"):
        files = [("all.html", PAGE % "\n".join(whole))]

    order = 0

    def point(title, place, inner=""):
        nonlocal order
        order += 1
        return ('<navPoint id="n%d" playOrder="%d"><navLabel><text>%s</text></navLabel><content src="%s"/>%s</navPoint>'
                % (order, order, html.escape(title), place, inner))

    nav = ""
    if book.get("head") or name != "no_chapters":
        for title, place, children in points:
            inner = "".join(point(*child) for child in children)
            nav += point(title, place, inner) if len(points) > 1 else inner
    ncx = ('<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/>'
           "<docTitle><text>%s</text></docTitle><navMap>%s</navMap></ncx>" % (name, nav))
    items = "".join('<item id="f%d" href="%s" media-type="application/xhtml+xml"/>' % (i, f) for i, (f, _) in
                    enumerate(files))
    spine = "".join('<itemref idref="f%d"/>' % i for i in range(len(files)))
    opf = ('<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Long book %s</dc:title><dc:creator>Test'
           '</dc:creator><dc:language>%s</dc:language><dc:identifier id="id">%s</dc:identifier></metadata><manifest>'
           '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>%s</manifest><spine toc="ncx">%s'
           "</spine></package>" % (name, book["lang"], name, items, spine))
    container = ('<?xml version="1.0"?><container version="1.0" '
                 'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>'
                 "</container>")
    path = os.path.join(out, name + ".epub")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        def add(filename, data, how=zipfile.ZIP_DEFLATED):
            z.writestr(zipfile.ZipInfo(filename, (2024, 1, 1, 0, 0, 0)), data, how)
        add("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        add("META-INF/container.xml", container)
        add("book.opf", opf)
        add("toc.ncx", ncx)
        for filename, data in files:
            add(filename, data)
    sizes = [sum(len(p.split()) for p in ps) for chapters in volumes for _, ps in chapters]
    print("%-15s %7d words %4d chapters of %d to %d, %8d bytes" % (name, sum(sizes), len(sizes), min(sizes),
                                                                  max(sizes), os.path.getsize(path)))


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    texts, out = sys.argv[1:3]
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if os.path.normcase(os.path.abspath(out)).startswith(os.path.normcase(repo)):
        sys.exit("not into the repository")
    os.makedirs(out, exist_ok=True)
    for name in sys.argv[3:] or BOOKS:
        make(texts, name, out)


if __name__ == "__main__":
    main()
