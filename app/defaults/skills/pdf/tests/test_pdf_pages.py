"""Typst page operations on real PDFs with mixed page sizes. Needs typst >= 0.14 and pypdf/pdfplumber."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts/pdf-pages"
A4, LETTER = (595, 842), (612, 792)


def sizes(path):
    import pdfplumber
    with pdfplumber.open(path) as pdf:
        return [(round(p.width), round(p.height)) for p in pdf.pages]


def texts(path):
    import pdfplumber
    with pdfplumber.open(path) as pdf:
        return [p.extract_text() or "" for p in pdf.pages]


@unittest.skipUnless(shutil.which("typst"), "typst required")
class PdfPagesTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        cls.root = Path(cls.folder.name)
        sources = {
            "a4": '#set page(paper: "a4")\n'
                  '#for i in range(1, 4) [= Alpha #i\n#circle(radius: 1cm, fill: blue)\n#pagebreak(weak: true)]',
            "letter": '#set page(paper: "us-letter")\n= Bravo 1\n#pagebreak()\n= Bravo 2',
            "landscape": '#set page(paper: "a4", flipped: true)\n= Charlie 1',
        }
        for name, source in sources.items():
            (cls.root / f"{name}.typ").write_text(source)
            subprocess.run(["typst", "compile", str(cls.root / f"{name}.typ")], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.folder.cleanup()

    def run_pages(self, *args, ok=True):
        result = subprocess.run([sys.executable, str(SCRIPT), *map(str, args)],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result

    def path(self, name):
        return self.root / name

    def test_merge_keeps_mixed_sizes_vectors_and_text(self):
        out = self.path("merged.pdf")
        self.run_pages("merge", "-o", out, self.path("a4.pdf"), f"{self.path('letter.pdf')}:2",
                       self.path("landscape.pdf"))
        self.assertEqual(sizes(out), [A4, A4, A4, LETTER, A4[::-1]])
        pages = texts(out)
        self.assertIn("Alpha 1", pages[0])
        self.assertIn("Bravo 2", pages[3])
        import pdfplumber
        with pdfplumber.open(out) as pdf:
            self.assertEqual(sum(len(p.images) for p in pdf.pages), 0)
            self.assertTrue(pdf.pages[0].curves or pdf.pages[0].rects)

    def test_select_reorders_and_reverses(self):
        out = self.path("selected.pdf")
        self.run_pages("select", "-o", out, self.path("a4.pdf"), "end-2,1")
        self.assertEqual([t.split("\n")[0] for t in texts(out)], ["Alpha 3", "Alpha 2", "Alpha 1"])
        self.run_pages("select", "-o", out, self.path("a4.pdf"), "4", ok=False)

    def test_split_writes_one_file_per_chunk(self):
        out = self.path("split")
        self.run_pages("split", "-o", out, self.path("a4.pdf"), "--every", "2")
        files = sorted(p.name for p in out.iterdir())
        self.assertEqual(files, ["a4-001-002.pdf", "a4-003-003.pdf"])
        self.assertEqual(len(sizes(out / files[0])), 2)

    def test_rotate_is_clockwise_and_limited_to_pages(self):
        out = self.path("rotated.pdf")
        self.run_pages("rotate", "-o", out, self.path("a4.pdf"), "90", "--pages", "2")
        self.assertEqual(sizes(out), [A4, A4[::-1], A4])
        import pdfplumber
        with pdfplumber.open(out) as pdf:
            page = pdf.pages[1]
            heading = page.chars[0]
            # The top-left heading of a page turned clockwise ends up top-right.
            self.assertGreater(heading["x0"], page.width / 2)
            self.assertLess(heading["top"], page.height / 2)

    def test_watermark_text_and_stamp(self):
        out = self.path("watermarked.pdf")
        self.run_pages("watermark", "-o", out, self.path("letter.pdf"), "--text", "CONFIDENTIAL", "--pages", "1")
        self.assertEqual(sizes(out), [LETTER, LETTER])
        first, second = texts(out)
        self.assertEqual(set("CONFIDENTIAL") - set(first), set())
        self.assertEqual(second.strip(), "Bravo 2")
        stamped = self.path("stamped.pdf")
        self.run_pages("watermark", "-o", stamped, self.path("a4.pdf"), "--stamp", self.path("landscape.pdf"),
                       "--under")
        self.assertTrue(all("Charlie 1" in t for t in texts(stamped)))
        self.run_pages("watermark", "-o", out, self.path("a4.pdf"), ok=False)

    def test_nup_places_pages_on_sheets(self):
        out = self.path("nup.pdf")
        self.run_pages("nup", "-o", out, self.path("a4.pdf"), "--grid", "2x1")
        self.assertEqual(sizes(out), [A4[::-1], A4[::-1]])
        self.assertIn("Alpha 2", texts(out)[0])

    def test_password_protected_input_is_rejected(self):
        from pypdf import PdfWriter
        locked = self.path("locked.pdf")
        writer = PdfWriter(clone_from=self.path("a4.pdf"))
        writer.encrypt("secret", algorithm="AES-256")
        writer.write(locked)
        result = self.run_pages("count", locked, ok=False)
        self.assertIn("password", result.stderr)


if __name__ == "__main__":
    unittest.main()
