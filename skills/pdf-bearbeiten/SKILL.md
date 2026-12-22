---
name: pdf-bearbeiten
description: Read, compare, merge, split, rotate, fill and create PDF files, including fillable PDF forms made from a Word template. Use whenever the user uploads a PDF or asks for a PDF as result. PDF lesen, vergleichen, zusammenfügen, teilen, drehen, Formular ausfüllen, ausfüllbares PDF-Formular erstellen, Word in PDF umwandeln.
---

# Work on PDF files with pdftool

All PDF work goes through `pdftool.py`, a script that is part of this skill.
Before the first command, fetch it into the working folder with this one line
(it does nothing if the script is already there):

    [ -f skills/pdf-bearbeiten/pdftool.py ] || owui skills get pdf-bearbeiten

Then every command is:

    python3 skills/pdf-bearbeiten/pdftool.py <command> ...

Do not write your own PDF code and never build a PDF by hand. Do not retype
the script. Do not try to install packages; there is no network.

If you have no tool that runs shell commands, stop and tell the user: "Bitte
oben im Chat den Rechner auswählen und noch einmal fragen." If the fetch line
prints an error, stop and show the user that error. Do not continue without
the script.

The uploaded files are in the current working folder (`ls`). Write results
there too. Put file names with spaces in quotes.

## Commands

| Goal | Command |
|---|---|
| What is this PDF? | `info file.pdf` |
| Read the text | `text file.pdf` (optional `--pages 1-3`) |
| Join files | `merge out.pdf a.pdf b.pdf` |
| Keep some pages | `pages in.pdf out.pdf 1-3,5` |
| Rotate | `rotate in.pdf out.pdf 90` (optional `--pages 2`) |
| List form fields | `fields form.pdf` |
| Fill a form | `fill form.pdf out.pdf values.json` |
| Word/Excel to PDF, same look | `from-office source.docx out.pdf` (also .dotx, .xlsx, .pptx) |
| Marks to form fields | `add-fields in.pdf out.pdf` |
| New PDF from HTML | `from-html page.html out.pdf` (add `--forms` for fillable inputs) |

`values.json` is a JSON object: `{"field name": "text", ...}`, names exactly as
`fields` prints them. Read what `fill` prints: "NOT FOUND" and "left empty"
must be reported to the user or fixed.

## Recipes

**Compare two PDFs:** run `text` on both, compare the text yourself, and list
the differences in a table. If `info` says "text layer: NO", the PDF is a scan:
say that its text cannot be read here and stop.

**Fillable PDF form that looks like the original document:** this needs the
Word file (.docx or .dotx), not only a PDF.
1. In a copy of the Word file, replace each variable text (names, dates, file
   numbers) with a mark `{{Feldname}}`. Change nothing else. If the skill
   `word-vorlage-ausfuellen` is available, use its helper for that.
2. `from-office copy.docx vorlage.pdf`
3. `add-fields vorlage.pdf formular.pdf` and check that the number of fields
   printed matches the number of marks you set. A mark that is missing was
   split over two lines: shorten its name and repeat from step 2.
4. Optional test: `fill formular.pdf test.pdf values.json` with invented values
   such as "Klaus Muster".

If the user has only a PDF, text in it cannot be changed here. Say so, and
offer to rebuild the page with `from-html --forms` (it will look similar, not
identical) or ask for the Word file.

**New PDF from scratch:** write a complete HTML file (UTF-8, CSS, `@page { size:
A4; margin: 2cm }`), then `from-html`. With `--forms`, every `<input name="...">`
and `<textarea name="...">` becomes a fillable field.

## When you are done

Name the result file and tell the user it is in the file list of the Rechner
(Dateien) for download. If you have a `display_file` tool, call it once with
the result's path. Never say a file exists unless a command printed
"written: ...".
