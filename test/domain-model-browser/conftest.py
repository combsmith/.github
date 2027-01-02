"""A headless browser and a running explorer for the browser tests (they need the playwright package).

The browser is one that is already installed: EXPLORER_BROWSER names it, or Google Chrome or Chromium is looked for.
Nothing is downloaded and nothing is skipped: without a browser the tests fail and say so.
"""

import glob
import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest
from playwright.sync_api import sync_playwright

REPO = Path(__file__).resolve().parent.parent.parent
EXAMPLES = REPO / "standards" / "domain-model" / "examples"
BASE = REPO / "test" / "domain-model" / "fixtures" / "base.yaml"
sys.path.insert(0, str(REPO / "scripts"))

from domain_model.explorer.server import Explorer  # noqa: E402 - needs the path set above
from domain_model.explorer.workspace import Workspace  # noqa: E402

_CACHED = os.path.expanduser("~/Library/Caches/ms-playwright/chromium-*/chrome-mac*/*.app/Contents/MacOS/*")


def browser_path():
    named = os.environ.get("EXPLORER_BROWSER")
    installed = [shutil.which(name) for name in ("google-chrome", "chromium", "chromium-browser")]
    for path in [named] + installed + sorted(glob.glob(_CACHED), reverse=True):
        if path and os.path.exists(path):
            return path
    raise RuntimeError("no Chrome or Chromium was found; name one in EXPLORER_BROWSER")


@pytest.fixture(scope="session")
def chrome(tmp_path_factory):
    """Our own browser process, so that its id is known and it is ended whatever the tests do."""
    profile = tmp_path_factory.mktemp("profile")
    process = subprocess.Popen(
        [browser_path(), "--headless=new", "--remote-debugging-port=0", "--user-data-dir=%s" % profile, "--no-first-run", "--hide-scrollbars",
         "--no-default-browser-check", "--disable-background-networking", "--disable-component-update", "about:blank"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        port = profile / "DevToolsActivePort"
        deadline = time.monotonic() + 60
        while not (port.exists() and port.read_text().strip()):
            if process.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("the browser did not start (exit code %s)" % process.poll())
            time.sleep(0.1)
        with sync_playwright() as driver:
            browser = driver.chromium.connect_over_cdp("http://127.0.0.1:%s" % port.read_text().split()[0])
            yield browser
            browser.close()
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


@pytest.fixture
def serve(tmp_path, monkeypatch):
    """Serve a copy of a model; the test may save to it."""
    monkeypatch.chdir(tmp_path)
    running = []

    def run(source, change=lambda text: text):
        if Path(source).is_dir():
            shutil.copytree(source, tmp_path / "model")
        else:
            (tmp_path / "model").mkdir()
            (tmp_path / "model" / "context.yaml").write_text(change(Path(source).read_text(encoding="utf-8")), encoding="utf-8")
        server = Explorer(Workspace("model"))
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02})
        thread.start()
        running.append((server, thread))
        return server

    yield run
    for server, thread in running:
        server.shutdown()
        thread.join()
        server.server_close()


@pytest.fixture
def visit(chrome):
    """Open the explorer in a fresh browser context. Any page error, console error or outside request fails the test.

    A test that makes the server refuse a request names the status, because the browser writes it to the console.
    """
    contexts, trouble = [], []

    def open_page(server, refused=None, **options):
        context = chrome.new_context(**{"viewport": {"width": 1440, "height": 900}, **options})
        contexts.append(context)
        page = context.new_page()
        page.set_default_timeout(15000)
        page.on("pageerror", lambda error: trouble.append("page error: %s" % error))
        page.on("console", lambda message: trouble.append("console: %s" % message.text) if message.type == "error" and not (refused and refused in message.text) else None)
        page.on("request", lambda request: None if request.url.startswith("http://127.0.0.1:%d/" % server.server_port)
                else trouble.append("outside request: %s" % request.url))
        page.goto(server.url)
        page.wait_for_selector("#who, .notice, #main section")
        return page

    yield open_page
    for context in contexts:
        context.close()
    assert trouble == []
