import hashlib
import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

from package import Delivery, read_delivery, read_item_folder, write_delivery, write_delivery_from


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def test_archive_starts_with_the_package_and_keeps_every_file(self):
        delivery = Delivery({"material": {"title": "Ё"}}, {"assets/a.png": b"png", "assets/empty.txt": b"", "b.bin": b"x" * 512})
        path = self.folder / "a.tar"
        write_delivery(path, delivery)
        with tarfile.open(path) as archive:
            self.assertEqual(archive.getnames()[0], "package.json")
        header = path.read_bytes()[:512]
        self.assertEqual((header[156:157], header[257:265]), (b"0", b"ustar\x0000"))
        self.assertEqual(read_delivery(path), delivery)
        self.assertFalse(path.with_suffix(".incoming").exists())

    def test_an_unchanged_delivery_is_not_written_again(self):
        path = self.folder / "a.tar"
        delivery = Delivery({"material": {"title": "A"}}, {"assets/a.png": b"png"})
        write_delivery(path, delivery)
        written = path.stat().st_mtime_ns
        write_delivery(path, delivery)
        self.assertEqual(path.stat().st_mtime_ns, written)
        write_delivery(path, Delivery({"material": {"title": "B"}}))
        self.assertEqual(read_delivery(path).package["material"]["title"], "B")
        self.assertEqual([file.name for file in self.folder.iterdir()], ["a.tar"])

    def test_the_same_file_named_twice_is_written_once(self):
        source = self.folder / "x.png"
        source.write_bytes(b"png")
        path = self.folder / "a.tar"
        write_delivery_from(path, {}, [("media/x.png", source), ("media/x.png", source)])
        with tarfile.open(path) as archive:
            self.assertEqual(archive.getnames().count("media/x.png"), 1)

    def test_two_different_files_under_one_name_still_fail(self):
        first = self.folder / "x.png"
        first.write_bytes(b"png")
        second = self.folder / "y.png"
        second.write_bytes(b"other")
        with self.assertRaises(ValueError):
            write_delivery_from(self.folder / "a.tar", {}, [("media/x.png", first), ("media/x.png", second)])

    def test_a_failed_delivery_write_leaves_no_incoming(self):
        path = self.folder / "a.tar"
        original = Delivery({"material": {"title": "Original"}})
        write_delivery(path, original)
        with self.assertRaises(FileNotFoundError):
            write_delivery_from(path, {}, [("media/x.png", self.folder / "missing.png")])
        self.assertEqual(read_delivery(path), original)
        for name in ("package.json", "./package.json", "assets/./x.png"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                write_delivery(path, Delivery({}, {"assets/x.png": b"a", name: b"b"}))
            self.assertEqual(read_delivery(path), original)
        self.assertFalse(path.with_suffix(".incoming").exists())

    def test_an_exported_book_becomes_a_delivery_with_its_pdf_beside_it(self):
        book = self.folder / "book"
        (book / "assets").mkdir(parents=True)
        (book / "assets" / "p.png").write_bytes(b"png")
        (book / "content.md").write_text("# One\n\nText ![p](assets/p.png)")
        (book / "metadata.json").write_text(json.dumps({
            "title": "Notes", "authors": ["Ada", "Bob"], "source_name": "notes one.pdf",
            "content_file": "content.md", "assets_directory": "assets", "toc": [],
        }))
        pdfs = self.folder / "pdfs"
        pdfs.mkdir()
        (pdfs / "notes one.pdf").write_bytes(b"%PDF")
        subprocess.run(
            [sys.executable, "-m", "pdf-book.publish_books", book, self.folder / "REED", "--originals", pdfs],
            cwd=Path(__file__).resolve().parents[1],
            check=True,
        )
        stem = hashlib.sha256(b"book:notes one.pdf").hexdigest()
        delivery = read_item_folder(self.folder / "REED" / "items" / stem)
        self.assertEqual(delivery.package["material"]["kind"], "book")
        self.assertNotIn("sourceURL", delivery.package["material"])
        self.assertEqual(delivery.package["material"]["byline"], "Ada, Bob")
        self.assertEqual(delivery.files, {"assets/p.png": b"png"})
        self.assertEqual((self.folder / "REED" / "originals" / f"{stem}.pdf").read_bytes(), b"%PDF")


if __name__ == "__main__":
    unittest.main()
