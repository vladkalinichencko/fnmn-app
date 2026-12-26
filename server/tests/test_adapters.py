import bz2
import gzip
import hashlib
import html
import io
import json
import lzma
import sys
import tarfile
import unittest
from concurrent.futures import CancelledError
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import MagicMock, patch

import pymupdf

from adapters import pdf as pdf_adapter
from adapters import x as x_adapter
from adapters import youtube
from adapters.arxiv import paper_id, unpack_source
from adapters.youtube import cues_from_timedtext
from importer import import_link
from net.errors import HttpStatusError
from package import Document, ImportFailure, Video, describe_error, package, package_file, write_delivery
from sources import source_kind
from tests import fakes


def archive(files: dict[str, bytes]) -> bytes:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as packed:
        for name, blob in files.items():
            info = tarfile.TarInfo(name)
            info.size = len(blob)
            packed.addfile(info, io.BytesIO(blob))
    return buffer.getvalue()


def _one_page_pdf(heading: str, paragraph: str) -> bytes:
    document = pymupdf.open()
    page = document.new_page()
    page.insert_text((72, 80), heading, fontsize=16)
    page.insert_text((72, 120), paragraph, fontsize=11)
    blob = document.tobytes()
    document.close()
    return blob


PAPER = b"""\\documentclass{article}
\\title{Local title}
\\author{Local author}
\\begin{document}
\\maketitle
\\begin{abstract}
Tokens.
\\end{abstract}
\\input{sections/intro}
\\section{Model}
The \\( \\sigma \\)-algebra.
\\[
E = mc^2
\\]
\\begin{equation}
a = b
\\end{equation}
\\includegraphics{figures/plot.png}
\\cite{vaswani}
% \\input{secret}
\\end{document}
"""

ATOM = """<?xml version="1.0"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <title>Attention Is All You Need</title>
    <author><name>Ashish Vaswani</name></author>
    <author><name>Noam Shazeer</name></author>
  </entry>
</feed>
"""


class SourceTests(unittest.TestCase):
    def test_kind_matches_the_app_classifier(self):
        rows = json.loads((Path(__file__).resolve().parents[2] / "fixtures/capture-sources.json").read_text())
        for row in rows:
            self.assertEqual(source_kind(row["url"]), row["source"], row["url"])

    def test_claude_share_is_prepared_by_the_server_while_the_app_routes_it_as_a_web_link(self):
        self.assertEqual(source_kind("https://claude.ai/share/0a1b2c3d-0000-4000-8000-000000000001"), "claude")

    def test_paper_id_keeps_version_and_old_category(self):
        self.assertEqual(paper_id("https://arxiv.org/abs/1706.03762v2"), "1706.03762v2")
        self.assertEqual(paper_id("https://arxiv.org/pdf/1706.03762.pdf"), "1706.03762")
        self.assertEqual(paper_id("https://arxiv.org/abs/hep-th/9901001"), "hep-th/9901001")
        self.assertIsNone(paper_id("https://arxiv.org/"))


