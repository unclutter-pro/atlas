# ZUGFeRD / Factur-X E-Invoices

How the `invoice-zugferd` helper produces an EU-conform e-invoice (EN 16931), and what to know when working with it.

## What is Factur-X

Factur-X is the joint Franco-German implementation of **ZUGFeRD 2.x**, aligned with the EU norm **EN 16931** for electronic invoices. The format is:

- **A PDF/A-3 file** — Archive-format PDF allowing arbitrary file attachments.
- **One attached XML** named `factur-x.xml`, conforming to the **CII** (Cross-Industry Invoice) schema from UN/CEFACT.

The human reads the PDF, the recipient's accounting software (DATEV, SAP, Lexware, sevDesk, ...) reads the XML and auto-books the invoice.

## When you need this

- **Germany B2B**: receiving capability is mandatory since 01.01.2025. Issuing capability becomes mandatory:
  - 2027 for businesses with >800k€ annual revenue
  - 2028 for everyone else
- **Public sector** (Bund + Länder): mandatory since 2020 (XRechnung profile preferred for that channel, see below).
- Cross-border EU B2B: required for some Member State combinations under the EU's VAT-in-the-Digital-Age (ViDA) framework.

## How to generate one

```bash
# Step 1: render the visual PDF as PDF/A-3b with the invoice template
build-pdf invoice --pdf-standard a-3b --data path/to/invoice.json invoice.pdf

# Step 2: embed the CII XML and the Factur-X XMP metadata (factur-x library)
invoice-zugferd invoice.pdf path/to/invoice.json invoice_factur-x.pdf
```

Factur-X requires PDF/A-3. Typst only produces a PDF/A-3b base file when you pass `--pdf-standard a-3b`. Without the flag the result still carries the XML, but it is not a conformant PDF/A file. None of the installed tools fully validate PDF/A (veraPDF isn't installed).

Treat `invoice_factur-x.pdf` as final. Running it through `pdf-pages` or any other Typst re-render drops the attached XML.

The helper script lives in `scripts/invoice-zugferd`. It reads the same JSON the template used, so there's no data duplication and no risk of drift between the rendered values and the XML.

## What the helper emits

A CII XML conforming to the **EN 16931** profile. Selected fields it sets:

| Field (BT-/BG-) | Source in invoice JSON |
|---|---|
| BT-1 Invoice number | `invoice_no` |
| BT-2 Invoice issue date | `date` |
| BT-9 Payment due date | `due_date` |
| BT-72 Actual delivery date | last day of `service_date` (single date or end of range) |
| BG-14 Invoicing period | `service_date` if it's a range |
| BT-13 Buyer reference | not yet (TODO) |
| BG-4 Seller party | `from.*` |
| BG-7 Buyer party | `to.*` |
| BT-31 Seller VAT identifier | `from.tax_id` |
| BT-48 Buyer VAT identifier | `to.tax_id` |
| BG-22 Document level summation | computed (subtotal + VAT + total) |
| BG-23 VAT breakdown | computed (one rate per invoice for now) |
| BT-118 VAT category code | `S` (standard) or `E` (exempt, set when `kleinunternehmer: true`) |
| BT-120 VAT exemption reason | "Kleinunternehmer §19 UStG" when applicable |

## Validating the output

The factur-x package ships these CLIs. `facturx-xmlcheck` expects the XML file, not the PDF:

```bash
# Extract the embedded XML, then validate it
facturx-pdfextractxml invoice_factur-x.pdf factur-x.xml
facturx-xmlcheck factur-x.xml

# Re-extract the XML and inspect
python3 -c "
from facturx import get_facturx_xml_from_pdf
with open('invoice_factur-x.pdf','rb') as f:
    level, xml = get_facturx_xml_from_pdf(f.read())
print('Profile:', level)
print(xml.decode())
"
```

`facturx-xmlcheck` always validates against the XSD (schema). Current factur-x releases send the schematron (business rules such as `BR-CO-15`) check to a Saxon server on `localhost:5000`. Without that server the check is skipped with a warning and the command still exits 0. Read the log: "successfully validated against XSD" plus "schematron(s) have been skipped" means only the schema was checked. For a full business-rule check, use the recipient's validator or an EN 16931 validation service.

## Limitations of the current helper

Edge cases not yet covered (in priority order — open an issue/PR if you need one):

1. **Multiple VAT rates per invoice** — e.g. 7 % for meals + 19 % for consulting. Currently one rate per invoice.
2. **Skonto / Cash discount** (BG-20, BT-91…) — payment-conditional discounts.
3. **Reverse charge** (BG-23 category code `AE` / `K`) for §13b UStG and intra-EU services.
4. **Down-payment invoices and final invoices** (TypeCode 386 / 389 mixed flows).
5. **XRechnung profile** — public-sector preferred format. The current helper emits the EN 16931 profile, which most public-sector portals accept, but XRechnung adds a few German-specific identifiers (Leitweg-ID, etc.).

## Profiles supported by this helper (`--profile` flag)

| Profile | Use | This helper |
|---|---|---|
| `MINIMUM` | Buyer + seller + totals only. Rarely useful. | ❌ Not supported (requires stripped XML) |
| `BASIC WL` | "Without lines" — totals + tax breakdown, no line items. | ❌ Not supported (requires stripped XML) |
| `BASIC` | Totals + line items. | ✅ |
| `EN 16931` ← **default** | Full EU baseline. The right answer for most B2B. | ✅ |
| `EXTENDED` | EN 16931 conformant + extended fields. | ✅ (same content as EN 16931, different conformance URN) |

The helper defaults to `EN 16931`. To switch:

```bash
invoice-zugferd invoice.pdf data.json out.pdf --profile EXTENDED
```

`MINIMUM` and `BASIC WL` require a strictly reduced XML body that this script does not emit — passing them raises `ValueError`.

## Recipient compatibility (informal)

- **DATEV** — accepts EN 16931 since DATEV Belege Online 2024. Auto-imports.
- **SAP / S/4HANA** — accepts via the e-invoice receiver service. May need a wrapper depending on customizing.
- **Lexware / Lexoffice** — accepts since 2024. Buchungsvorschlag generiert.
- **sevDesk** — accepts via the Beleg-Import.
- **XRechnung public-sector portal** (ZRE / OZG-RE) — needs the XRechnung profile, not plain EN 16931. Use a converter if you don't have an XRechnung-capable issuer.

When you hit a recipient that rejects our output, please grab the validator output they send back — schematron messages name the failing rule (e.g. `BR-CO-15` = total mismatch) and we can fix the helper directly.

## See also

- `scripts/invoice-zugferd` — the helper itself, ~250 LOC of Python.
- `templates/invoice.typ` — the visual PDF this XML attaches to.
- `examples/invoice-sample.json` — sample input data.
- EU norm reference: <https://ec.europa.eu/digital-building-blocks/sites/display/DIGITAL/eInvoicing>
- ZUGFeRD spec: <https://www.ferd-net.de/standards/zugferd-2.3/>
