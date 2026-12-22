---
name: word-vorlage-ausfuellen
description: Fill the placeholders of an uploaded Word template (.docx or .dotx) and return a .docx that looks exactly like the template. Use whenever the user uploads a Word template or form and wants it filled in, completed or written as a Word file. Word-Vorlage ausfüllen, Platzhalter ersetzen, als Word-Dokument ausgeben.
---

# Fill a Word template without changing its look

Never build a new document and never retype the template. Open the uploaded
file, replace only the placeholder text, save it under a new name. Layout,
fonts, tables, headers and logos then stay exactly as they are.

You need the code interpreter (Python). If you have no tool that runs code, tell
the user to switch on "Code Interpreter" in the + menu of the message box and
ask again. Do not answer with plain text instead of the file.

## Steps

1. Run the helper below exactly as written (do not write your own replacement
   code and do not rewrite whole table cells), then `show("/mnt/uploads/<template>")` to print
   every paragraph that contains a placeholder (text in `[...]`, `<<...>>`,
   `{{...}}` or similar). Use `os.listdir("/mnt/uploads")` for the file names.
2. Read the user's source material. For each placeholder write the final text.
   Follow the instruction inside the placeholder. Do not invent facts: where the
   source says nothing, keep the placeholder and list it for the user.
3. Call `fill(template, output, values)`. Each key is the complete placeholder
   exactly as printed, brackets included; each value is the replacement.
   Use "\n" inside a value for a line break. A placeholder that occurs several
   times (for example `[X]` or a date) needs a different text each time: give a
   list of values, one per occurrence in document order. A plain string is put
   into every occurrence.
4. Tell the user where the file is and list the placeholders that were left
   open or not found. The file lives in the code interpreter's file store in
   the user's browser: they open the "+" next to the chat's tab at the top of
   the chat, choose "Files" ("Dateien") and download it there. Do not call
   `display_file` or any other file tool on `/mnt/uploads` paths; those tools
   only know server files and will fail.

If `execute_code` returns "Client session disconnected", the user's browser tab
lost its connection (tab in the background, device asleep, page reloaded). Stop
retrying, tell the user to keep the chat tab open in the foreground and to send
"weiter".

## Helper

```python
import io, os, re, zipfile
from docx import Document

def _open(path):
    data = open(path, "rb").read()
    if path.lower().endswith((".dotx", ".dotm")):   # python-docx refuses templates
        src, out = zipfile.ZipFile(io.BytesIO(data)), io.BytesIO()
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
            for item in src.infolist():
                blob = src.read(item.filename)
                if item.filename == "[Content_Types].xml":
                    blob = blob.replace(b"template.main+xml", b"document.main+xml")
                dst.writestr(item, blob)
        data = out.getvalue()
    return Document(io.BytesIO(data))

def _paragraphs(doc):
    def walk(parent):
        yield from parent.paragraphs
        for table in parent.tables:
            for row in table.rows:
                for cell in row.cells:
                    yield from walk(cell)
    yield from walk(doc)
    for section in doc.sections:
        for part in (section.header, section.footer):
            yield from walk(part)

def _replace(paragraph, key, value):
    """Replace key even when Word split it over several runs; keeps the formatting."""
    runs = paragraph.runs
    start = "".join(r.text for r in runs).find(key)
    if start < 0:
        return False
    end, pos, first = start + len(key), 0, True
    for run in runs:
        text = run.text
        a, b = pos, pos + len(text)
        pos = b
        if b <= start or a >= end:
            continue
        run.text = text[: max(start - a, 0)] + (value if first else "") + text[min(end, b) - a :]
        first = False
    return True

def show(template, pattern=r"\[[^\]]+\]|<<.+?>>|\{\{.+?\}\}"):
    counts = {}
    for p in _paragraphs(_open(template)):
        for match in re.findall(pattern, p.text):
            counts[match] = counts.get(match, 0) + 1
    for match, n in counts.items():
        print(repr(match), f"(occurs {n} times, in this order)" if n > 1 else "")

def fill(template, output, values):
    doc, found = _open(template), set()
    queues = {k: list(v) for k, v in values.items() if isinstance(v, (list, tuple))}
    for p in _paragraphs(doc):
        for key, value in values.items():
            while key in "".join(r.text for r in p.runs):
                if key in queues:
                    if not queues[key]:
                        break          # more occurrences than values: leave the rest
                    value = queues[key].pop(0)
                _replace(p, key, value)
                found.add(key)
    if not output.lower().endswith(".docx"):
        output += ".docx"
    doc.save(output)
    print("saved:", output)
    print("not found:", [k for k in values if k not in found])
```

## Limits

- A placeholder inside a text box, a content control or a hyperlink is not
  reached. `fill` reports it as "not found"; tell the user to fill it by hand.
- A replacement takes the formatting of the placeholder's first character.
