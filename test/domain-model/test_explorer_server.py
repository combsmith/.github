"""The explorer's server answers its own page and nobody else, and the page brings nothing from elsewhere."""

import http.client
import json
import re
import subprocess
import sys
import threading

import pytest

from conftest import EXAMPLES, SCRIPTS, edited
from domain_model.explorer import server as web
from domain_model.explorer.workspace import Workspace
from test_language_properties import SAMPLES, _declared_names, _language_words, load

PAGE = SCRIPTS / "domain_model" / "explorer" / "page"


@pytest.fixture
def explorer(tmp_path, monkeypatch):
    (tmp_path / "base.yaml").write_text(edited(), encoding="utf-8")
    monkeypatch.chdir(tmp_path)
    running = web.Explorer(Workspace("base.yaml"))
    thread = threading.Thread(target=running.serve_forever, kwargs={"poll_interval": 0.01})
    thread.start()
    yield running
    running.shutdown()
    thread.join()
    running.server_close()


def ask(explorer, method="POST", path="/api/model", body="{}", **headers):
    """One request. A header set to None is left out."""
    sent = {"Host": list(explorer.origins)[0], "Content-Type": "application/json", web.TOKEN_HEADER: explorer.token}
    sent.update({name.replace("_", "-"): value for name, value in headers.items()})
    connection = http.client.HTTPConnection(web.ADDRESS, explorer.server_port, timeout=10)
    connection.putrequest(method, path, skip_host=True)
    for name, value in sent.items():
        if value is not None:
            connection.putheader(name, value)
    data = body.encode("utf-8") if isinstance(body, str) else body
    if "Content-Length" not in sent:
        connection.putheader("Content-Length", str(len(data)))
    connection.endheaders()
    connection.send(data)
    response = connection.getresponse()
    text = response.read()
    connection.close()
    return response, text


def test_it_listens_on_this_computer_only(explorer):
    assert explorer.server_address[0] == "127.0.0.1"


def test_its_own_page_is_answered(explorer):
    response, text = ask(explorer, Origin="http://" + list(explorer.origins)[0])
    assert response.status == 200 and json.loads(text)["model"]["name"] == "help-desk"
    response, _ = ask(explorer, Host=list(explorer.origins)[1], Origin="http://" + list(explorer.origins)[1])
    assert response.status == 200


@pytest.mark.parametrize("headers", [
    {"Host": "evil.example"}, {"Host": None}, {"Host": "127.0.0.1"}, {"Origin": "http://evil.example"}, {"Origin": "null"},
    {web.TOKEN_HEADER: None}, {web.TOKEN_HEADER: "wrong"}, {web.TOKEN_HEADER: "\u00e9"}, {"Host": "127.0.0.1:1", "Origin": "http://127.0.0.1:1"},
])
@pytest.mark.parametrize("call", ["model", "save_change"])
def test_anyone_else_is_refused(explorer, headers, call):
    response, text = ask(explorer, path="/api/" + call, **headers)
    assert response.status == 403 and b"help-desk" not in text
    assert response.getheader("Access-Control-Allow-Origin") is None


def test_each_run_has_its_own_token_and_it_is_only_in_the_part_of_the_address_a_browser_keeps(explorer):
    other = web.Explorer(Workspace("base.yaml"))
    other.server_close()
    assert other.token != explorer.token and len(explorer.token) >= 40
    assert explorer.url.split("#") == ["http://127.0.0.1:%d/" % explorer.server_port, explorer.token]


@pytest.mark.parametrize("method,path,status", [
    ("GET", "/", 200), ("GET", "/explorer.js", 200), ("GET", "/explorer.css", 200), ("GET", "/api/model", 404), ("GET", "/../server.py", 404),
    ("GET", "/base.yaml", 404), ("POST", "/api/nothing", 404), ("POST", "/", 404), ("OPTIONS", "/api/model", 501), ("PUT", "/api/model", 501),
])
def test_only_the_page_and_the_known_requests_exist(explorer, method, path, status):
    assert ask(explorer, method, path)[0].status == status


def test_the_page_may_load_nothing_from_elsewhere_and_run_no_inline_script(explorer):
    response, text = ask(explorer, "GET", "/", **{web.TOKEN_HEADER: None})
    policy = response.getheader("Content-Security-Policy")
    assert "default-src 'none'" in policy and "unsafe" not in policy and "http" not in policy and "frame-ancestors 'none'" in policy
    assert response.getheader("X-Content-Type-Options") == "nosniff" and response.getheader("Cache-Control") == "no-store"
    assert explorer.token.encode() not in text and b"help-desk" not in text
    assert ask(explorer, "GET", "/", Host="evil.example")[0].status == 403


@pytest.mark.parametrize("body,headers,status", [
    ("{", {}, 400), ("[]", {}, 400), ("[" * 100000, {}, 400), (b"\xff", {}, 400), ('{"edits": 1}', {}, 400), ('{"edits": [{}]}', {}, 200),
    ("{}", {"Content-Type": "text/plain"}, 415), ("", {"Content-Length": "2000000"}, 413), ("", {"Content-Length": "x"}, 413), ("", {"Content-Length": "-1"}, 413),
])
def test_a_request_in_the_wrong_form_is_refused(explorer, body, headers, status):
    assert ask(explorer, path="/api/play" if "edits" in str(body) and status == 400 else "/api/model", body=body, **headers)[0].status == status


