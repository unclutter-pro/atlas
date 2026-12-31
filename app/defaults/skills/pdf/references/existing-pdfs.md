# Working with Existing PDFs

Operations on PDFs that already exist: merge, split, reorder, rotate, watermark, n-up, encrypt, render to images. For reading text or running OCR use the `document-parse` skill. For filling PDF forms use [forms.md](forms.md).

**Toolchain**:

- **Typst** (`pdf-pages` helper) for every page-level operation. Typst embeds source pages with `image("in.pdf", page: n)` and writes a new PDF.
- **pypdf** only where Typst can't help: password protection / decryption and AcroForm filling. `pdf-pages` also uses it to count pages.

Don't reach for qpdf, pdftk, pdf-lib or reportlab. They are not installed.

## What survives a `pdf-pages` run

These results were tested with Typst 0.15 on Typst-made pages and on a commercial government form:

| Kept | Lost |
|---|---|
| Page size per page (A4, Letter and landscape pages mixed in one file) | Links and other annotations |
| Vector content (no rasterization; file size stays about the same) | Bookmarks / outline |
| Embedded fonts. Text stays selectable, and `pdftotext` output matches the original | AcroForm fields **and their filled values** |
| Source `/Rotate` (pages look as they did in a viewer) | Document metadata, attachments (Factur-X XML!), tags, PDF/A status |

Pick another route when the dropped parts matter:

- **Links, bookmarks or form fields must survive** → use pypdf: `w = PdfWriter(); w.append("a.pdf"); w.append("b.pdf"); w.write("out.pdf")` keeps the page objects unchanged.
- **Factur-X / ZUGFeRD invoice** → never post-process the final file. Change the source and run `build-pdf` + `invoice-zugferd` again.
- **Password-protected input** → decrypt with pypdf first (see below). Typst reads files that only have an owner password.

The watermark text is real text. Text extraction returns it mixed in with the page text, so watermark a copy and keep the original for parsing.

## `pdf-pages` commands

`pdf-pages` is on PATH. Page lists are 1-based: `3`, `1-3,7`, `5-end`, `end-1` (reverse), `2,1,3` (reorder).

```bash
# Merge: whole files or page ranges, in the order given
pdf-pages merge -o bundle.pdf report.pdf invoice.pdf appendix.pdf:2-end

# Select / reorder / extract pages
pdf-pages select -o subset.pdf input.pdf 1,3-5,8-end
pdf-pages select -o reversed.pdf input.pdf end-1

# Split: one file per page, or per N pages, into a directory
pdf-pages split -o parts/ input.pdf             # parts/input-001.pdf ...
pdf-pages split -o parts/ input.pdf --every 10  # parts/input-001-010.pdf ...

# Rotate clockwise (90, 180, 270, -90); all pages or only some
pdf-pages rotate -o rotated.pdf input.pdf 90 --pages 2-4

# Text watermark (size adapts to each page; default grey, 25 % opacity, 45°)
pdf-pages watermark -o marked.pdf input.pdf --text "VERTRAULICH"
pdf-pages watermark -o marked.pdf input.pdf --text "ENTWURF" --color "#C00000" --opacity 0.15 --pages 1

# Stamp: first page of another PDF scaled onto each page; --under puts it behind the content
pdf-pages watermark -o stamped.pdf input.pdf --stamp letterhead.pdf --under

# N-up: several pages per sheet (landscape when columns > rows)
pdf-pages nup -o handout.pdf slides.pdf --grid 2x2 --paper a4

pdf-pages count input.pdf
```

`--under` only shows through on transparent pages. Scans and pages with a white background fill cover it.

## Custom page layouts in Typst

For anything the commands don't cover, write the `.typ` yourself. `--typ out.typ` on any command saves the generated source as a starting point. Compile with `typst compile --root / file.typ out.pdf` so absolute paths resolve.

```typst
// One output page per source page, same size as the source
#page(width: auto, height: auto, margin: 0pt)[#image("/abs/in.pdf", page: 1)]

// Crop: show a 400×300 pt window starting 50 pt from the left and top
#page(width: 400pt, height: 300pt, margin: 0pt)[
  #place(dx: -50pt, dy: -50pt, image("/abs/in.pdf", page: 1))
]

// Cover page made in Typst, then the original document
#page(paper: "a4")[= Anlage 3 #v(1fr) Stand: #datetime.today().display()]
#for n in range(1, 13) { page(width: auto, height: auto, margin: 0pt, image("/abs/in.pdf", page: n)) }
```

Typst can't report a PDF's page count; get it from `pdf-pages count`.

## Encrypt / decrypt (pypdf)

Typst can't write encrypted PDFs, so use pypdf:

```python
from pypdf import PdfReader, PdfWriter

# Password-protect (AES-256). Readers need user_password; owner_password lifts restrictions.
w = PdfWriter(clone_from="input.pdf")
w.encrypt(user_password="user-pw", owner_password="owner-pw", algorithm="AES-256",
          permissions_flag=0)  # 0 = no printing/copying/editing for user-password holders
w.write("encrypted.pdf")

# Decrypt (needs a password)
r = PdfReader("encrypted.pdf")
if r.is_encrypted and not r.decrypt("user-pw"):
    raise SystemExit("wrong password")
PdfWriter(clone_from=r).write("decrypted.pdf")
```

Run page operations first and encrypt last. `pdf-pages` can't open files that need a password.

## Render PDF pages to images

For form-filling validation, debug rasterization, or page previews, use **`pypdfium2`** (PDFium binding):

```python
import pypdfium2 as pdfium

pdf = pdfium.PdfDocument("document.pdf")
for i, page in enumerate(pdf):
    page.render(scale=2.0).to_pil().save(f"page_{i+1}.png")
```

For a quick CLI render, `pdftoppm` from poppler-utils works too:

```bash
pdftoppm -png -r 200 document.pdf out_prefix          # all pages
pdftoppm -png -r 300 -f 1 -l 3 document.pdf hi_res    # pages 1-3, 300 DPI
```

## Troubleshooting

- **`failed to load PDF` from Typst** → the file is damaged or uses features Typst's PDF reader doesn't support. Open it with pypdf (`PdfReader(path).pages`) to see whether it parses at all, then fall back to `PdfWriter.append` for merging.
- **Empty text extraction afterwards** → the source was already image-only (scanned). `pdf-pages` doesn't remove text. Use `document-parse` with OCR.
- **Output much larger than the inputs** → many copies of the same heavy page (e.g. a big image stamped with `--stamp` onto every page). Use a smaller vector stamp.

## See also

- [forms.md](forms.md): filling PDF forms
- `document-parse` skill: reading text, OCR, structure extraction
- Typst image docs: <https://typst.app/docs/reference/visualize/image/>
- pypdf encryption docs: <https://pypdf.readthedocs.io/en/stable/user/encryption-decryption.html>
