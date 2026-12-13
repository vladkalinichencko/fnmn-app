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


class ServiceTests(unittest.TestCase):
    def setUp(self):
        patcher = patch.dict(os.environ, {"REED_TOKEN": "test-token"})
        patcher.start()
        self.addCleanup(patcher.stop)
        self.client = TestClient(app, headers={"Authorization": "Bearer test-token"})

    def test_every_route_requires_the_token(self):
        anonymous = TestClient(app)
        self.assertEqual(anonymous.get("/health").status_code, 401)
        self.assertEqual(anonymous.post("/jobs", json={"url": "https://example.com"}).status_code, 401)
        self.assertEqual(self.client.get("/health").json(), {"status": "ok"})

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
        self.assertTrue(companion["companion"])
        self.assertNotEqual(file["id"], companion_file["id"])
        self.assertFalse(file["companion"])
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
            book.writestr("2.xhtml", "<html><body><p>Last chapter.</p></body></html>")
            book.writestr("1.xhtml", '<html><body><p>First chapter.</p><img src="picture.png"/></body></html>')
            book.writestr("picture.png", PICTURE)

        status, result = self._package_of_file("notes.EPUB", data.getvalue())
        self.assertIsNone(status["error"])
        self.assertEqual(result["material"]["title"], "Two parts")
        self.assertEqual(result["material"]["byline"], "Reader")
        self.assertEqual(result["material"]["id"], "file:" + hashlib.sha256(data.getvalue()).hexdigest())
        self.assertLess(result["body"].index("First chapter."), result["body"].index("Last chapter."))
        with tarfile.open(fileobj=io.BytesIO(self.client.get(f"/jobs/{status['id']}/package").content)) as archive:
            _, image = archive.getnames()
            self.assertIn(image, result["body"])
            self.assertTrue(archive.extractfile(image).read())

    def test_unreadable_epub_keeps_the_file_identity_and_explains_the_failure(self):
        status, result = self._package_of_file("damaged.epub", b"bad book")
        self.assertEqual(status["error_code"], "epub_failed")
        self.assertEqual(result["material"]["id"], "file:" + hashlib.sha256(b"bad book").hexdigest())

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

    def test_companion_original_survives_restart_until_acknowledgement(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("jobs._FILES", Path(folder)),
            patch.dict(jobs._JOBS, {}, clear=True),
            patch.object(jobs._POOL, "submit", side_effect=lambda fn, job: fn(job)),
        ):
            for name in ("notes.md", "damaged.epub"):
                job = jobs.submit(name, [], kind="file", upload=b"saved", companion=True)
                original = Path(folder) / "state" / f"{job.id}.upload"
                jobs._JOBS.clear()
                jobs.restore()
                self.assertTrue(jobs.find(job.id).status()["companion"])
                self.assertEqual(original.read_bytes(), b"saved")
                if job.error is None:
                    self.assertEqual(jobs.submit(name, [], kind="file", upload=b"saved", companion=True).id, job.id)
                jobs.forget(job.id)
                self.assertFalse(original.exists())

    def test_job_files_persist_under_application_support_not_tmp(self):
        self.assertEqual(jobs._FILES.parts[-3:], ("Application Support", "REED", "jobs"))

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