class AdapterTests(unittest.TestCase):
    def test_shared_pages_embed_known_scripts_once_per_download(self):
        widget = """<script src="https://cdn.tailwindcss.com"></script>
        <script type="module">import pako from 'https://cdnjs.cloudflare.com/ajax/libs/pako/2.1.0/pako.esm.min.js'</script>"""
        blocks = [{"type": "tool_use", "name": "show_widget", "input": {"widget_code": page}}
                  for page in (widget, widget.replace("esm.min.js", "esm.mjs"))]
        payload = {"chat_messages": [{"sender": "assistant", "content": blocks}]}
        url = "https://claude.ai/share/fab985b4-bde0-4f98-be0e-45d675b606ce"
        fetch = MagicMock(return_value=b"export default {}")
        result = import_link(url, [], fakes.web(lambda url: json.dumps(payload), fetch))
        self.assertEqual(fetch.call_count, 2)
        for page in result.files.values():
            self.assertEqual(page.count(b"data:text/javascript;base64,"), 2)
        fetch.side_effect = OSError("offline")
        result = import_link(url, [], fakes.web(lambda url: json.dumps(payload), fetch))
        self.assertIn("reed-interactive", result.package["body"])
        self.assertIn("warnings", result.package)

    def test_grok_resolves_chart_cards_from_the_full_transcript(self):
        share = "bGVnYWN5_e5fa4740-3ddc-4840-9a3a-c18102d6c761"
        config = {"type": "line", "data": {"labels": ["2025", "2026"], "datasets": [
            {"label": "Exposure", "data": [83, 92]}, {"label": "Total", "data": [91, 93]},
        ]}}
        marker = '<grok:render card_id="d4b77a" card_type="chart_card" type="render_chart"></grok:render>'
        card = {"id": "d4b77a", "cardType": "chart_card"}
        responses = [
            {"sender": "human", "message": "Question"},
            {"sender": "assistant", "message": f"Before{marker}After", "cardAttachmentsJson": [
                json.dumps(dict(card, isLoading=True, config="")), json.dumps(dict(card, config=json.dumps(config))),
            ]},
        ]

        def fetch(url):
            self.assertEqual(url, f"https://grok.com/rest/app-chat/share_links/{share}")
            return json.dumps({"conversation": {"title": "Chat"}, "responses": responses})

        result = import_link(f"https://grok.com/share/{share}", [], fakes.web(fetch))
        body = result.package["body"]
        (path,) = result.files
        self.assertIn("> Question\n\nBefore\n\n```reed-interactive\n" + path + "\n```\n\nAfter", body)
        for label in ("2025", "2026", "Total", "Exposure", "93"):
            self.assertIn(label, result.files[path].decode())

    def test_deepseek_packages_vega_data_and_visualizers_without_running_html_examples(self):
        spec = {
            "mark": {"type": "bar"},
            "encoding": {"x": {"field": "day"}, "y": {"field": "min", "stack": "zero"}, "color": {"field": "type"}},
            "data": {"values": [{"day": "Mon", "type": "A", "min": 25}, {"day": "Mon", "type": "B", "min": 20}]},
        }
        widget = '<BDS:VISUALIZER><input type="range"><canvas></canvas><script>draw()</script></BDS:VISUALIZER>'
        code = "```html\n<html><canvas></canvas></html>\n```"
        response = f"<BDS:chart>{json.dumps(spec)}</BDS:chart>\n\n{code}\n\n{widget}"
        messages = [
            {"role": "USER", "fragments": [{"type": "REQUEST", "content": widget}]},
            {"role": "ASSISTANT", "fragments": [{"type": "RESPONSE", "content": response}]},
        ]
        payload = {"data": {"biz_data": {"messages": messages}}}
        result = import_link("https://chat.deepseek.com/share/jdfb93ey784ce4956y", [], fakes.web(lambda url: json.dumps(payload)))
        body = result.package["body"]
        self.assertEqual(body.count("reed-interactive"), 2)
        self.assertIn(code, body)
        chart, visual = result.files.values()
        self.assertIn(b'"stacked": true', chart)
        self.assertIn(b"Mon", chart)
        self.assertIn(b"draw()", visual)

    def test_gemini_reads_both_transcripts_and_links_hosted_visuals(self):
        url = "https://gemini.google.com/share/b46c488b3399"
        page = """
        <h1>Script</h1><user-query><p class="query-text-line">Calculate</p></user-query>
        <message-content><pre>print(1)</pre></message-content>
        <section data-test-id="user-query"><div data-testid="user-prompt-content"><p>Plot</p></div></section>
        <section data-test-id="model-response"><p>Result</p><iframe title="Interactive preview" src="shim.html"></iframe>
        <button>content_copy</button></section>"""
        browser = MagicMock()
        tab = browser.return_value.__enter__.return_value
        tab.render.return_value = page
        tab.response_text.return_value = ""
        web = fakes.web(browser=browser)
        body = import_link(url, [], web).package["body"]
        self.assertIn("> Calculate\n\n```\nprint(1)", body)
        self.assertIn("> Plot\n\nResult", body)
        self.assertIn(f"[Open interactive preview in Gemini]({url})", body)
        self.assertNotIn("content_copy", body)
        self.assertNotIn("shim.html", body)
        widget = '<!DOCTYPE html><html><body><script class="injected-abc">bridge()</script><button>Plot</button></body></html>'
        answer = [None] * 42 + [[widget]]
        data = [[None, [[None, None, None, [[[]]]], [None, None, None, [[answer]]]]]]
        tab.response_text.return_value = ")]}'\n\n123\n" + json.dumps([["wrb.fr", "ujx1Bf", json.dumps(data)]])
        delivery = import_link(url, [], web)
        (path,) = delivery.files
        self.assertIn(path, delivery.package["body"])
        self.assertIn(b"<button>Plot</button>", delivery.files[path])
        self.assertNotIn(b"bridge()", delivery.files[path])
        answer_data = {"constrainedChildren": [{"assistedUiContent": {"htmlCode": widget}}]}
        turns = [{"response": {"selectedParsedResponse": {"constrainedChildren": []}}}, {"response": {"selectedParsedResponse": answer_data}}]
        shared = {"content": {"conversation": {"turns": turns}}}
        chunk = {"data": {"viewer": {"rpcs": {"getSharedConversation": {"sharedConversation": shared}}}}}
        preload = {"events": [{"id": "sharedConversation:0", "kind": "chunk", "chunk": "[" + json.dumps(chunk).replace("<", "\\u003c")}]}
        tab.response_text.return_value = ""
        tab.render.return_value = page + f'<script data-bg3-relay-preload>{json.dumps(preload)}</script>'
        self.assertEqual(import_link(url, [], web).files, delivery.files)
        tab.render.return_value = "<h1>Sign in</h1>"
        with self.assertRaises(ImportFailure):
            import_link(url, [], web)

    def test_data_remains_readable_without_a_chart_renderer(self):
        chart = {"xKey": "chip", "series": [{"dataKey": "speed", "label": "Decode", "valueSuffix": " tok/s"}],
                 "data": [{"chip": "M1 Pro", "speed": 28}, {"chip": "M4 Max", "speed": 116}]}
        content = {"content_type": "genui", "charts_widget_v2": {"content": chart}}
        payload = {"linear_conversation": [{"author": {"role": "assistant"}, "content": content}]}
        result = import_link("https://chatgpt.com/share/abc", [], fakes.web(lambda url: json.dumps(payload)))
        self.assertIn("| M4 Max | 116 tok/s |", result.package["body"])

    def test_chatgpt_imports_generated_markdown_with_charts_apps_and_links(self):
        chart = {"xKey": "chip", "series": [{"dataKey": "speed", "label": "Decode", "valueSuffix": " tok/s"}],
                 "data": [{"chip": "M1 Pro", "speed": 28}, {"chip": "M4 Max", "speed": 116}]}
        parts = ["urlModelhttps://example.org/model", "```html\n<button>Example</button>\n```"]
        for kind in ("line", "bar", "scatter"):
            chart["chartType"] = kind
            if kind == "scatter":
                chart["data"] = [{"chip": 3.85, "speed": 48.2}, {"chip": 4.72, "speed": 67.1}]
            parts.append("genui" + json.dumps({"charts_widget_v2": {"content": chart}}) + "")
        parts.append("App source (HTML and JavaScript)\n\n```html\n\n<script>run()</script>\n\n```")
        message = {
            "author": {"role": "assistant"},
            "content": {"parts": ["<box><Chart/></box>"]},
            "metadata": {"model_dil_v2": {"fallbackMarkdown": "\n\n".join(parts)}, "genui_components": [{"type": "app_block"}]},
        }
        delivery = import_link("https://chatgpt.com/share/abc", [], fakes.web(lambda url: json.dumps({"linear_conversation": [message]})))
        body = delivery.package["body"]
        self.assertEqual(body.count("reed-interactive"), 4)
        self.assertIn("[Model](https://example.org/model)", body)
        self.assertIn("<button>Example</button>", body)
        self.assertNotIn("<Chart", body)
        self.assertNotIn("App source", body)
        pages = [delivery.files[path].decode() for path in delivery.files]
        for kind, page in zip(("line", "bar", "scatter"), pages[:3], strict=True):
            self.assertIn(f'"chartType": "{kind}"', page)
            self.assertIn("Decode", page)
            self.assertNotIn("https://", page)
        self.assertIn("M4 Max", pages[0])
        self.assertIn("<script>run()</script>", pages[3])

    def test_deepseek_keeps_only_visible_turns_and_reports_expired_shares(self):
        url = "https://chat.deepseek.com/share/p4dznz4o390akwu2ho"
        messages = [
            {"role": "USER", "fragments": [{"type": "REQUEST", "content": "First"}]},
            {"role": "ASSISTANT", "fragments": [{"type": "THINK", "content": "private"}, {"type": "RESPONSE", "content": r"\(x\)"}]},
            {"role": "USER", "fragments": [{"type": "REQUEST", "content": "Next"}]},
            {"role": "ASSISTANT", "fragments": [{"type": "RESPONSE", "content": "```py\nprint(1)\n```"}]},
        ]
        data = {"biz_data": {"title": "Shared Conversation", "messages": messages}}

        def fetch(endpoint):
            self.assertEqual(endpoint, "https://chat.deepseek.com/api/v0/share/content?share_id=p4dznz4o390akwu2ho")
            return json.dumps({"data": data})

        body = import_link(url, [], fakes.web(fetch)).package["body"]
        self.assertIn("> First\n\n$x$\n\n> Next\n\n```py\nprint(1)", body)
        self.assertNotIn("private", body)
        data = {"biz_data": None, "biz_msg": "original session deleted"}
        with self.assertRaisesRegex(ImportFailure, "original session deleted"):
            import_link(url, [], fakes.web(fetch))

    def test_arxiv_bounds_each_compressed_source_format(self):
        source = gzip.decompress(archive({"main.tex": b"content"}))
        for compress in (gzip.compress, bz2.compress, lzma.compress):
            packed = compress(source)
            self.assertEqual(unpack_source(packed), ({"main.tex": "content"}, {}))
            with patch("adapters.arxiv._MAX_EXPANDED", 1024), self.assertRaisesRegex(ValueError, "larger"):
                unpack_source(packed)

    def test_arxiv_rejects_collisions_and_oversize_expansion(self):
        with self.assertRaisesRegex(ValueError, "duplicate"):
            unpack_source(archive({"main.tex": b"first", "./main.tex": b"second"}))
        with self.assertRaisesRegex(ValueError, "larger"):
            unpack_source(archive({"main.tex": b"a" * 8_000_001}))

    def test_arxiv_source_becomes_the_same_markdown_package(self):
        blob = archive({
            "main.tex": PAPER,
            "sections/intro.tex": b"\\section{Intro}\nSee the model.\n",
            "secret.tex": b"HIDDEN\n",
            "figures/plot.png": b"png-bytes",
        })
        seen = []

        def fetch_text(url):
            seen.append(url)
            return ATOM

        def fetch_bytes(url):
            seen.append(url)
            return blob

        delivered = import_link("https://arxiv.org/abs/1706.03762v2", [], fakes.web(fetch_text, fetch_bytes))
        package = delivered.package
        body = package["body"]
        self.assertEqual(package["material"]["sourceURL"], "https://arxiv.org/abs/1706.03762v2")
        self.assertEqual(package["material"]["title"], "Attention Is All You Need")
        self.assertEqual(package["material"]["byline"], "Ashish Vaswani, Noam Shazeer")
        self.assertIn("https://export.arxiv.org/e-print/1706.03762v2", seen)
        self.assertIn("## Intro", body)
        self.assertIn("## Model", body)
        self.assertIn("$ \\sigma $", body)
        self.assertIn("E = mc^2", body)
        self.assertIn("a = b", body)
        self.assertIn("[vaswani]", body)
        self.assertNotIn("HIDDEN", body)
        self.assertNotIn("\\input", body)
        image = next(iter(delivered.files))
        self.assertIn(image, body)
        self.assertEqual(delivered.files[image], b"png-bytes")
        self.assertEqual(package["sections"], [])
        self.assertEqual(package["blocks"], [])

    def test_arxiv_pdf_goes_through_the_pdf_pipeline(self):
        pdf = _one_page_pdf("Introduction", "The transformer uses attention.")
        transcribed = Document("# Introduction\n\nThe transformer uses attention.\n", "Attention Is All You Need")
        with patch("adapters.pdf.transcribe", return_value=transcribed) as transcribe:
            package = import_link("https://arxiv.org/abs/1706.03762", [], fakes.web(lambda url: ATOM, lambda url: pdf)).package
        self.assertEqual(transcribe.call_args.args[:3], (pdf, "Attention Is All You Need", "Ashish Vaswani, Noam Shazeer"))
        self.assertIn("The transformer uses attention.", package["body"])

    def test_x_post_becomes_an_article_with_its_photo_and_quote(self):
        payload = (Path(__file__).parent / "fixtures" / "x-thread-root.json").read_text(encoding="utf-8")

        def fetch_text(url):
            self.assertIn("api.fxtwitter.com/i/status/2117642301442752692", url)
            return payload

        delivery = import_link("https://x.com/ravfogel/status/2117642301442752692", [], fakes.web(fetch_text, lambda url: b"jpg-bytes"))
        package = delivery.package
        self.assertEqual(package["material"]["byline"], "Shauli Ravfogel")
        self.assertIn("So how can Astra read neural network weights?", package["body"])
        self.assertIn("https://x.com/rikiyatakehi/status/2117313742891327994", package["body"])
        self.assertNotIn("t.co/JKjY2S5KZ1", package["body"])
        self.assertIn("> We asked GPT-6 Astra", package["body"])
        images = [name for name in delivery.files if name.endswith(".jpg")]
        self.assertEqual(len(images), 1)
        self.assertEqual(delivery.files[images[0]], b"jpg-bytes")
        self.assertIn(images[0], package["body"])

    def test_a_link_to_a_threads_reply_imports_the_thread_above_it(self):
        root = json.loads((Path(__file__).parent / "fixtures" / "x-thread-root.json").read_text(encoding="utf-8"))
        reply = {"__typename": "Tweet", "id_str": "2118000000000000001", "text": "Part two of the thread [2/10]",
                 "created_at": "2026-11-03T15:40:00.000Z", "user": root["user"], "entities": {"urls": []}, "parent": root}

        def fetch_text(url):
            return json.dumps(root) if "id=2117642301442752692" in url else json.dumps(reply)

        delivery = import_link("https://x.com/ravfogel/status/2118000000000000001", [], fakes.web(fetch_text, lambda url: b""))
        body = delivery.package["body"]
        self.assertLess(body.index("So how can Astra read"), body.index("Part two of the thread"))
        self.assertIn("[thread on X](https://x.com/ravfogel/status/2117642301442752692)", body)
        self.assertNotIn("## ", body)

    def test_the_readers_conversation_gives_the_threads_continuation(self):
        from adapters import x

        markup = (Path(__file__).parent / "fixtures" / "x-thread-dom.html").read_text(encoding="utf-8")
        sections = x._continuations(markup, "ravfogel", "2117642301442752692", lambda url: b"jpg", Document(""))
        texts = "\n\n".join(sections)
        self.assertEqual(len(sections), 2)
        self.assertIn("Exp 3 (no input/output layers)", texts)
        self.assertIn("Kudos to the authors", texts)
        self.assertFalse(any("Yeah, when I read how it was done" in section for section in sections))

    def test_the_article_view_gives_title_author_paragraphs_and_pictures(self):
        from adapters import x

        markup = (Path(__file__).parent / "fixtures" / "x-article-dom.html").read_text(encoding="utf-8")
        title, author, paragraphs, images = x._article_parts(markup)
        self.assertEqual(title, "The Myth of Overparameterization")
        self.assertEqual(author, "deep Manifold")
        self.assertIn("Modern neural networks are commonly described as overparameterized", "\n\n".join(paragraphs))
        self.assertGreaterEqual(len(images), 3)

    def test_a_thread_import_still_works_without_the_reader(self):
        root = json.loads((Path(__file__).parent / "fixtures" / "x-thread-root.json").read_text(encoding="utf-8"))
        reply = {"__typename": "Tweet", "id_str": "2118000000000000001", "text": "Part two of the thread [2/10]",
                 "created_at": "2026-11-03T15:40:00.000Z", "user": root["user"], "entities": {"urls": []}, "parent": root}

        def fetch_text(url):
            return json.dumps(root) if "id=2117642301442752692" in url else json.dumps(reply)

        delivery = import_link("https://x.com/ravfogel/status/2118000000000000001", [], fakes.web(fetch_text, lambda url: b"jpg"))
        self.assertIn("Part two of the thread", delivery.package["body"])
        self.assertEqual(delivery.package["warnings"][0]["code"], "x_thread_unverified")

    def test_x_missing_post_and_rejected_requests_are_distinct(self):
        url = "https://x.com/TeksEdge/status/2118390726367256986"
        for result, code in (
            ("{}", "x_post_unavailable"),
            (HttpStatusError(403, url), "access_denied"),
            (HttpStatusError(429, url), "rate_limited"),
        ):
            with self.subTest(code=code), self.assertRaises(ImportFailure) as caught:
                import_link(url, [], fakes.web(MagicMock(side_effect=[result])))
            self.assertEqual(describe_error(caught.exception).code, code)

    def test_fxtwitter_payload_normalizes_photos_video_facets_and_quotes(self):
        payload = {
            "code": 200,
            "tweet": {
                "id": "2118390726367256986",
                "url": "https://x.com/TeksEdge/status/2118390726367256986",
                "text": "New post https://t.co/abc123",
                "raw_text": {
                    "text": "New post https://t.co/abc123",
                    "facets": [{"type": "url", "original": "https://t.co/abc123", "replacement": "https://example.org/paper"}],
                },
                "author": {"name": "David Hendrickson", "screen_name": "TeksEdge"},
                "media": {
                    "all": [
                        {"type": "photo", "url": "https://pbs.twimg.com/media/abc.jpg?name=orig"},
                        {
                            "type": "video",
                            "thumbnail_url": "https://pbs.twimg.com/thumb.jpg",
                            "formats": [
                                {"container": "m3u8", "url": "https://video.twimg.com/stream.m3u8"},
                                {"container": "mp4", "url": "https://video.twimg.com/high.mp4", "bitrate": 800000},
                            ],
                        },
                    ]
                },
                "quote": {
                    "id": "99",
                    "author": {"name": "Quoted Author", "screen_name": "quoted"},
                    "raw_text": {"text": "Quoted claim", "facets": []},
                },
            },
        }
        fetched_urls = []

        def fetch_bytes(asset_url):
            fetched_urls.append(asset_url)
            return b"img"

        delivery = import_link(
            "https://x.com/TeksEdge/status/2118390726367256986",
            [],
            fakes.web(lambda url: json.dumps(payload), fetch_bytes),
        )
        body = delivery.package["body"]
        self.assertEqual(delivery.package["material"]["byline"], "David Hendrickson")
        self.assertIn("https://example.org/paper", body)
        self.assertNotIn("t.co/abc123", body)
        self.assertIn("> Quoted claim", body)
        self.assertIn("https://video.twimg.com/stream.m3u8", body)
        self.assertIn("https://pbs.twimg.com/media/abc.jpg?name=large", fetched_urls)

    def test_fxtwitter_article_entity_with_empty_url_does_not_corrupt_text(self):
        post = {
            "id_str": "2132423226504445954",
            "text": "i wrote the paper",
            "entities": {
                "urls": [
                    {"url": "", "expanded_url": "https://x.com/i/article/2132423226504445954"},
                ],
            },
        }
        self.assertEqual(x_adapter.expand_urls(post["text"], post), "i wrote the paper")

    def test_x_missing_media_keeps_the_post_and_stream(self):
        payload = (Path(__file__).parent / "fixtures" / "x-video-post.json").read_text()
        web = fakes.web(lambda url: payload, MagicMock(side_effect=OSError("offline")))
        delivery = import_link("https://x.com/ryolu_/status/2119586846657454152", [], web)
        self.assertIn("reed-video", delivery.package["body"])
        self.assertIn("x_media_unavailable", {issue["code"] for issue in delivery.package["warnings"]})
        self.assertFalse(delivery.files)

    def test_a_video_post_stays_a_post_with_the_video_linked(self):
        payload = (Path(__file__).parent / "fixtures" / "x-video-post.json").read_text(encoding="utf-8")
        delivery = import_link("https://x.com/ryolu_/status/2119586846657454152", [], fakes.web(lambda url: payload, lambda url: b"jpg"))
        material = delivery.package["material"]
        self.assertEqual(material["kind"], "article")
        self.assertEqual(material["sourceURL"], "https://x.com/ryolu_/status/2119586846657454152")
        self.assertEqual(len(delivery.files), 1)
        poster_path = next(iter(delivery.files))
        self.assertIn(
            f"```reed-video\nhttps://video.twimg.com/amplify_video/2119584955290595328/pl/P0UJr2qw4OHDc1BT.m3u8?v=c99\n{poster_path}\n```",
            delivery.package["body"],
        )

    def test_a_video_post_without_stream_falls_back_to_link(self):
        post = {
            "__typename": "Tweet",
            "id_str": "2119586846657454199",
            "text": "Watch this clip",
            "created_at": "2026-11-12T10:00:00.000Z",
            "user": {"name": "tester", "screen_name": "tester"},
            "entities": {"urls": []},
            "mediaDetails": [
                {
                    "type": "video",
                    "expanded_url": "https://x.com/tester/status/2119586846657454199/video/1",
                    "video_info": {"variants": []},
                }
            ],
        }
        delivery = import_link(
            "https://x.com/tester/status/2119586846657454199",
            [],
            fakes.web(lambda url: json.dumps(post), lambda url: b""),
        )
        self.assertNotIn("```reed-video", delivery.package["body"])
        self.assertIn("[video](https://x.com/tester/status/2119586846657454199/video/1)", delivery.package["body"])

    def test_a_post_that_is_only_an_article_card_reads_the_article(self):
        post = {"__typename": "Tweet", "id_str": "2094833633983107384", "text": "https://t.co/aaaa",
                "created_at": "2026-09-01T00:00:00.000Z", "user": {"name": "deep Manifold"},
                "entities": {"urls": [{"url": "https://t.co/aaaa",
                                       "expanded_url": "https://x.com/i/article/2094832549705179136"}]}}

        with self.assertRaises(ImportFailure) as caught:
            import_link("https://x.com/betatomorrow/status/2094833633983107384", [], fakes.web(lambda url: json.dumps(post), lambda url: b""))
        self.assertIn("article", str(caught.exception).lower())

    def test_a_post_with_words_and_an_article_link_stays_a_post(self):
        post = {"__typename": "Tweet", "id_str": "2089785345240129576", "text": "Read this. https://t.co/ciKubFvBK8",
                "created_at": "2026-08-18T00:00:00.000Z", "user": {"name": "kepano"},
                "entities": {"urls": [{"url": "https://t.co/ciKubFvBK8",
                                       "expanded_url": "https://x.com/i/article/2089772224790319104"}]}}

        delivery = import_link("https://x.com/kepano/status/2089785345240129576", [], fakes.web(lambda url: json.dumps(post), lambda url: b""))
        self.assertIn("Read this.", delivery.package["body"])
        self.assertIn("https://x.com/i/article/2089772224790319104", delivery.package["body"])
        self.assertIn("[article on X](https://x.com/i/article/2089772224790319104)", delivery.package["body"])

    def test_expand_urls_strips_raw_x_article_urls_and_keeps_other_urls(self):
        article_url = "https://x.com/i/article/2089772224790319104"
        post = {
            "id_str": "2089785345240129576",
            "text": "Read this. https://t.co/ciKubFvBK8",
            "entities": {"urls": [{"url": "https://t.co/ciKubFvBK8", "expanded_url": article_url}]},
        }
        self.assertEqual(x_adapter.expand_urls(article_url, {"entities": {"urls": []}}), "")
        self.assertEqual(x_adapter.expand_urls(post["text"], post), "Read this.")
        self.assertEqual(
            x_adapter.expand_urls(
                "Lead paragraph http://twitter.com/i/article/2089772224790319104?s=20 continues.",
                {"entities": {"urls": []}},
            ),
            "Lead paragraph continues.",
        )
        self.assertEqual(
            x_adapter.expand_urls(
                "First line\n\nhttps://mobile.x.com/i/article/2089772224790319104#top\n\nSecond line",
                {"entities": {"urls": []}},
            ),
            "First line\n\nSecond line",
        )
        kept = "See https://x.com/ravfogel/status/2117642301442752692 and https://example.org/i/article/123"
        self.assertEqual(x_adapter.expand_urls(kept, {"entities": {"urls": []}}), kept)
        linked = f"[Read the article]({article_url})"
        self.assertEqual(x_adapter.expand_urls(linked, {"entities": {"urls": []}}), linked)

    def test_url_only_x_article_tweet_imports_article_body_without_raw_url(self):
        markup = (Path(__file__).parent / "fixtures" / "x-article-dom.html").read_text(encoding="utf-8")
        browser = MagicMock()
        tab = browser.return_value.__enter__.return_value
        tab.render.return_value = markup
        tab.fetch.return_value = b"img"
        cases = (
            {
                "__typename": "Tweet",
                "id_str": "2094833633983107384",
                "text": "https://t.co/aaaa",
                "created_at": "2026-09-01T00:00:00.000Z",
                "user": {"name": "deep Manifold"},
                "entities": {"urls": [{"url": "https://t.co/aaaa", "expanded_url": "https://x.com/i/article/2094832549705179136"}]},
            },
            {
                "__typename": "Tweet",
                "id_str": "2094833633983107385",
                "text": "https://x.com/i/article/2094832549705179136",
                "created_at": "2026-09-01T00:00:00.000Z",
                "user": {"name": "deep Manifold"},
                "entities": {"urls": []},
            },
        )
        for post in cases:
            with self.subTest(id=post["id_str"]):
                delivery = import_link(
                    f"https://x.com/betatomorrow/status/{post['id_str']}",
                    [],
                    fakes.web(lambda url, payload=post: json.dumps(payload), browser=browser),
                )
                self.assertEqual(delivery.package["material"]["title"], "The Myth of Overparameterization")
                self.assertIn("Modern neural networks are commonly described as overparameterized", delivery.package["body"])
                self.assertNotIn("https://x.com/i/article/", delivery.package["body"])

    def test_post_with_prose_and_raw_x_article_url_strips_url_from_prose_and_quote(self):
        post = {
            "__typename": "Tweet",
            "id_str": "2089785345240129576",
            "text": "https://x.com/i/article/2089772224790319104\n\nNotes on building durable tools.",
            "created_at": "2026-08-18T00:00:00.000Z",
            "user": {"name": "kepano", "screen_name": "kepano"},
            "entities": {"urls": []},
            "quoted_tweet": {
                "__typename": "Tweet",
                "id_str": "2089785345240129577",
                "text": "https://x.com/i/article/2089772224790319105",
                "user": {"name": "other", "screen_name": "other"},
                "entities": {"urls": []},
            },
        }
        delivery = import_link("https://x.com/kepano/status/2089785345240129576", [], fakes.web(lambda url: json.dumps(post), lambda url: b""))
        body = delivery.package["body"]
        paragraphs = body.split("\n\n")
        self.assertEqual(paragraphs[1], "Notes on building durable tools.")
        self.assertNotIn("> \n", body)
        self.assertNotIn("2089772224790319105", body)
        self.assertIn("[article on X](https://x.com/i/article/2089772224790319104)", body)

    def test_article_parts_and_continuations_strip_raw_x_article_urls(self):
        article_html = (
            "<div>"
            "<h1>Sample</h1>"
            "<p>Author @author</p>"
            '<div data-testid="twitterArticleRichTextView">'
            '<div class="public-DraftStyleDefault-block">https://x.com/i/article/2094832549705179136</div>'
            '<div class="public-DraftStyleDefault-block">Opening prose https://x.com/i/article/2094832549705179136 here.</div>'
            "</div>"
            "</div>"
        )
        _, _, paragraphs, _ = x_adapter._article_parts(article_html)
        self.assertEqual(paragraphs, ["Opening prose here."])

        thread_html = (
            '<article data-testid="tweet">'
            '<a href="/author/status/2">time</a>'
            '<div data-testid="tweetText">https://x.com/i/article/2094832549705179136</div>'
            "</article>"
            '<article data-testid="tweet">'
            '<a href="/author/status/3">time</a>'
            '<div data-testid="tweetText">Follow up https://x.com/i/article/2094832549705179136 text.</div>'
            "</article>"
        )
        sections = x_adapter._continuations(thread_html, "author", "1", lambda url: b"", Document(""))
        self.assertEqual(sections, ["Follow up text."])

    def test_x_profile_becomes_a_hub_and_reserved_paths_stop(self):
        delivered = import_link("https://x.com/ada", [], fakes.web(lambda url: "", lambda url: b""))
        material = delivered.package["material"]
        self.assertEqual(material["kind"], "hub")
        self.assertEqual(material["title"], "@ada")
        self.assertEqual(material["byline"], "@ada")
        self.assertEqual(material["source"], {"name": "@ada", "homepage": "https://x.com/ada"})
        self.assertIsNone(delivered.package["body"])

        with self.assertRaises(ImportFailure) as caught:
            import_link("https://x.com/home", [], fakes.web(lambda url: "", lambda url: b""))
        self.assertIn("not a single post", str(caught.exception))

    def test_x_article_url_needs_the_reader_browser(self):
        with self.assertRaises(ImportFailure) as caught:
            import_link("https://x.com/i/article/2076946210397552640", [], fakes.web(lambda url: "", lambda url: b""))
        self.assertIn("article", str(caught.exception).lower())

    def test_chatgpt_share_walks_the_visible_branch(self):
        payload = {
            "title": "A proof",
            "current_node": "b",
            "mapping": {
                "a": {
                    "parent": None,
                    "message": {
                        "author": {"role": "system"},
                        "content": {"content_type": "text", "parts": ["hidden instructions"]},
                    },
                },
                "b": {
                    "parent": "c",
                    "message": {
                        "author": {"role": "assistant"},
                        "content": {"content_type": "text", "parts": ["Because $x$."]},
                    },
                },
                "c": {
                    "parent": "a",
                    "message": {
                        "author": {"role": "user"},
                        "content": {"content_type": "text", "parts": ["Why?"]},
                    },
                },
            },
        }

        def fetch_text(url):
            self.assertEqual(url, "https://chatgpt.com/backend-api/share/abc-1")
            return json.dumps(payload)

        package = import_link("https://chatgpt.com/share/abc-1", [], fakes.web(fetch_text, lambda url: b"")).package
        body = package["body"]
        self.assertEqual(package["material"]["title"], "A proof")
        self.assertLess(body.index("> Why?"), body.index("Because $x$."))
        self.assertIn("Why?", body)
        self.assertIn("Because $x$.", body)
        self.assertNotIn("## User", body)
        self.assertNotIn("## Assistant", body)
        self.assertNotIn("hidden instructions", body)

    def test_chat_prompt_is_one_quoted_plate_and_the_answer_stays_text(self):
        payload = {
            "title": "T",
            "linear_conversation": [
                {"message": {"author": {"role": "user"}, "content": {"content_type": "text", "parts": ["First line.\n\nSecond paragraph."]}}},
                {"message": {"author": {"role": "assistant"}, "content": {"content_type": "text", "parts": ["Answer one.\n\nAnswer two."]}}},
            ],
        }

        package = import_link("https://chatgpt.com/share/abc-3", [], fakes.web(lambda url: json.dumps(payload), lambda url: b"")).package
        body = package["body"]
        self.assertIn("> First line.\n>\n> Second paragraph.", body)
        self.assertIn("Answer one.\n\nAnswer two.", body)

    def test_chatgpt_share_page_turns_copied_math_into_reader_delimiters(self):
        copied = (
            "Когда объект уходит, novelty ([[#Контракт одного состояния мира|$\\|w_t\\|/\\|z_t\\|$]]) падает.\n\n"
            "Если \\(R_6\\approx1\\), то\n\n"
            "\\[\n"
            "D=\n"
            "\\begin{bmatrix}\n"
            "d_1^\\top\n"
            "\\end{bmatrix}.\n"
            "\\]\n\n"
            "Смотри depth-guided back-projection. \ue200cite\ue202turn663420academia0\ue201 Дальше текст."
        )
        values = [
            {"_1": 2},
            "loaderData",
            {"_3": 4},
            "routes/share.$shareId.($action)",
            {"_5": 6},
            "serverResponse",
            {"_7": 8},
            "data",
            {"_9": 10, "_11": 12},
            "title",
            "Состояние моделирования мира",
            "linear_conversation",
            [13],
            {"_14": 15},
            "message",
            {"_16": 17, "_18": 19},
            "author",
            {"_20": 21},
            "content",
            {"_22": 23, "_24": 25},
            "role",
            "assistant",
            "content_type",
            "text",
            "parts",
            [copied],
        ]
        page = 'window.__reactRouterContext.streamController.enqueue(' + json.dumps(json.dumps(values)) + ")"

        package = import_link("https://chatgpt.com/share/6ab2ce2c-5570-83e9-a018-e33a58793703", [], fakes.web(lambda url: page, lambda url: b"")).package
        body = package["body"]
        self.assertEqual(package["material"]["title"], "Состояние моделирования мира")
        self.assertIn("$\\|w_t\\|/\\|z_t\\|$", body)
        self.assertNotIn("[[#", body)
        self.assertIn("$R_6\\approx1$", body)
        self.assertIn("$$\nD=\n\\begin{bmatrix}", body)
        self.assertNotIn("\\[", body)
        self.assertNotIn("\\(", body)
        self.assertNotIn("\ue200", body)

    def test_chatgpt_share_drops_interface_entities_and_keeps_generated_apps_as_pages(self):
        app = {"app_block": {"language": "html", "title": "Demo", "content": '<div id="d" class="p-2">1 < 2</div><script>1</script>'}}
        text = (
            "message_reaction👍Look: image_group{\"query\":[\"a\"]}\n\n"
            "In entity[\"city\",\"Paris\",\"capital\"].\n\n---\n\n"
            f"genui{json.dumps(app)}\n\nDone."
        )
        payload = {
            "title": "T",
            "linear_conversation": [{"message": {"author": {"role": "assistant"}, "content": {"content_type": "text", "parts": [text]}}}],
        }
        delivery = import_link("https://chatgpt.com/share/abc-2", [], fakes.web(lambda url: json.dumps(payload), lambda url: b""))
        body = delivery.package["body"]
        self.assertNotIn("", body)
        self.assertNotIn("image_group", body)
        self.assertNotIn("---", body)
        self.assertIn("In Paris.", body)
        (path,) = delivery.files
        self.assertRegex(path, r"^assets/interactive-[0-9a-f]{16}\.html$")
        self.assertIn(f"```reed-interactive\n{path}\n```", body)
        self.assertIn('<div id="d" class="p-2">1 < 2</div>', delivery.files[path].decode())

    def test_chatgpt_keeps_structured_visuals_in_message_order(self):
        chart = {"app_block": {"language": "svg", "content": "<svg><title>Trend</title></svg>"}}
        app = {"app_block": {"language": "html", "content": '<input type="range">'}}
        parts = ["Before", chart, "Between", {"content_type": "genui", **app}, "After"]
        message = {"author": {"role": "assistant"}, "content": {"content_type": "multimodal_text", "parts": parts}}
        payload = {"title": "Plots", "linear_conversation": [{"message": message}]}
        delivery = import_link("https://chatgpt.com/share/abc-2", [], fakes.web(lambda url: json.dumps(payload), lambda url: b""))
        body = delivery.package["body"]
        self.assertEqual(len(delivery.files), 2)
        first, second = delivery.files
        positions = [body.index(piece) for piece in ("Before", first, "Between", second, "After")]
        self.assertEqual(positions, sorted(positions))
        self.assertIn(b"<svg>", delivery.files[first])
        self.assertIn(b"<input", delivery.files[second])

    def test_chatgpt_share_uses_backend_api_when_html_page_returns_503(self):
        payload = {
            "title": "From backend api",
            "linear_conversation": [
                {"message": {"author": {"role": "assistant"}, "content": {"content_type": "text", "parts": ["Recovered."]}}},
            ],
        }

        def fetch_text(url):
            if "/backend-api/share/" in url:
                return json.dumps(payload)
            raise HttpStatusError(503, url)

        delivered = import_link("https://chatgpt.com/share/6b043e62-09b0-83ea-9aeb-3e1623c7c821", [], fakes.web(fetch_text)).package
        self.assertEqual(delivered["material"]["title"], "From backend api")
        self.assertIn("Recovered.", delivered["body"])

    def test_chatgpt_share_falls_back_to_html_when_backend_api_fails(self):
        payload = {
            "title": "From html fallback",
            "linear_conversation": [
                {"message": {"author": {"role": "assistant"}, "content": {"content_type": "text", "parts": ["Via page."]}}},
            ],
        }

        def fetch_text(url):
            if "/backend-api/share/" in url:
                raise HttpStatusError(503, url)
            return json.dumps(payload)

        delivered = import_link("https://chatgpt.com/share/abc-4", [], fakes.web(fetch_text)).package
        self.assertEqual(delivered["material"]["title"], "From html fallback")
        self.assertIn("Via page.", delivered["body"])

    def test_chatgpt_share_falls_back_to_chrome_when_both_http_endpoints_return_503(self):
        payload = {
            "title": "From Chrome",
            "linear_conversation": [
                {"message": {"author": {"role": "assistant"}, "content": {"content_type": "text", "parts": ["Rendered."]}}},
            ],
        }

        def fail_503(url):
            raise HttpStatusError(503, url)

        delivered = import_link(
            "https://chatgpt.com/share/abc-5",
            [],
            fakes.web(fail_503, rendered=lambda url: json.dumps(payload)),
        ).package
        self.assertEqual(delivered["material"]["title"], "From Chrome")
        self.assertIn("Rendered.", delivered["body"])

    def test_claude_share_keeps_both_sides_and_drops_thinking_and_tools(self):
        share = "0a1b2c3d-0000-4000-8000-000000000001"
        payload = {
            "snapshot_name": "Ряды Фурье",
            "chat_messages": [
                {"sender": "human", "text": "Почему?", "content": [{"type": "text", "text": "Почему?"}]},
                {
                    "sender": "assistant",
                    "content": [
                        {"type": "thinking", "thinking": "private reasoning"},
                        {"type": "tool_use", "name": "web_search", "input": {"query": "fourier"}},
                        {"type": "tool_result", "name": "web_search", "content": [{"type": "knowledge", "title": "search hit"}]},
                        {"type": "text", "text": "Потому что $$\\sum_n a_n e^{inx}$$ и \\(x\\).", "citations": []},
                        {
                            "type": "tool_use",
                            "name": "artifacts",
                            "input": {"id": "notes", "type": "text/markdown", "title": "Notes", "command": "create", "content": "# Конспект\n\nТекст.\n\n```py\n# not a heading\n```"},
                        },
                        {"type": "tool_result", "name": "artifacts", "content": [{"type": "text", "text": "OK"}]},
                    ],
                },
                {"sender": "human", "text": "Legacy text only."},
            ],
        }

        def fetch_text(url):
            self.assertEqual(url, f"https://claude.ai/api/chat_snapshots/{share}?rendering_mode=messages&render_all_tools=true")
            return json.dumps(payload)

        delivered = import_link(f"https://claude.ai/share/{share}", [], fakes.web(fetch_text)).package
        body = delivered["body"]
        self.assertEqual(delivered["material"]["title"], "Ряды Фурье")
        self.assertEqual(delivered["material"]["byline"], "Claude")
        self.assertLess(body.index("> Почему?"), body.index("Потому что"))
        self.assertIn("> Legacy text only.", body)
        self.assertNotIn("## User", body)
        self.assertNotIn("## Assistant", body)
        self.assertIn("$$\\sum_n a_n e^{inx}$$", body)
        self.assertIn("$x$", body)
        self.assertIn("### Конспект", body)
        self.assertIn("# not a heading", body)
        self.assertIn("Legacy text only.", body)
        for hidden in ("private reasoning", "fourier", "search hit", "OK"):
            self.assertNotIn(hidden, body)

    def test_claude_share_refused_by_cloudflare_is_read_from_chrome(self):
        share = "0a1b2c3d-0000-4000-8000-000000000003"
        payload = {"snapshot_name": "Chrome", "chat_messages": [{"sender": "human", "text": "a < b & c"}]}

        def challenge(url):
            raise OSError("Client error '403 Forbidden'")

        def chrome(url):
            self.assertIn(share, url)
            return f"<html><body><pre>{html.escape(json.dumps(payload))}</pre></body></html>"

        delivered = import_link(f"https://claude.ai/share/{share}", [], fakes.web(challenge, rendered=chrome)).package
        self.assertEqual(delivered["material"]["title"], "Chrome")
        self.assertIn("a < b & c", delivered["body"])

    def test_claude_keeps_a_link_when_the_public_snapshot_omits_widget_code(self):
        url = "https://claude.ai/share/b92f96fd-4679-40c3-91ca-59ab0e7ce76f"
        blocks = [{"type": "tool_use", "name": "visualize:show_widget", "input": {}}]
        payload = {"chat_messages": [{"sender": "assistant", "content": blocks}]}
        result = import_link(url, [], fakes.web(lambda url: json.dumps(payload)))
        self.assertIn(f"[Open widget in Claude]({url})", result.package["body"])

    def test_claude_share_turns_artifacts_into_code_and_pages(self):
        page = "<!DOCTYPE html><html><body><canvas></canvas></body></html>"
        payload = {
            "snapshot_name": "T",
            "chat_messages": [
                {
                    "sender": "assistant",
                    "content": [
                        {"type": "tool_use", "name": "artifacts", "input": {"id": "f", "type": "application/vnd.ant.code", "language": "python", "command": "create", "content": "def f():\n    return 1\n"}},
                        {"type": "tool_use", "name": "artifacts", "input": {"id": "f", "command": "update", "old_str": "return 1", "new_str": "return 2"}},
                        {"type": "tool_use", "name": "artifacts", "input": {"id": "app", "type": "text/html", "command": "create", "content": page}},
                        {"type": "tool_use", "name": "visualize:show_widget", "input": {"widget_code": "<svg id='chart'></svg>"}},
                        {"type": "tool_use", "name": "artifacts", "input": {"id": "pic", "type": "image/svg+xml", "command": "create", "content": "<svg><circle r='4'/></svg>"}},
                        {"type": "tool_use", "name": "artifacts", "input": {"id": "ui", "type": "application/vnd.ant.react", "command": "create", "content": "export default () => <p>```</p>;"}},
                    ],
                },
            ],
        }
        delivery = import_link("https://claude.ai/share/0a1b2c3d-0000-4000-8000-000000000002", [], fakes.web(lambda url: json.dumps(payload)))
        body = delivery.package["body"]
        self.assertIn("```python\ndef f():\n    return 1\n```", body)
        self.assertIn("```python\ndef f():\n    return 2\n```", body)
        self.assertIn("````jsx\nexport default () => <p>```</p>;\n````", body)
        self.assertEqual(len(delivery.files), 3)
        self.assertTrue(any(b"id='chart'" in blob for blob in delivery.files.values()))
        for path in delivery.files:
            self.assertRegex(path, r"^assets/interactive-[0-9a-f]{16}\.html$")
            self.assertIn(f"```reed-interactive\n{path}\n```", body)
        pages = sorted(blob.decode() for blob in delivery.files.values())
        self.assertIn(page, pages)
        self.assertTrue(any("<svg><circle r='4'/></svg>" in text and text.startswith("<!doctype html>") for text in pages))

    def test_youtube_prepares_video_cues_from_timedtext(self):
        payload = """
        WEBVTT

        00:00:00.000 --> 00:00:01.000
        Hello

        00:00:01.500 --> 00:00:02.000
        world
        """
        delivered = package(
            "https://youtu.be/abcdefghijk",
            Video("abcdefghijk", "Fixture talk", "Channel", cues_from_timedtext(payload)),
            [],
        ).package
        self.assertEqual(delivered["material"]["kind"], "video")
        self.assertEqual(delivered["material"]["id"], "youtube:abcdefghijk")
        self.assertEqual(delivered["material"]["title"], "Fixture talk")
        self.assertEqual(delivered["material"]["byline"], "Channel")
        self.assertEqual(delivered["folders"], [])
        self.assertEqual(delivered["body"], "Hello\n\nworld")
        transcripts = [block for block in delivered["blocks"] if block["kind"] == "transcript"]
        self.assertEqual([(block["startSeconds"], block["html"]) for block in transcripts], [(0.0, "Hello"), (1.5, "world")])
        video = next(block for block in delivered["blocks"] if block["kind"] == "video")
        self.assertEqual(video["mediaURL"], "https://www.youtube.com/embed/abcdefghijk")

    def test_youtube_rolling_auto_captions_do_not_duplicate_phrases(self):
        payload = """WEBVTT
Kind: captions
Language: en

00:01:01.600 --> 00:01:03.590 align:start position:0%
2. You have a lecture at 4:15 on

00:01:03.590 --> 00:01:03.600 align:start position:0%
You have a lecture at 4:15 on

00:01:03.600 --> 00:01:06.000 align:start position:0%
You have a lecture at 4:15 on
deforestation<00:01:04.200><c> in the Amazon rainforest.</c>

00:01:06.000 --> 00:01:06.010 align:start position:0%
deforestation in the Amazon rainforest.

00:01:06.010 --> 00:01:08.500 align:start position:0%
deforestation in the Amazon rainforest.
>> Right.

00:01:40.000 --> 00:01:42.000 align:start position:0%
>> Right.
"""
        cues = cues_from_timedtext(payload)
        self.assertEqual(
            cues,
            [
                (61.6, "2. You have a lecture at 4:15 on"),
                (63.6, "deforestation in the Amazon rainforest."),
                (66.01, ">> Right."),
                (100.0, ">> Right."),
            ],
        )

    def test_youtube_link_is_read_by_the_youtube_adapter(self):
        video = Video("abcdefghijk", "Fixture talk")
        with patch.dict("importer.ADAPTERS", {"youtube": lambda url, web, report: video}):
            delivered = import_link("https://youtu.be/abcdefghijk", ["Videos"], fakes.web())
        self.assertEqual(delivered, package("https://youtu.be/abcdefghijk", video, ["Videos"]))
        self.assertNotIn("warnings", delivered.package)

    def test_youtube_caption_failure_returns_playable_video_with_retry_warning(self):
        info = {
            "title": "Lecture on Attention",
            "uploader": "Course Channel",
            "subtitles": {"en": [{"ext": "vtt"}]},
        }
        with (
            patch("adapters.youtube._info", return_value=info),
            patch("adapters.youtube._download_cues", side_effect=OSError("HTTP 429 Too Many Requests")),
        ):
            delivered = import_link("https://youtu.be/abcdefghijk", ["ML"], fakes.web())
        pkg = delivered.package
        self.assertEqual(pkg["material"]["kind"], "video")
        self.assertEqual(pkg["material"]["id"], "youtube:abcdefghijk")
        self.assertEqual(pkg["material"]["title"], "Lecture on Attention")
        self.assertEqual(pkg["body"], "")
        self.assertEqual(len(pkg["blocks"]), 1)
        self.assertEqual(pkg["blocks"][0]["kind"], "video")
        self.assertEqual(
            pkg["warnings"],
            [
                {
                    "code": "captions_rate_limited",
                    "summary": "YouTube temporarily rate-limited captions",
                    "detail": "HTTP 429 Too Many Requests",
                    "retry_action": "retry_captions",
                }
            ],
        )

    def test_youtube_fetch_captions_retries_and_reports_structured_failure(self):
        info = {
            "title": "Lecture on Attention",
            "uploader": "Course Channel",
            "subtitles": {"en": [{"ext": "vtt"}]},
        }
        with (
            patch("adapters.youtube._info", return_value=info),
            patch("adapters.youtube._download_cues", return_value=[(0.0, "Hello"), (2.0, "World")]),
        ):
            video = youtube.fetch_captions("https://youtu.be/abcdefghijk")
        self.assertEqual(video, Video("abcdefghijk", "Lecture on Attention", "Course Channel", [(0.0, "Hello"), (2.0, "World")]))

        with (
            patch("adapters.youtube._info", return_value=info),
            patch("adapters.youtube._download_cues", side_effect=OSError("429 Too Many Requests")),
            self.assertRaises(ImportFailure) as caught,
        ):
            youtube.fetch_captions("https://youtu.be/abcdefghijk")
        self.assertEqual(caught.exception.code, "captions_rate_limited")
        self.assertEqual(caught.exception.retry_action, "retry_captions")

    def test_youtube_empty_and_failed_tracks_match_on_import_and_retry(self):
        url = "https://youtu.be/abcdefghijk"
        for result in ([], OSError("network unavailable")):
            with (
                self.subTest(result=result),
                patch("adapters.youtube._info", return_value={"subtitles": {"en": [{}]}}),
                patch("adapters.youtube._download_cues", side_effect=[result, result]),
            ):
                warning, = import_link(url, [], fakes.web()).package["warnings"]
                with self.assertRaises(ImportFailure) as caught:
                    youtube.fetch_captions(url)
                self.assertEqual(warning["code"], "captions_unavailable")
                self.assertEqual(warning["code"], caught.exception.code)
                self.assertEqual(warning["detail"], caught.exception.detail)
                self.assertEqual(warning["retry_action"], "retry_captions")

    def test_youtube_solver_passes_yt_dlp_checks(self):
        import hashlib

        import yt_dlp_ejs
        from yt_dlp.extractor.youtube.jsc._builtin.vendor import HASHES, VERSION

        self.assertEqual(yt_dlp_ejs.version, VERSION)
        core = hashlib.sha3_512(yt_dlp_ejs.yt.solver.core().encode()).hexdigest()
        lib = hashlib.sha3_512(yt_dlp_ejs.yt.solver.lib().encode()).hexdigest()
        self.assertEqual(core, HASHES["yt.solver.core.min.js"])
        self.assertEqual(lib, HASHES["yt.solver.lib.min.js"])

    def test_notebook_links_stop_instead_of_saving_the_github_page(self):
        url = "https://github.com/rasbt/LLMs-from-scratch/blob/main/ch05/11_qwen3/standalone-qwen3-moe-plus-kvcache.ipynb"
        with self.assertRaises(ImportFailure) as caught:
            import_link(url, [], fakes.web(lambda page: "", lambda page: b""))
        self.assertIn("Jupyter notebook", str(caught.exception))

    def test_pdf_link_goes_through_the_pdf_pipeline(self):
        pdf = _one_page_pdf("Notes", "Plain text.")
        with patch("adapters.pdf.transcribe", return_value=Document("# Notes\n\nPlain text.\n")) as transcribe:
            delivered = import_link("https://example.com/paper.pdf", [], fakes.web(bytes=lambda url: pdf))
        self.assertEqual(transcribe.call_args.args[0], pdf)
        self.assertEqual(delivered.package["material"]["title"], "Notes")

    def test_substack_page_uses_the_web_article(self):
        source = Path(__file__).with_name("fixture.html").read_text()
        package = import_link("https://name.substack.com/p/hello", [], fakes.web(lambda url: source, lambda url: b"image-bytes")).package
        self.assertEqual(package["material"]["sourceURL"], "https://name.substack.com/p/hello")
        self.assertIn("body", package)
        self.assertTrue(package["body"].strip())

    def test_youtube_playlist_and_channel_become_hubs_without_crawling_items(self):
        playlist_html = "<html><head><title>Neural Networks: Zero to Hero - YouTube</title></head><body></body></html>"
        delivered = import_link(
            "https://www.youtube.com/playlist?list=PLAqhIrjkxbuWI23v9cThsA9GvCAUhRvKZ",
            ["ML"],
            fakes.web(lambda url: playlist_html, lambda url: b""),
        )
        material = delivered.package["material"]
        self.assertEqual(material["kind"], "hub")
        self.assertEqual(material["title"], "Neural Networks: Zero to Hero")
        self.assertEqual(delivered.package["folders"], ["ML"])
        self.assertIsNone(delivered.package["body"])

        channel_html = "<html><head><meta property='og:title' content='3Blue1Brown'></head><body></body></html>"
        channel = import_link(
            "https://www.youtube.com/@3blue1brown",
            [],
            fakes.web(lambda url: channel_html, lambda url: b""),
        )
        self.assertEqual(channel.package["material"]["kind"], "hub")
        self.assertEqual(channel.package["material"]["title"], "3Blue1Brown")
        self.assertEqual(channel.package["material"]["byline"], "@3blue1brown")

    def test_blog_index_becomes_a_hub_while_root_essay_stays_an_article(self):
        index_html = """
        <html><head><title>All Posts — My Blog</title></head><body><main>
          <h1>All Posts</h1>
          <ul>
            <li><a href="https://example.com/posts/1">First post</a></li>
            <li><a href="https://example.com/posts/2">Second post</a></li>
            <li><a href="https://example.com/posts/3">Third post</a></li>
            <li><a href="https://example.com/posts/4">Fourth post</a></li>
            <li><a href="https://example.com/posts/5">Fifth post</a></li>
          </ul>
        </main></body></html>
        """
        hub = import_link("https://example.com/blog/", [], fakes.web(lambda url: index_html, lambda url: b""))
        self.assertEqual(hub.package["material"]["kind"], "hub")
        self.assertEqual(hub.package["material"]["title"], "All Posts")

        essay_html = """
        <html><head><title>A Single Essay</title></head><body><article>
          <h1>A Single Essay</h1>
          <p>This is a full-length essay published directly at the root of a custom domain, with real prose and explanations.</p>
          <p>It explains its mechanism step by step in multiple paragraphs rather than listing links to other articles.</p>
        </article></body></html>
        """
        article_pkg = import_link("https://essay.example/", [], fakes.web(lambda url: essay_html, lambda url: b""))
        self.assertEqual(article_pkg.package["material"]["kind"], "article")
        self.assertIn("full-length essay", article_pkg.package["body"])

    def test_cancelled_pdf_stops_the_child_process(self):
        with patch("adapters.pdf.subprocess.Popen") as spawn:
            process = spawn.return_value
            process.poll.return_value = None
            with self.assertRaises(CancelledError):
                pdf_adapter._step(unittest.mock.Mock(side_effect=[None, CancelledError()]), "ocr", 3, lambda: 1, "run-ocr2.py")
            process.terminate.assert_called_once()
            process.wait.assert_called_once()

    def test_verbose_pdf_worker_exits_without_reading_the_whole_log(self):
        with TemporaryDirectory() as folder:
            worker = Path(folder) / "worker.py"
            worker.write_text("import sys\nprint('x' * 1000000)\nprint('y' * 1000000, file=sys.stderr)\nsys.exit('failed export')")
            with patch.object(pdf_adapter, "_PYTHON", Path(sys.executable)), patch.object(
                Path, "read_text", side_effect=AssertionError("unbounded log read")
            ), self.assertRaisesRegex(ImportFailure, "failed export"):
                pdf_adapter._step(lambda *_: None, "export", None, None, str(worker))

    def test_pdf_failed_first_pass_cannot_reuse_old_candidates(self):
        raw_pdf = _one_page_pdf("Draft", "A first pass that never completed.")
        with TemporaryDirectory() as cache_folder:
            root = Path(cache_folder) / hashlib.sha256(raw_pdf).hexdigest()
            root.mkdir()
            (root / "book.candidates.json").write_text("[]")
            (root / "book.validation.json").write_text('{"errors":[]}')
            with patch.object(pdf_adapter, "_CACHE", root.parent), patch.object(
                pdf_adapter, "_step", side_effect=[None, ImportFailure("assembly", "draft failed")]
            ), self.assertRaisesRegex(ImportFailure, "draft failed"):
                pdf_adapter.transcribe(raw_pdf, None, None, lambda *_: None)

    def test_pdf_transcribe_preserves_cache_on_failure_and_cleans_up_on_success(self):
        raw_pdf = _one_page_pdf("Deep Learning", "Foundations of deep learning.")
        digest = hashlib.sha256(raw_pdf).hexdigest()
        with TemporaryDirectory() as cache_folder:
            cache_root = Path(cache_folder)
            fail_assembly = True
            crop = b"first crop"
            outputs = []

            def fake_step(report, stage, total, done, script, *args):
                nonlocal fail_assembly
                if script == "run-ocr2.py":
                    ocr_dir = Path(args[1])
                    ocr_dir.mkdir(parents=True, exist_ok=True)
                    (ocr_dir / "page-1.md").write_text("ocr", encoding="utf-8")
                    (ocr_dir / "page-1.json").write_text(json.dumps({"page": 1, "finish_reason": "stop"}), encoding="utf-8")
                elif script == "assemble-book.py":
                    book_path = Path(args[2])
                    book_path.write_text("# Deep Learning\n\nFoundations.\n", encoding="utf-8")
                    (book_path.parent / "crop.png").write_bytes(crop)
                    book_path.with_suffix(".candidates.json").write_text('[{"issues":[{"image":"crop.png"}]}]')
                    book_path.with_suffix(".validation.json").write_text('{"ocr":{"footnotes":1,"formulas":0}}')
                    if fail_assembly and "--footnote-overrides" in args:
                        raise ImportFailure("assembly", "synthetic failure")
                elif script == "run-footnote-ocr.py":
                    outputs.append(args[1])
                elif script == "export-app-book.py":
                    self.assertIn("--allow-warnings", args)
                    exported = Path(args[2])
                    (exported / "assets").mkdir(parents=True, exist_ok=True)
                    (exported / "content.md").write_text("# Deep Learning\n\nFoundations.\n", encoding="utf-8")
                    (exported / "validation.json").write_text(
                        json.dumps({"headings": 1, "images": 0, "errors": [], "warnings": ["unbalanced_group:42"]}),
                        encoding="utf-8",
                    )

            with patch.object(pdf_adapter, "_CACHE", cache_root), patch.object(pdf_adapter, "_step", fake_step), patch.dict(
                sys.modules, {"math_issues": None, "grounding": None}
            ):
                with self.assertRaises(ImportFailure):
                    pdf_adapter.transcribe(raw_pdf, None, None, lambda *_: None)
                self.assertTrue((cache_root / digest / "ocr" / "page-1.json").exists())

                with self.assertRaises(ImportFailure):
                    pdf_adapter.transcribe(raw_pdf, None, None, lambda *_: None)
                self.assertEqual(outputs[0], outputs[1])
                crop = b"updated crop"
                fail_assembly = False
                document = pdf_adapter.transcribe(raw_pdf, None, None, lambda *_: None)
                self.assertNotEqual(outputs[1], outputs[2])
                self.assertIn("Foundations.", document.markdown)
                self.assertEqual(document.warnings, ())
                delivered = package_file("book.pdf", raw_pdf, document)
                archive_path = cache_root / "book.tar"
                with patch("package.replace_if_changed", side_effect=OSError("full")), self.assertRaises(OSError):
                    write_delivery(archive_path, delivered)
                self.assertTrue((cache_root / digest / "ocr" / "page-1.json").exists())
                write_delivery(archive_path, delivered)
                self.assertFalse((cache_root / digest).exists())