def test_files_that_changed_meanwhile_are_a_conflict(explorer, tmp_path):
    edit = {"file": "base.yaml", "path": ["values", "Label", "max_length"], "kind": "literal", "value": "19"}
    response, _ = ask(explorer, path="/api/save_change", body=json.dumps({"version": "old", "edits": [edit]}))
    assert response.status == 409 and (tmp_path / "base.yaml").read_text() == edited()


def test_a_fault_is_a_fault_of_the_explorer_and_not_an_answer(explorer, capsys):
    def fail(_):
        raise RuntimeError("secret detail")

    explorer.api.calls["model"] = fail
    response, text = ask(explorer)
    assert response.status == 500 and b"says nothing about the model" in text and b"secret detail" not in text
    assert "secret detail" in capsys.readouterr().err


def test_the_page_builds_no_markup_from_text_and_names_no_address():
    script = (PAGE / "explorer.js").read_text()
    for risky in ("innerHTML", "outerHTML", "insertAdjacentHTML", "document.write", "eval(", "new Function", "setAttribute(\"on", "DOMParser"):
        assert risky not in script, risky
    for name in ("index.html", "explorer.css", "explorer.js"):
        text = (PAGE / name).read_text().replace("http://www.w3.org/2000/svg", "")
        assert not re.search(r"https?:|//[a-z]+\.|@import|url\(", text), name
    page = (PAGE / "index.html").read_text()
    assert not re.search(r"<script(?![^>]*\bsrc=\"/explorer\.js\")|style=|\bon[a-z]+=", page)


def test_no_sample_vocabulary_is_in_the_explorer():
    names = set()
    for sample in SAMPLES:
        for _, data in load(EXAMPLES / sample)[0]:
            _declared_names(data, names)
    vocabulary = {n.lower() for n in names} - {w.lower() for w in _language_words()}
    # Words of any page, not of a business. Each is a sample's name by coincidence.
    vocabulary -= {"active", "closed", "condition", "name", "amount", "good"}
    found = set()
    for source in list((SCRIPTS / "domain_model" / "explorer").rglob("*.*")) + [SCRIPTS / "explore-domain-model.py"]:
        if source.suffix in (".py", ".js", ".css", ".html"):
            tokens = {t.lower() for t in re.findall(r"[A-Za-z][A-Za-z0-9]*(?:[_-][A-Za-z0-9]+)*", source.read_text())}
            found |= {(source.name, word) for word in vocabulary & tokens}
    assert sorted(found) == []


# The command line.

def test_a_path_that_cannot_be_read_is_a_usage_error(tmp_path, monkeypatch, capsys):
    monkeypatch.chdir(tmp_path)
    assert web.main(["nothing"]) == 2 and "no such file" in capsys.readouterr().err


def test_the_command_serves_until_it_is_stopped(explorer, monkeypatch, capsys):
    opened = []
    monkeypatch.setattr(web.webbrowser, "open", opened.append)

    def stop(_):
        raise KeyboardInterrupt

    monkeypatch.setattr(web.Explorer, "serve_forever", stop)
    assert web.main(["--open", "base.yaml"]) == 0
    out = capsys.readouterr().out
    assert opened[0] in out and out.endswith("Stopped.\n")


def test_the_script_starts_and_prints_its_address(tmp_path):
    (tmp_path / "base.yaml").write_text(edited(), encoding="utf-8")
    process = subprocess.Popen([sys.executable, str(SCRIPTS / "explore-domain-model.py"), "base.yaml"], cwd=tmp_path, stdout=subprocess.PIPE, text=True)
    try:
        assert process.stdout.readline() == "Exploring base.yaml\n"
        assert re.fullmatch(r"Open http://127\.0\.0\.1:\d+/#[\w-]{40,}\n", process.stdout.readline())
    finally:
        process.terminate()
        process.wait(timeout=10)
        process.stdout.close()


def _light(colour):
    parts = [int(colour[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    red, green, blue = (p / 12.92 if p <= 0.04045 else ((p + 0.055) / 1.055) ** 2.4 for p in parts)
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue


@pytest.mark.parametrize("scheme", [0, 1], ids=["light", "dark"])
def test_text_and_controls_stand_out_enough(scheme):
    """WCAG 2.1 AA: 4.5 to 1 for text, 3 to 1 for the edges of controls."""
    block = re.findall(r":root \{(.*?)\}", (PAGE / "explorer.css").read_text(), flags=re.S)[scheme]
    colour = dict(re.findall(r"--([a-z-]+): (#[0-9a-f]{6})", block))
    grounds = ["ground", "sheet", "tint"]
    pairs = [(text, ground, 4.5) for text in ("ink", "quiet", "accent", "yes", "no", "gap") for ground in grounds]
    pairs += [("yes", "yes-tint", 4.5), ("no", "no-tint", 4.5), ("gap", "gap-tint", 4.5), ("ink", "gap-tint", 4.5), ("ink", "no-tint", 4.5),
              ("on-accent", "accent", 4.5)] + [("edge", ground, 3) for ground in grounds]
    for front, back, least in pairs:
        high, low = sorted((_light(colour[front]), _light(colour[back])), reverse=True)
        assert (high + 0.05) / (low + 0.05) >= least, (front, back)
