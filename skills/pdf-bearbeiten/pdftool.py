#!/usr/bin/env python3
"""pdftool: PDF helper for the family chat's Open Terminal machine.

chat.sh copies this file to /opt/chat-tools/pdftool.py inside the VM. It only
uses what the Open Terminal image ships: pypdf, WeasyPrint, poppler-utils
(pdftotext, pdfinfo) and LibreOffice. No network, no extra packages.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
import xml.etree.ElementTree as ET

from pypdf import PdfReader, PdfWriter
from pypdf.generic import (
    ArrayObject,
    BooleanObject,
    DictionaryObject,
    FloatObject,
    NameObject,
    NumberObject,
    TextStringObject,
)

PLACEHOLDER = r"\{\{\s*([^{}]+?)\s*\}\}"


def die(message: str) -> None:
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


def need(path: str) -> str:
    if not os.path.isfile(path):
        here = ", ".join(sorted(os.listdir("."))) or "(empty)"
        die(f"file not found: {path}. Files in this folder: {here}")
    return path


def run(cmd: list[str]) -> str:
    done = subprocess.run(cmd, capture_output=True, text=True)
    if done.returncode != 0:
        die(f"{cmd[0]} failed: {done.stderr.strip() or done.stdout.strip()}")
    return done.stdout


def page_numbers(spec: str | None, total: int) -> list[int]:
    """'1-3,5' -> [0, 1, 2, 4]. None means every page."""
    if not spec:
        return list(range(total))
    out: list[int] = []
    for part in spec.split(","):
        first, _, last = part.strip().partition("-")
        try:
            a = int(first)
            b = int(last) if last else a
        except ValueError:
            die(f"bad page range: {spec} (use for example 1-3,5)")
        if not 1 <= a <= b <= total:
            die(f"page range {part} is outside 1-{total}")
        out.extend(range(a - 1, b))
    return out


def writer_from(path: str) -> PdfWriter:
    writer = PdfWriter()
    writer.append(PdfReader(need(path)))
    return writer


def save(writer: PdfWriter, out: str) -> None:
    if not out.lower().endswith(".pdf"):
        die(f"output file must end in .pdf: {out}")
    with open(out, "wb") as handle:
        writer.write(handle)
    print(f"written: {os.path.abspath(out)} ({len(writer.pages)} pages)")


# --- read -------------------------------------------------------------------

def cmd_info(args: argparse.Namespace) -> None:
    reader = PdfReader(need(args.pdf))
    fields = reader.get_fields() or {}
    text = run(["pdftotext", "-l", "3", args.pdf, "-"]).strip()
    print(f"pages: {len(reader.pages)}")
    print(f"form fields: {len(fields)}")
    print(f"encrypted: {reader.is_encrypted}")
    if text:
        print("text layer: yes")
    else:
        print("text layer: NO - this is a scan. Its text cannot be read here (no OCR).")


def cmd_text(args: argparse.Namespace) -> None:
    cmd = ["pdftotext", "-layout"]
    if args.pages:
        total = len(PdfReader(need(args.pdf)).pages)
        nums = page_numbers(args.pages, total)
        cmd += ["-f", str(nums[0] + 1), "-l", str(nums[-1] + 1)]
    text = run(cmd + [need(args.pdf), "-"])
    if not text.strip():
        die("no text found - the PDF is a scan (no OCR available here).")
    print(text)


# --- pages ------------------------------------------------------------------

def cmd_merge(args: argparse.Namespace) -> None:
    writer = PdfWriter()
    for path in args.inputs:
        writer.append(PdfReader(need(path)))
    save(writer, args.out)


def cmd_pages(args: argparse.Namespace) -> None:
    reader = PdfReader(need(args.pdf))
    writer = PdfWriter()
    for number in page_numbers(args.range, len(reader.pages)):
        writer.add_page(reader.pages[number])
    save(writer, args.out)


def cmd_rotate(args: argparse.Namespace) -> None:
    if args.degrees % 90:
        die("degrees must be 90, 180 or 270")
    writer = writer_from(args.pdf)
    for number in page_numbers(args.pages, len(writer.pages)):
        writer.pages[number].rotate(args.degrees)
    save(writer, args.out)


# --- forms ------------------------------------------------------------------

def cmd_fields(args: argparse.Namespace) -> None:
    fields = PdfReader(need(args.pdf)).get_fields() or {}
    if not fields:
        print("no form fields in this PDF")
        return
    for name, field in fields.items():
        kind = {"/Tx": "text", "/Btn": "checkbox/button", "/Ch": "choice"}.get(
            str(field.get("/FT")), str(field.get("/FT"))
        )
        print(f"{name!r}: {kind}, value={field.get('/V')!r}")


def cmd_fill(args: argparse.Namespace) -> None:
    try:
        with open(need(args.values), encoding="utf-8") as handle:
            values = json.load(handle)
    except json.JSONDecodeError as error:
        die(f"{args.values} is not valid JSON: {error}")
    if not isinstance(values, dict):
        die('the values file must be a JSON object: {"field name": "text", ...}')
    known = PdfReader(need(args.pdf)).get_fields() or {}
    if not known:
        die("this PDF has no form fields. Use add-fields first, or make a new PDF.")
    unknown = [name for name in values if name not in known]
    writer = writer_from(args.pdf)
    use = {k: str(v) for k, v in values.items() if k in known}
    # add-fields names repeats "Datum_2", "Datum_3": they get the value of "Datum"
    # unless the values file names them itself.
    for name in known:
        base = re.sub(r"_\d+$", "", name)
        if name not in use and base != name and base in use:
            use[name] = use[base]
    for page in writer.pages:
        if "/Annots" in page:
            writer.update_page_form_field_values(page, use, auto_regenerate=False)
    writer.set_need_appearances_writer(True)
    save(writer, args.out)
    print(f"filled: {len(use)} of {len(known)} fields")
    left = [name for name in known if name not in use]
    if left:
        print("left empty: " + ", ".join(repr(n) for n in left))
    if unknown:
        print("NOT FOUND (no field with this name): " + ", ".join(repr(n) for n in unknown))


def placeholder_boxes(pdf: str, pattern: str) -> list[tuple[int, str, float, float, float, float]]:
    """(page index, name, x0, top, x1, bottom) per placeholder, top-left origin."""
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "boxes.html")
        run(["pdftotext", "-bbox-layout", pdf, out])
        # pdftotext writes this file itself and escapes the PDF's text, so it
        # carries no entity definitions from the PDF.
        root = ET.parse(out).getroot()
    found: list[tuple[int, str, float, float, float, float]] = []
    pages = [el for el in root.iter() if el.tag.endswith("}page") or el.tag == "page"]
    for index, page in enumerate(pages):
        for line in page.iter():
            if not (line.tag.endswith("}line") or line.tag == "line"):
                continue
            words = [w for w in line.iter() if w.tag.endswith("}word") or w.tag == "word"]
            text, spans = "", []
            for word in words:
                if text:
                    text += " "
                spans.append((len(text), len(text) + len(word.text or ""), word))
                text += word.text or ""
            for match in re.finditer(pattern, text):
                hit = [w for a, b, w in spans if a < match.end() and b > match.start()]
                if not hit:
                    continue
                name = match.group(1) if match.groups() else match.group(0)
                found.append((
                    index,
                    name.strip(),
                    min(float(w.get("xMin")) for w in hit),
                    min(float(w.get("yMin")) for w in hit),
                    max(float(w.get("xMax")) for w in hit),
                    max(float(w.get("yMax")) for w in hit),
                ))
    return found


def cmd_add_fields(args: argparse.Namespace) -> None:
    boxes = placeholder_boxes(need(args.pdf), args.pattern)
    if not boxes:
        die(
            "no placeholders found. Mark each spot in the document as {{field name}} "
            "(on one line), convert it to PDF again, then run add-fields."
        )
    writer = writer_from(args.pdf)
    root = writer._root_object
    form = root.get("/AcroForm")
    if form is None:
        form = DictionaryObject()
        root[NameObject("/AcroForm")] = writer._add_object(form)
    else:
        form = form.get_object()
    if "/Fields" not in form:
        form[NameObject("/Fields")] = ArrayObject()
    font = DictionaryObject({
        NameObject("/Type"): NameObject("/Font"),
        NameObject("/Subtype"): NameObject("/Type1"),
        NameObject("/BaseFont"): NameObject("/Helvetica"),
        NameObject("/Encoding"): NameObject("/WinAnsiEncoding"),
    })
    form[NameObject("/DR")] = DictionaryObject({
        NameObject("/Font"): DictionaryObject({NameObject("/Helv"): writer._add_object(font)})
    })
    form[NameObject("/DA")] = TextStringObject("/Helv 0 Tf 0 g")
    form[NameObject("/NeedAppearances")] = BooleanObject(True)

    used = {str(f.get_object().get("/T")) for f in form["/Fields"]}
    made: list[str] = []
    for index, name, x0, top, x1, bottom in boxes:
        page = writer.pages[index]
        if page.get("/Rotate", 0) % 360:
            die(f"page {index + 1} is rotated; add-fields only works on unrotated pages.")
        box = page.mediabox
        unique, count = name, 1
        while unique in used:
            count += 1
            unique = f"{name}_{count}"
        used.add(unique)
        x1 = max(x1, x0 + args.min_width)
        rect = [
            float(box.left) + x0 - 1,
            float(box.top) - bottom - 1,
            float(box.left) + x1 + 1,
            float(box.top) - top + 1,
        ]
        field = DictionaryObject({
            NameObject("/Type"): NameObject("/Annot"),
            NameObject("/Subtype"): NameObject("/Widget"),
            NameObject("/FT"): NameObject("/Tx"),
            NameObject("/T"): TextStringObject(unique),
            NameObject("/V"): TextStringObject(""),
            NameObject("/F"): NumberObject(4),
            NameObject("/Rect"): ArrayObject(FloatObject(round(v, 2)) for v in rect),
            NameObject("/DA"): TextStringObject("/Helv 0 Tf 0 g"),
            NameObject("/MK"): DictionaryObject({
                NameObject("/BG"): ArrayObject([FloatObject(1), FloatObject(1), FloatObject(1)])
            }),
            NameObject("/P"): page.indirect_reference,
        })
        ref = writer._add_object(field)
        if "/Annots" not in page:
            page[NameObject("/Annots")] = ArrayObject()
        page["/Annots"].append(ref)
        form["/Fields"].append(ref)
        made.append(f"{unique!r} (page {index + 1})")
    save(writer, args.out)
    print(f"form fields added: {len(made)}")
    for line in made:
        print("  " + line)


# --- create -----------------------------------------------------------------

def cmd_from_office(args: argparse.Namespace) -> None:
    source = os.path.abspath(need(args.source))
    with tempfile.TemporaryDirectory() as tmp:
        work = source
        if source.lower().endswith((".dotx", ".dotm")):
            # LibreOffice opens templates as "new document"; convert a .docx copy.
            work = os.path.join(tmp, os.path.splitext(os.path.basename(source))[0] + ".docx")
            with zipfile.ZipFile(source) as zin, zipfile.ZipFile(work, "w", zipfile.ZIP_DEFLATED) as zout:
                for item in zin.infolist():
                    data = zin.read(item.filename)
                    if item.filename == "[Content_Types].xml":
                        data = data.replace(
                            b"wordprocessingml.template.main+xml", b"wordprocessingml.document.main+xml"
                        ).replace(b"template.macroEnabledTemplate.main+xml", b"document.macroEnabled.main+xml")
                    zout.writestr(item, data)
        profile = os.path.join(tmp, "profile")
        run([
            "soffice", f"-env:UserInstallation=file://{profile}", "--headless",
            "--convert-to", "pdf", "--outdir", tmp, work,
        ])
        made = os.path.join(tmp, os.path.splitext(os.path.basename(work))[0] + ".pdf")
        if not os.path.isfile(made):
            die("LibreOffice produced no PDF for this file.")
        shutil.copyfile(made, args.out)
    print(f"written: {os.path.abspath(args.out)} ({len(PdfReader(args.out).pages)} pages)")


def cmd_from_html(args: argparse.Namespace) -> None:
    from weasyprint import HTML

    HTML(filename=need(args.html)).write_pdf(args.out, pdf_forms=args.forms)
    reader = PdfReader(args.out)
    print(f"written: {os.path.abspath(args.out)} ({len(reader.pages)} pages, "
          f"{len(reader.get_fields() or {})} form fields)")


def main() -> None:
    parser = argparse.ArgumentParser(prog="pdftool", description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("info", help="pages, form fields, whether the PDF has readable text")
    p.add_argument("pdf"); p.set_defaults(run=cmd_info)

    p = sub.add_parser("text", help="print the text, layout preserved")
    p.add_argument("pdf"); p.add_argument("--pages", help="for example 1-3"); p.set_defaults(run=cmd_text)

    p = sub.add_parser("merge", help="join several PDFs into one")
    p.add_argument("out"); p.add_argument("inputs", nargs="+"); p.set_defaults(run=cmd_merge)

    p = sub.add_parser("pages", help="keep only some pages, in the given order")
    p.add_argument("pdf"); p.add_argument("out"); p.add_argument("range", help="for example 1-3,5")
    p.set_defaults(run=cmd_pages)

    p = sub.add_parser("rotate", help="rotate pages clockwise")
    p.add_argument("pdf"); p.add_argument("out"); p.add_argument("degrees", type=int)
    p.add_argument("--pages", help="default: all"); p.set_defaults(run=cmd_rotate)

    p = sub.add_parser("fields", help="list the form fields and their values")
    p.add_argument("pdf"); p.set_defaults(run=cmd_fields)

    p = sub.add_parser("fill", help="fill form fields from a JSON file {name: text}")
    p.add_argument("pdf"); p.add_argument("out"); p.add_argument("values"); p.set_defaults(run=cmd_fill)

    p = sub.add_parser("add-fields", help="turn every {{name}} mark in a PDF into a fillable text field")
    p.add_argument("pdf"); p.add_argument("out")
    p.add_argument("--pattern", default=PLACEHOLDER, help="regex; group 1 is the field name")
    p.add_argument("--min-width", type=float, default=0, help="minimum field width in points")
    p.set_defaults(run=cmd_add_fields)

    p = sub.add_parser("from-office", help="convert Word/Excel/PowerPoint/ODF to PDF, same look")
    p.add_argument("source"); p.add_argument("out"); p.set_defaults(run=cmd_from_office)

    p = sub.add_parser("from-html", help="make a PDF from an HTML file (CSS supported)")
    p.add_argument("html"); p.add_argument("out")
    p.add_argument("--forms", action="store_true", help="turn <input>/<textarea> into fillable fields")
    p.set_defaults(run=cmd_from_html)

    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
