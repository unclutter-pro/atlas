"""pypdf-based helpers: AcroForm inspection/filling and encryption. Needs pypdf[crypto]."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def build_form(path):
    """A one-page AcroForm with a text field, checkbox, radio group and choice field."""
    from pypdf import PdfWriter
    from pypdf.generic import (ArrayObject, DecodedStreamObject, DictionaryObject, FloatObject,
                               NameObject, NumberObject, TextStringObject)

    writer = PdfWriter()
    page = writer.add_blank_page(612, 792)

    def name(value):
        return NameObject(value)

    def rect(*values):
        return ArrayObject(FloatObject(v) for v in values)

    def appearance(on_state):
        states = {name(on_state): writer._add_object(DecodedStreamObject()),
                  name("/Off"): writer._add_object(DecodedStreamObject())}
        return DictionaryObject({name("/N"): DictionaryObject(states)})

    def widget(extra):
        base = {name("/Type"): name("/Annot"), name("/Subtype"): name("/Widget"), name("/P"): page.indirect_reference}
        return writer._add_object(DictionaryObject({**base, **extra}))

    text = widget({name("/FT"): name("/Tx"), name("/T"): TextStringObject("full_name"),
                   name("/Rect"): rect(50, 700, 300, 720)})
    checkbox = widget({name("/FT"): name("/Btn"), name("/T"): TextStringObject("agree"),
                       name("/Rect"): rect(50, 660, 62, 672), name("/V"): name("/Off"),
                       name("/AS"): name("/Off"), name("/AP"): appearance("/Yes")})
    radio = writer._add_object(DictionaryObject({
        name("/FT"): name("/Btn"), name("/T"): TextStringObject("color"),
        name("/Ff"): NumberObject(49152), name("/V"): name("/Off")}))
    kids = []
    for index, state in enumerate(("/red", "/blue")):
        kids.append(widget({name("/Parent"): radio, name("/AS"): name("/Off"), name("/AP"): appearance(state),
                            name("/Rect"): rect(50 + 30 * index, 620, 62 + 30 * index, 632)}))
    radio.get_object()[name("/Kids")] = ArrayObject(kids)
    choice = widget({name("/FT"): name("/Ch"), name("/T"): TextStringObject("country"),
                     name("/Ff"): NumberObject(131072), name("/Rect"): rect(50, 580, 200, 600),
                     name("/Opt"): ArrayObject([
                         ArrayObject([TextStringObject("de"), TextStringObject("Germany")]),
                         ArrayObject([TextStringObject("fr"), TextStringObject("France")])])})
    page[name("/Annots")] = ArrayObject([text, checkbox, *kids, choice])
    writer._root_object[name("/AcroForm")] = DictionaryObject(
        {name("/Fields"): ArrayObject([text, checkbox, radio, choice])})
    writer.write(path)


class FormScriptTests(unittest.TestCase):
    def run_script(self, name, *args):
        result = subprocess.run([sys.executable, str(SCRIPTS / name), *map(str, args)],
                                capture_output=True, text=True,
                                env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout

    def test_inspect_and_fill_all_field_types(self):
        from pypdf import PdfReader
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            form, info, filled = root / "form.pdf", root / "fields.json", root / "filled.pdf"
            build_form(form)
            self.assertIn("has fillable form fields", self.run_script("check_fillable_fields.py", form))
            self.run_script("extract_form_field_info.py", form, info)
            fields = {f["field_id"]: f for f in json.loads(info.read_text())}
            self.assertEqual({k: v["type"] for k, v in fields.items()},
                             {"full_name": "text", "agree": "checkbox", "color": "radio_group", "country": "choice"})
            self.assertEqual(fields["agree"]["checked_value"], "/Yes")
            self.assertEqual([o["value"] for o in fields["color"]["radio_options"]], ["/red", "/blue"])
            self.assertEqual([o["value"] for o in fields["country"]["choice_options"]], ["de", "fr"])
            values = {"full_name": "Jane Example", "agree": "/Yes", "color": "/blue", "country": "fr"}
            for field_id, value in values.items():
                fields[field_id]["value"] = value
            info.write_text(json.dumps(list(fields.values())))
            self.run_script("fill_fillable_fields.py", form, info, filled)
            result = {k: v.get("/V") for k, v in PdfReader(filled).get_fields().items()}
            self.assertEqual(result, values)

    def test_annotation_fill_for_non_fillable_pdf(self):
        from pypdf import PdfReader, PdfWriter
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            blank, spec, out = root / "blank.pdf", root / "fields.json", root / "out.pdf"
            writer = PdfWriter()
            writer.add_blank_page(595, 842)
            writer.write(blank)
            spec.write_text(json.dumps({
                "pages": [{"page_number": 1, "pdf_width": 595, "pdf_height": 842}],
                "form_fields": [{"page_number": 1, "description": "name", "field_label": "Name",
                                 "label_bounding_box": [50, 100, 100, 115],
                                 "entry_bounding_box": [120, 100, 300, 115],
                                 "entry_text": {"text": "Jane Example", "font_size": 11}}]}))
            self.run_script("fill_pdf_form_with_annotations.py", blank, spec, out)
            annotations = PdfReader(out).pages[0]["/Annots"]
            self.assertEqual([a.get_object()["/Contents"] for a in annotations], ["Jane Example"])

    def test_encrypt_and_decrypt_round_trip(self):
        from pypdf import PdfReader, PdfWriter
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            plain, locked, unlocked = root / "plain.pdf", root / "locked.pdf", root / "unlocked.pdf"
            build_form(plain)
            writer = PdfWriter(clone_from=plain)
            writer.encrypt(user_password="user", owner_password="owner", algorithm="AES-256")
            writer.write(locked)
            reader = PdfReader(locked)
            self.assertTrue(reader.is_encrypted)
            self.assertFalse(reader.decrypt("wrong"))
            self.assertTrue(reader.decrypt("user"))
            writer = PdfWriter(clone_from=reader)
            writer.write(unlocked)
            self.assertFalse(PdfReader(unlocked).is_encrypted)


if __name__ == "__main__":
    unittest.main()
