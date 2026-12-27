import base64
import hashlib
import io
import json
import os
import tarfile
import tempfile
import threading
import time
import zipfile
from pathlib import Path
import unittest
from unittest.mock import patch

from fastapi.testclient import TestClient

import jobs
from net.errors import BrowserError, DnsError, HttpStatusError, NetworkError, SizeLimitError
from package import Delivery, Document, ImportFailure, UserIssue, Video, package
from service import app
from tests import fakes

PICTURE = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAIAAAACUFjqAAAACXBIWXMAAA7EAAAOxAGVKw4bAAAADUlEQVR4nGNgGAWkAwABNgABVtF/yAAAAABJRU5ErkJggg=="
)
DEFAULT_JOB_FILES = jobs._FILES


class ServiceTests(unittest.TestCase):
    def setUp(self):
        patcher = patch.dict(os.environ, {"REED_TOKEN": "test-token"})
        patcher.start()
        self.addCleanup(patcher.stop)
        files_dir = tempfile.TemporaryDirectory()
        self.addCleanup(files_dir.cleanup)
        files_patcher = patch("jobs._FILES", Path(files_dir.name))
        files_patcher.start()
        self.addCleanup(files_patcher.stop)
        jobs_patcher = patch.dict(jobs._JOBS, {}, clear=True)
        jobs_patcher.start()
        self.addCleanup(jobs_patcher.stop)
        library_dir = tempfile.TemporaryDirectory()
        self.addCleanup(library_dir.cleanup)
        self.library = Path(library_dir.name)
        library_patcher = patch("jobs._LIBRARY", self.library)
        library_patcher.start()
        self.addCleanup(library_patcher.stop)
        self.client = TestClient(app, headers={"Authorization": "Bearer test-token"})

    def test_oversized_upload_never_starts_a_job(self):
        with patch("service.MAX_UPLOAD", 4), patch("jobs.submit") as submit:
            response = self.client.post("/files?name=test.md", content=iter([b"1234", b"5"]))
            self.assertEqual(response.status_code, 413)
            submit.assert_not_called()

    def test_every_route_requires_the_token(self):
        anonymous = TestClient(app)
        self.assertEqual(anonymous.get("/health").status_code, 401)
        self.assertEqual(anonymous.get("/jobs").status_code, 401)
        self.assertEqual(anonymous.post("/jobs", json={"url": "https://example.com"}).status_code, 401)
        health = self.client.get("/health").json()
        self.assertEqual(health["status"], "ok")
        module_ids = [item["id"] for item in health["modules"]]
        self.assertEqual(module_ids, ["articles", "pdf", "video", "narration"])
        for item in health["modules"]:
            self.assertIn("name", item)
            self.assertIn("available", item)
            self.assertIn("required", item)
            self.assertIn("reason", item)

    def test_job_reports_stages_and_hands_over_the_delivery_until_the_phone_stores_it(self):
        def fake_import(url, folders, web, report):
            report("ocr", 1, 2)
            time.sleep(0.2)
            report("ocr", 2, 2)
            return Delivery({"material": {"sourceURL": url}, "folders": folders}, {"assets/a.png": b"png"})

        with patch("jobs.import_link", fake_import):
            job = self.client.post("/jobs", json={"url": "https://example.com/a.pdf", "folders": ["Books"]}).json()
            self.assertEqual(self.client.get(f"/jobs/{job['id']}/package").status_code, 409)
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] != "done":
                time.sleep(0.05)
        self.assertEqual((status["stage"], status["done"], status["total"]), ("ocr", 2, 2))
        self.assertEqual((status["kind"], status["folders"]), ("import", ["Books"]))
        response = self.client.get(f"/jobs/{job['id']}/package")
        self.assertEqual(response.headers["content-type"], "application/x-tar")
        with tarfile.open(fileobj=io.BytesIO(response.content)) as archive:
            names = archive.getnames()
            package = json.loads(archive.extractfile("package.json").read())
        self.assertEqual(names, ["package.json", "assets/a.png"])
        self.assertEqual(package.pop("serverJobID"), job["id"])
        self.assertEqual(package, {"material": {"sourceURL": "https://example.com/a.pdf"}, "folders": ["Books"]})
        self.assertEqual(self.client.get(f"/jobs/{job['id']}/package").status_code, 200)
        file = jobs.find(job["id"]).file
        self.assertEqual(self.client.delete(f"/jobs/{job['id']}").status_code, 204)
        self.assertFalse(file.exists())
        self.assertEqual(self.client.get(f"/jobs/{job['id']}").status_code, 404)

    def test_asking_again_for_a_link_or_file_gets_the_job_the_server_already_has(self):
        def fake_import(url, folders, web, report):
            time.sleep(0.2)
            return Delivery({"material": {"sourceURL": url}, "folders": folders}, {})

        with patch("jobs.import_link", fake_import), patch("jobs.import_file", lambda name, data, web, report: Delivery({"material": {}}, {})):
            first = self.client.post("/jobs", json={"url": "https://example.com/b.pdf"}).json()
            companion = self.client.post("/jobs?companion=true", json={"url": "https://example.com/b.pdf"}).json()
            again = self.client.post("/jobs", json={"url": "https://example.com/b.pdf"}).json()
            other = self.client.post("/jobs", json={"url": "https://example.com/c.pdf"}).json()
            file = self.client.post("/files", params={"name": "a.pdf"}, content=b"one").json()
            companion_file = self.client.post("/files", params={"name": "a.pdf", "companion": True}, content=b"one").json()
            file_again = self.client.post("/files", params={"name": "a.pdf"}, content=b"one").json()
            file_changed = self.client.post("/files", params={"name": "a.pdf"}, content=b"two").json()
            while self.client.get(f"/jobs/{first['id']}").json()["phase"] != "done":
                time.sleep(0.05)
            after_done = self.client.post("/jobs", json={"url": "https://example.com/b.pdf"}).json()
        self.assertEqual(first["id"], again["id"])
        self.assertNotEqual(first["id"], companion["id"])
        self.assertNotEqual(file["id"], companion_file["id"])
        self.assertEqual(first["id"], after_done["id"])
        self.assertNotEqual(first["id"], other["id"])
        self.assertEqual(file["id"], file_again["id"])
        self.assertNotEqual(file["id"], file_changed["id"])

    def test_a_link_nothing_could_be_made_of_arrives_as_the_link_with_its_reason(self):
        def fail(url, folders, web, report):
            raise ValueError("no text layer")

        with patch("jobs.import_link", fail), patch("jobs.LIVE", fakes.web()):
            job = self.client.post("/jobs", json={"url": "https://example.com/a.pdf", "folders": ["Books"]}).json()
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] == "queued" or status["phase"] == "running":
                time.sleep(0.05)
        self.assertEqual((status["phase"], status["error"]), ("done", "no text layer"))
        response = self.client.get(f"/jobs/{job['id']}/package")
        with tarfile.open(fileobj=io.BytesIO(response.content)) as archive:
            package = json.loads(archive.extractfile("package.json").read())
        self.assertEqual(package["material"]["id"], "link:https://example.com/a.pdf")
        self.assertEqual((package["material"]["kind"], package["folders"]), ("link", ["Books"]))

    def test_a_link_the_page_still_names_arrives_with_the_pages_title(self):
        def fail(url, folders, web, report):
            raise ValueError("no text layer")

        page = '<html><head><meta property="og:title" content="Quantum Kernels — Example"></head></html>'
        with patch("jobs.import_link", fail), patch("jobs.LIVE", fakes.web(text=lambda url: page)):
            job = self.client.post("/jobs", json={"url": "https://example.com/c/123", "folders": []}).json()
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] in ("queued", "running"):
                time.sleep(0.05)
        with tarfile.open(fileobj=io.BytesIO(self.client.get(f"/jobs/{job['id']}/package").content)) as archive:
            package = json.loads(archive.extractfile("package.json").read())
        self.assertEqual(package["material"]["title"], "Quantum Kernels")

    def _package_of_file(self, name, data):
        job = self.client.post("/files", params={"name": name}, content=data).json()
        while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] in ("queued", "running"):
            time.sleep(0.05)
        with tarfile.open(fileobj=io.BytesIO(self.client.get(f"/jobs/{job['id']}/package").content)) as archive:
            return status, json.loads(archive.extractfile("package.json").read())

    def test_a_markdown_file_becomes_a_material_known_by_its_bytes(self):
        data = "# Notes\n\nA paragraph written on the phone.".encode()
        status, package = self._package_of_file("notes.md", data)
        self.assertEqual((status["phase"], status["error"]), ("done", None))
        self.assertEqual(package["material"]["id"], "file:" + hashlib.sha256(data).hexdigest())
        self.assertEqual((package["material"]["kind"], package["material"]["title"]), ("article", "Notes"))
        self.assertIsNone(package["material"]["sourceURL"])
        self.assertIn("A paragraph written on the phone.", package["body"])

    def test_a_file_nothing_could_be_read_from_arrives_as_the_file_with_its_reason(self):
        status, package = self._package_of_file("slides.key", b"keynote")
        self.assertEqual(status["phase"], "done")
        self.assertIn(".key", status["error"])
        self.assertEqual(package["material"], {"id": "file:" + hashlib.sha256(b"keynote").hexdigest(),
                                               "kind": "link", "title": "slides"})

    def test_epub_reads_the_spine_in_order_with_metadata_and_an_embedded_picture(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as book:
            book.writestr("mimetype", "application/epub+zip")
            book.writestr("META-INF/container.xml", """
                <container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>""")
            book.writestr("book.opf", """
                <package xmlns:dc="http://purl.org/dc/elements/1.1/">
                <metadata><dc:title>Two parts</dc:title><dc:creator>Reader</dc:creator></metadata>
                <manifest>
                  <item id="two" href="2.xhtml" media-type="application/xhtml+xml"/>
                  <item id="one" href="1.xhtml" media-type="application/xhtml+xml"/>
                  <item id="pic" href="picture.png" media-type="image/png"/>
                </manifest>
                <spine><itemref idref="one"/><itemref idref="two"/></spine>
                </package>""")
            book.writestr("2.xhtml", "<html><body><h2>Part Two</h2><p>Last chapter.</p></body></html>")
            book.writestr("1.xhtml", '<html><body><h1>Part One</h1><p>First chapter.</p><img src="picture.png"/></body></html>')
            book.writestr("picture.png", PICTURE)

        status, result = self._package_of_file("notes.EPUB", data.getvalue())
        self.assertIsNone(status["error"])
        self.assertEqual(result["material"]["title"], "Two parts")
        self.assertEqual(result["material"]["byline"], "Reader")
        self.assertEqual(result["material"]["id"], "file:" + hashlib.sha256(data.getvalue()).hexdigest())
        self.assertIn("# Part One", result["body"])
        self.assertIn("## Part Two", result["body"])
        self.assertLess(result["body"].index("First chapter."), result["body"].index("Last chapter."))
        with tarfile.open(fileobj=io.BytesIO(self.client.get(f"/jobs/{status['id']}/package").content)) as archive:
            _, image = archive.getnames()
            self.assertIn(image, result["body"])
            self.assertTrue(archive.extractfile(image).read())

    def test_unreadable_epub_keeps_the_file_identity_and_explains_the_failure(self):
        status, result = self._package_of_file("damaged.epub", b"bad book")
        self.assertEqual(status["error_code"], "epub_failed")
        self.assertEqual(result["material"]["id"], "file:" + hashlib.sha256(b"bad book").hexdigest())

    def test_file_submit_publishes_original_and_stub_immediately_before_ocr_finishes(self):
        gate = threading.Event()
        raw_pdf = b"%PDF-1.7 sample book bytes"
        digest = hashlib.sha256(raw_pdf).hexdigest()
        material_id = f"file:{digest}"

        def slow_import(name, data, web, report):
            gate.wait(timeout=5)
            return Delivery({"material": {"id": material_id, "kind": "article", "title": "Finished Book"}}, {})

        with patch("jobs.import_file", slow_import):
            response = self.client.post("/files?name=Textbook.pdf&companion=true", content=raw_pdf)
            self.assertEqual(response.status_code, 202)
            item_folder = self.library / "items" / jobs.item_folder_name(material_id)
            package_path = item_folder / "package.json"
            originals = list((self.library / "originals").glob("*.pdf"))
            self.assertTrue(package_path.is_file())
            self.assertEqual(len(originals), 1)
            self.assertEqual(originals[0].read_bytes(), raw_pdf)
            stub = json.loads(package_path.read_text(encoding="utf-8"))
            self.assertEqual(stub["material"]["id"], material_id)
            self.assertEqual(stub["material"]["kind"], "link")
            gate.set()
            job_id = response.json()["id"]
            while self.client.get(f"/jobs/{job_id}").json()["phase"] != "done":
                time.sleep(0.02)
            final_pkg = json.loads(package_path.read_text(encoding="utf-8"))
            self.assertEqual(final_pkg["material"]["kind"], "article")
            self.assertEqual(final_pkg["material"]["title"], "Finished Book")

    def test_completed_link_import_removes_superseded_pending_stub(self):
        page_url = "https://example.com/upgraded-story"
        article_id = "article:upgraded-story"
        stub_folder = self.library / "items" / jobs.item_folder_name(f"link:{page_url}")
        article_folder = self.library / "items" / jobs.item_folder_name(article_id)
        finished = Delivery({"material": {"id": article_id, "kind": "article", "title": "Upgraded", "sourceURL": page_url}}, {})
        with (
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
            patch("jobs.import_link", return_value=finished),
        ):
            job = jobs.submit(page_url, [], kind="import", companion=True)
        self.assertEqual(job.phase, "done")
        self.assertTrue((article_folder / "package.json").is_file())
        self.assertFalse((stub_folder / "package.json").exists())

    def test_shared_image_is_read_from_the_delivery(self):
        status, result = self._package_of_file("photo.png", PICTURE)
        self.assertIsNone(status["error"])
        with tarfile.open(fileobj=io.BytesIO(self.client.get(f"/jobs/{status['id']}/package").content)) as archive:
            _, image = archive.getnames()
            self.assertIn(image, result["body"])
            self.assertEqual(archive.extractfile(image).read(), PICTURE)

    def test_progress_preserves_the_upload_until_the_delivery_is_finished(self):
        def read_file(name, data, web, report):
            report("ocr", 1, 2)
            saved.append(next((Path(folder) / "state").glob("*.upload")).read_bytes())
            return Delivery({"material": {}}, {})

        saved = []
        with tempfile.TemporaryDirectory() as folder, patch("jobs._FILES", Path(folder)), patch("jobs.import_file", read_file):
            job = jobs.Job("uploading", "paper.pdf", [], kind="file", upload=b"paper")
            jobs._run(job)
            self.assertEqual(saved, [b"paper"])
            self.assertFalse(jobs._upload_file(job).exists())

    def test_a_pdf_file_goes_through_the_pdf_pipeline(self):
        def fake_transcribe(pdf, title, authors, report):
            self.assertEqual(pdf, b"%PDF")
            return Document("# Paper\n\nText.", None, "A. Author")

        with patch("adapters.file.pdf.transcribe", fake_transcribe):
            _, package = self._package_of_file("paper.pdf", b"%PDF")
        self.assertEqual((package["material"]["title"], package["material"]["byline"]), ("Paper", "A. Author"))

    def test_deletion_stops_the_worker_at_the_next_progress_update(self):
        def cancelled(url, folders, web, report):
            jobs.forget(job.id)
            report("fetchingPage", None, None)
            self.fail("A deleted card continued processing")

        with patch.object(jobs._POOL, "submit"), patch("jobs.import_link", cancelled):
            job = jobs.submit("https://example.org/removed", [])
            jobs._run(job)
            self.assertIsNone(jobs.find(job.id))
            self.assertFalse(jobs._state_file(job).exists())

    def test_forgetting_a_running_job_deletes_the_file_it_finishes_with(self):
        release = threading.Event()

        def fake_import(url, folders, web, report):
            release.wait(10)
            return Delivery({"material": {"sourceURL": url}, "folders": folders}, {})

        with patch("jobs.import_link", fake_import):
            job = jobs.submit("https://example.com/slow.pdf", [])
            deadline = time.time() + 5
            while jobs.find(job.id).phase != "running" and time.time() < deadline:
                time.sleep(0.01)
            self.assertEqual(jobs.find(job.id).phase, "running")
            jobs.forget(job.id)
            release.set()
            deadline = time.time() + 5
            while job.file is None and time.time() < deadline:
                time.sleep(0.01)
            file = job.file
            deadline = time.time() + 5
            while file is not None and file.exists() and time.time() < deadline:
                time.sleep(0.01)
            self.assertIsNotNone(file)
            self.assertFalse(file.exists())

    def test_video_job_hands_over_the_downloaded_file(self):
        def fake_download(url, folder, report):
            report("downloadingVideo", 1, 2)
            file = folder / "abcdefghijk.mp4"
            file.write_bytes(b"mp4")
            return file

        with patch("jobs.download_video", fake_download):
            job = self.client.post("/videos", json={"url": "https://youtu.be/abcdefghijk"}).json()
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] != "done":
                time.sleep(0.05)
        response = self.client.get(f"/jobs/{job['id']}/file")
        self.assertEqual((response.status_code, response.content), (200, b"mp4"))
        self.assertEqual(response.headers["content-type"], "video/mp4")

    def test_a_finished_job_survives_a_service_restart(self):
        delivery = Delivery({"material": {"sourceURL": "https://example.com/restored"}}, {})
        with tempfile.TemporaryDirectory() as folder, patch("jobs._FILES", Path(folder)), patch.dict(jobs._JOBS, {}, clear=True), patch("jobs.import_link", return_value=delivery):
            job = jobs.submit("https://example.com/restored", [])
            while job.phase in ("queued", "running"):
                time.sleep(0.01)
            archive = job.file
            jobs._JOBS.clear()

            jobs.restore()

            restored = jobs.find(job.id)
            self.assertEqual(restored.status()["phase"], "done")
            self.assertEqual(restored.file, archive)
            self.assertTrue(restored.file.exists())

    def test_an_unfinished_job_runs_again_after_a_service_restart(self):
        delivery = Delivery({"material": {"sourceURL": "https://example.com/resumed"}}, {})
        with tempfile.TemporaryDirectory() as folder, patch("jobs._FILES", Path(folder)), patch.dict(jobs._JOBS, {}, clear=True), patch("jobs.import_link", return_value=delivery) as imported:
            job = jobs.Job("interrupted", "https://example.com/resumed", [], phase="running")
            jobs._save(job)
            jobs._JOBS.clear()

            jobs.restore()

            restored = jobs.find(job.id)
            while restored.phase in ("queued", "running"):
                time.sleep(0.01)
            self.assertEqual(restored.phase, "done")
            imported.assert_called_once()

    def test_missing_library_cannot_confirm_a_companion_delivery(self):
        with (
            patch("jobs._LIBRARY", self.library / "missing"),
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
        ):
            job = jobs.submit("notes.md", [], kind="file", upload=b"# Notes", companion=True)
            self.assertEqual(job.phase, "failed")
            self.assertTrue(job.error)

    def test_a_result_must_exist_before_completion(self):
        with (
            patch("jobs.download_video", return_value=self.library / "missing.mp4"),
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
        ):
            job = jobs.submit("https://example.org/video", [], kind="videoFile")
            self.assertEqual(job.phase, "failed")

    def test_only_the_client_that_started_the_import_receives_the_archive(self):
        phone = {"X-REED-Device": "phone"}
        tablet = {"X-REED-Device": "tablet"}
        url = "https://example.org/card"
        with (
            patch("jobs.import_link", return_value=package(url, Document("# Title\n\nBody.", "Title"), [])),
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
        ):
            job = self.client.post("/jobs", json={"url": url}, headers=phone).json()
            self.assertEqual(job["phase"], "done")
            self.assertEqual(list(self.library.iterdir()), [])
            self.assertEqual(self.client.get(f"/jobs/{job['id']}/package", headers=phone).status_code, 200)
            jobs._JOBS.clear()
            jobs.restore()
            self.assertEqual(self.client.get("/jobs", headers=tablet).json(), [])
            self.assertEqual(self.client.get("/jobs", headers=phone).json()[0]["id"], job["id"])
            other = self.client.post("/jobs", json={"url": url}, headers=tablet).json()
            self.assertNotEqual(job["id"], other["id"])
            self.client.delete(f"/jobs/{job['id']}", headers=phone)
            self.assertEqual(self.client.get("/jobs", headers=tablet).json()[0]["id"], other["id"])

    def test_only_companion_jobs_publish_to_library_and_all_clean_up_uploads(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
        ):
            payload = b"# Notes\n\nSaved by server."
            digest = hashlib.sha256(payload).hexdigest()
            folder_name = hashlib.sha256(f"file:{digest}".encode()).hexdigest()
            expected_package = self.library / "items" / folder_name / "package.json"
            expected_original = self.library / "originals" / (folder_name + ".md")

            job = jobs.submit("notes.md", [], kind="file", upload=payload, companion=False)
            self.assertEqual(job.phase, "done")
            self.assertFalse(expected_package.exists())
            self.assertFalse(expected_original.exists())
            self.assertTrue(job.file.is_file())
            self.assertFalse((Path(folder) / "state" / f"{job.id}.upload").exists())

            fallback = jobs.submit("damaged.epub", [], kind="file", upload=b"bad book", companion=True)
            fallback_digest = hashlib.sha256(b"bad book").hexdigest()
            fallback_package = self.library / "items" / hashlib.sha256(f"file:{fallback_digest}".encode()).hexdigest() / "package.json"
            self.assertEqual(fallback.phase, "done")
            self.assertTrue(fallback_package.exists())
            self.assertFalse((Path(folder) / "state" / f"{fallback.id}.upload").exists())

    def test_only_a_newer_matching_readable_book_supersedes_a_failed_attempt(self):
        with patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)):
            job = jobs.submit("damaged.epub", [], kind="file", upload=b"bad book")
        self.assertTrue(job.error)
        material_id = f"file:{job.digest}"
        item_folder = self.library / "items" / jobs.item_folder_name(material_id)
        package_path = item_folder / "package.json"
        for identity, body, offset in [(material_id, "", 1), ("another", "Text", 1), (material_id, "Text", -1), (material_id, "Text", 1)]:
            jobs.write_item_folder(item_folder, Delivery({"material": {"id": identity, "kind": "article"}, "body": body}, {}))
            stamp = jobs._state_file(job).stat().st_mtime + offset
            os.utime(package_path, (stamp, stamp))
            visible = [item["id"] for item in self.client.get("/jobs").json()]
            self.assertEqual(job.id in visible, not (identity == material_id and body and offset > 0))

    def test_library_publish_failure_marks_job_failed_instead_of_done(self):
        delivery = package("https://example.com/publish-fail", Document("# Title\n\nBody.", "Title"), [])
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("jobs.import_link", return_value=delivery),
            patch("jobs._publish_to_library", side_effect=OSError("disk full")),
        ):
            job = self.client.post("/jobs?companion=true", json={"url": "https://example.com/publish-fail"}).json()
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)
        self.assertEqual(status["phase"], "failed")
        self.assertIn("disk full", status["error_detail"])

    def test_list_jobs_returns_active_jobs_with_file_digest(self):
        release = threading.Event()

        def slow_file(name, data, web, report):
            report("ocr", 3, 10)
            release.wait(10)
            return Delivery({"material": {"id": f"file:{hashlib.sha256(data).hexdigest()}"}}, {})

        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("jobs.import_file", slow_file),
        ):
            payload = b"%PDF-book"
            started = self.client.post("/files", params={"name": "book.pdf"}, content=payload).json()
            deadline = time.time() + 5
            while self.client.get(f"/jobs/{started['id']}").json()["stage"] != "ocr" and time.time() < deadline:
                time.sleep(0.01)
            active = self.client.get("/jobs", params={"active": "true"}).json()
            self.assertEqual(len(active), 1)
            self.assertEqual(active[0]["id"], started["id"])
            self.assertEqual(active[0]["digest"], hashlib.sha256(payload).hexdigest())
            release.set()
            while self.client.get(f"/jobs/{started['id']}").json()["phase"] in ("queued", "running"):
                time.sleep(0.01)
            self.assertEqual(self.client.get("/jobs", params={"active": "true"}).json(), [])
            self.assertEqual(len(self.client.get("/jobs").json()), 1)

    def test_job_files_persist_under_application_support_not_tmp(self):
        self.assertEqual(DEFAULT_JOB_FILES.parts[-3:], ("Application Support", "REED", "jobs"))

    def test_service_lifespan_restores_saved_jobs_on_startup(self):
        with patch("service.jobs.restore") as restore:
            with TestClient(app, headers={"Authorization": "Bearer test-token"}) as client:
                self.assertEqual(client.get("/health").status_code, 200)
        restore.assert_called_once()

    def test_captions_retry_route_fetches_captions_or_surfaces_structured_error(self):
        anonymous = TestClient(app)
        self.assertEqual(anonymous.post("/jobs/captions", json={"url": "https://youtu.be/abcdefghijk"}).status_code, 401)

        video_delivery = package(
            "https://youtu.be/abcdefghijk",
            Video("abcdefghijk", "Lecture", "Channel", [(0.0, "Hello"), (1.5, "World")]),
            [],
        )
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("jobs.import_captions", return_value=video_delivery),
        ):
            started = self.client.post("/jobs/captions", json={"url": "https://youtu.be/abcdefghijk"})
            self.assertEqual(started.status_code, 202)
            job_id = started.json()["job_id"]
            while (status := self.client.get(f"/jobs/{job_id}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)
            self.assertEqual(status["phase"], "done")
            self.assertIsNone(status["error"])
            self.assertEqual(status["warnings"], [])
            pkg_response = self.client.get(f"/jobs/{job_id}/package")
            self.assertEqual(pkg_response.status_code, 200)
            with tarfile.open(fileobj=io.BytesIO(pkg_response.content)) as archive:
                decoded = json.loads(archive.extractfile("package.json").read())
            self.assertEqual(decoded["body"], "Hello\n\nWorld")
            self.assertNotIn("warnings", decoded)

        failure = ImportFailure(
            "fetchingAssets",
            "Captions could not be loaded",
            code="captions_unavailable",
            detail="HTTP 429 Too Many Requests",
            retry_action="retry_captions",
        )
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("jobs.import_captions", side_effect=failure),
        ):
            started = self.client.post("/jobs/captions", json={"url": "https://youtu.be/abcdefghijk"})
            job_id = started.json()["job_id"]
            while (status := self.client.get(f"/jobs/{job_id}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)
        self.assertEqual(status["phase"], "failed")
        self.assertEqual(status["error"], "Captions could not be loaded")
        self.assertEqual(status["error_code"], "captions_unavailable")
        self.assertIn("429", status["error_detail"])

    def test_known_fetch_errors_map_to_concise_plain_language_job_errors(self):
        cases = [
            (DnsError("dead.example", "nodename"), "dns_error", "Site could not be reached"),
            (NetworkError("connection reset"), "network_error", "Site could not be reached"),
            (HttpStatusError(403, "https://paywall.example/a"), "access_denied", "Page requires login or subscription"),
            (HttpStatusError(404, "https://gone.example/a"), "not_found", "Page was not found"),
            (HttpStatusError(429, "https://busy.example/a"), "rate_limited", "Site temporarily rate-limited requests"),
            (HttpStatusError(503, "https://down.example/a"), "site_unavailable", "Site is temporarily unavailable"),
            (SizeLimitError(1024), "size_limit", "File or page is too large to import"),
            (BrowserError("tab crashed"), "browser_error", "Could not load page in browser"),
        ]
        for index, (error, expected_code, expected_summary) in enumerate(cases):
            url = f"https://example.com/err-{index}"
            with (
                tempfile.TemporaryDirectory() as folder,
                patch("jobs._FILES", Path(folder)),
                patch.dict(jobs._JOBS, {}, clear=True),
                patch("jobs.import_link", side_effect=error),
                patch("jobs.LIVE", fakes.web()),
            ):
                job = self.client.post("/jobs", json={"url": url}).json()
                while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] in ("queued", "running"):
                    time.sleep(0.02)
            self.assertEqual(status["phase"], "done")
            self.assertEqual(status["error"], expected_summary)
            self.assertEqual(status["error_code"], expected_code)
            self.assertIn(url, status["error_detail"])

    def test_job_status_surfaces_package_warnings(self):
        warning = UserIssue(
            code="captions_unavailable",
            summary="Captions could not be loaded",
            detail="429 Too Many Requests",
            retry_action="retry_captions",
        )
        delivery = package(
            "https://youtu.be/abcdefghijk",
            Video("abcdefghijk", "Talk", "Channel", cues=(), warnings=(warning,)),
            [],
        )
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch("jobs.import_link", return_value=delivery),
        ):
            job = self.client.post("/jobs", json={"url": "https://youtu.be/abcdefghijk"}).json()
            while (status := self.client.get(f"/jobs/{job['id']}").json())["phase"] in ("queued", "running"):
                time.sleep(0.02)
        self.assertEqual(status["phase"], "done")
        self.assertIsNone(status["error"])
        self.assertEqual(status["warnings"], [warning.to_dict()])


if __name__ == "__main__":
    unittest.main()
