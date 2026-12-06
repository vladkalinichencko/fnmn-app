from contextlib import contextmanager
import random
import zlib

from digest.store import Post
from net.errors import BrowserError
from net.web import Web


def web(text=lambda url: "", bytes=lambda url: b"", rendered=None, browser=None) -> Web:
    """A Web made of plain functions; Chrome refuses unless a test supplies it."""
    def no_browser(url):
        raise BrowserError("no browser in tests")

    @contextmanager
    def no_profile(network):
        raise BrowserError("no browser in tests")
        yield

    return Web(text=text, bytes=bytes, page=text, rendered=rendered or no_browser, browser=browser or no_profile)


def post(post_id: str = "x/1", text: str | None = None,
         folders: tuple[str, ...] = ("ml",)) -> Post:
    """A collected X post for the digest's build, refresh and store tests; the default text varies
    enough per id that the store's text dedup keeps every fixture."""
    if text is None:
        tail = "".join(random.Random(zlib.crc32(post_id.encode())).choices("abcdefghijklmnopqrstuvwxyz", k=24))
        text = f"small model notes {tail}"
    return Post(
        id=post_id,
        network="x",
        source="x/karpathy",
        author={"handle": "karpathy", "name": "Andrej Karpathy"},
        permalink=f"https://x.com/karpathy/status/{post_id.split('/')[-1]}",
        posted_at="2026-11-07T09:30:00Z",
        text=text,
        folders=list(folders),
    )
