"""A web server for one person on this computer.

It listens on 127.0.0.1 only. A page on another site can make a browser send requests here, so every request must name
this server as its host, carry no foreign origin, and hold a token that is new for each run and only the page's own
address contains. The page and its two files hold no model data and are the only things served without the token.
"""

from __future__ import annotations

import argparse
import hmac
import json
import os
import secrets
import sys
import threading
import traceback
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import List, Optional, Tuple

from ..cli import ReadError
from .api import Api
from .workspace import Conflict, RequestError, Workspace

ADDRESS = "127.0.0.1"
TOKEN_HEADER = "X-Explorer-Token"
MAX_BODY = 1_000_000
_PAGE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "page")
_STATIC = {"/": ("index.html", "text/html"), "/explorer.css": ("explorer.css", "text/css"), "/explorer.js": ("explorer.js", "text/javascript")}
_HEADERS = {
    "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; "
                               "form-action 'none'; frame-ancestors 'none'; require-trusted-types-for 'script'; trusted-types 'none'",
    "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store",
    "Cross-Origin-Resource-Policy": "same-origin", "Cross-Origin-Opener-Policy": "same-origin",
}


class Explorer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, workspace: Workspace, port: int = 0) -> None:
        super().__init__((ADDRESS, port), _Handler)
        self.api = Api(workspace)
        self.token = secrets.token_urlsafe(32)
        self.turn = threading.Lock()  # one request at a time: a save must not meet another
        self.origins = {"127.0.0.1:%d" % self.server_port: "http://127.0.0.1:%d" % self.server_port,
                        "localhost:%d" % self.server_port: "http://localhost:%d" % self.server_port}

    @property
    def url(self) -> str:
        """The page's address. The token is after the '#', which a browser never sends anywhere."""
        return "http://127.0.0.1:%d/#%s" % (self.server_port, self.token)


class _Handler(BaseHTTPRequestHandler):
    server: Explorer
    server_version = "explorer"
    sys_version = ""
    timeout = 30

    def log_message(self, format: str, *args: object) -> None:
        """Requests are not logged; a fault is written to stderr where it happens."""

    def _send(self, status: int, body: bytes, kind: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        for name, value in _HEADERS.items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body)

    def _answer(self, status: int, payload: dict) -> None:
        self._send(status, json.dumps(payload).encode("ascii"), "application/json")

    def _foreign(self) -> bool:
        """Whether the request names another host (a rebound DNS name) or comes from another site's page."""
        host = self.headers.get("Host", "")
        origin = self.headers.get("Origin")
        return host not in self.server.origins or (origin is not None and origin != self.server.origins[host])

    def do_GET(self) -> None:
        if self._foreign():
            return self._answer(403, {"error": "This address answers only its own page."})
        if self.path not in _STATIC:
            return self._answer(404, {"error": "There is nothing here."})
        name, kind = _STATIC[self.path]
        with open(os.path.join(_PAGE, name), "rb") as handle:
            self._send(200, handle.read(), kind)

    def do_POST(self) -> None:
        self.close_connection = True  # a refused request's body is not read
        token = self.headers.get(TOKEN_HEADER, "")
        if self._foreign() or not hmac.compare_digest(token.encode("utf-8", "replace"), self.server.token.encode("ascii")):
            return self._answer(403, {"error": "This page is from an earlier run. Open the address that the explorer printed when it started."})
        call = self.server.api.calls.get(self.path[len("/api/"):]) if self.path.startswith("/api/") else None
        if call is None:
            return self._answer(404, {"error": "There is nothing here."})
        if self.headers.get("Content-Type") != "application/json":
            return self._answer(415, {"error": "The request is not JSON."})
        length = self.headers.get("Content-Length", "")
        if not length.isdigit() or int(length) > MAX_BODY:
            return self._answer(413, {"error": "The request is too long."})
        self._answer(*self._run(call, self.rfile.read(int(length))))

    def _run(self, call, body: bytes) -> Tuple[int, dict]:
        try:
            request = json.loads(body)
            if not isinstance(request, dict):
                raise ValueError
        except (ValueError, RecursionError):
            return 400, {"error": "The request cannot be read."}
        with self.server.turn:
            try:
                return 200, call(request)
            except Conflict as conflict:
                return 409, {"error": str(conflict)}
            except (RequestError, ReadError) as error:
                return 400, {"error": str(error)}
            except Exception:  # shown as a fault of the explorer, never as an answer about the model
                traceback.print_exc()
                return 500, {"error": "The explorer failed. This says nothing about the model. The details are in the terminal it runs in."}


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="explore-domain-model.py", description="Explore a domain model in the browser and try its rules.")
    parser.add_argument("path", metavar="PATH", help="a model: one .yaml file, or a directory with context.yaml and slices/")
    parser.add_argument("--port", type=int, default=0, help="the port to listen on (default: any free one)")
    parser.add_argument("--open", action="store_true", help="open the page in the default browser")
    args = parser.parse_args(argv)
    if hasattr(sys, "set_int_max_str_digits"):
        sys.set_int_max_str_digits(0)  # integers have no size limit in the language
    try:
        server = Explorer(Workspace(args.path), args.port)
    except (ReadError, OSError, OverflowError) as error:
        sys.stderr.write("error: %s\n" % error)
        return 2
    sys.stdout.write("Exploring %s\nOpen %s\nPress Ctrl+C to stop.\n" % (args.path, server.url))
    sys.stdout.flush()
    if args.open:
        webbrowser.open(server.url)
    try:
        server.serve_forever()  # NOSONAR(S5332) listens on 127.0.0.1 only, so nothing crosses a network
    except KeyboardInterrupt:
        sys.stdout.write("\nStopped.\n")
    finally:
        server.server_close()
    return 0
