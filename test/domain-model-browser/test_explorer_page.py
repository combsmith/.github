"""The explorer in a real browser: the main path, a hostile model, the keyboard and a tablet."""

import json
import re
import subprocess
import sys

import pytest
from conftest import BASE, EXAMPLES, REPO

LIBRARY, LOCKER = EXAMPLES / "lending-library", EXAMPLES / "parcel-locker"
RENEWED = "renew-loan/a-loan-is-renewed-before-it-is-due"


def verdict(page, text):
    page.wait_for_function("text => (document.querySelector('#verdict h3') || {}).textContent === text", arg=text)
    return page.locator("#verdict").inner_text()


def valid(tmp_path):
    return subprocess.run([sys.executable, str(REPO / "scripts" / "validate-domain-model.py"), "model"], cwd=tmp_path, capture_output=True, text=True)


def renew(page, number, day):
    page.click("#act-RenewLoan")
    page.fill("#f-renewal_id", "renewal-%d" % number)
    page.fill("#f-renewed_on", day)
    page.click("#issue")


def test_the_main_path(serve, visit, tmp_path):
    """Choose a role, have one command accepted and one refused, step back, change a rule and compare, save a case that validates."""
    page = visit(serve(LIBRARY))
    assert page.locator("#who").input_value() == "role librarian"
    page.select_option("#who", "role borrower")
    page.wait_for_function("() => document.querySelector('.no #act-LendCopy span')?.textContent === 'Only a librarian may do this.'")
    page.select_option("#start", RENEWED)
    page.wait_for_selector("#issue")
    assert page.locator("#who-id").input_value() == "member-1"
    page.click("#issue")
    verdict(page, "Accepted: loan renewed")
    assert "2026-03-23" in page.locator(".change").first.inner_text()
    renew(page, 2, "2026-03-20")
    page.wait_for_selector("#step-2")
    renew(page, 3, "2026-03-25")
    told = verdict(page, "Refused: renewal limit reached")
    assert "fewer than two renewals so far" in told
    assert page.locator(".no #act-RenewLoan").count() == 1

    page.click("#back")
    verdict(page, "Accepted: loan renewed")
    assert page.locator("#step-2").get_attribute("aria-current") == "step" and page.locator("#step-3.later").count() == 1
    page.click("#step-3")
    verdict(page, "Refused: renewal limit reached")

    before = (tmp_path / "model" / "context.yaml").read_text()
    page.click("#what-if")
    page.fill("#control-1", "1")
    page.press("#control-1", "Enter")
    page.wait_for_selector("#compared")
    assert "{ int: 1 }" in page.locator("#difference .plus").last.inner_text()
    pair = page.locator("#pair-1").inner_text()
    assert "Accepted: loan renewed" in pair and "Refused: renewal limit reached" in pair
    assert "of 46" in page.locator("#cases-changed").inner_text()
    assert (tmp_path / "model" / "context.yaml").read_text() == before
    page.click("#discard")
    page.wait_for_selector("#compared", state="detached")

    page.click("#tab-try")
    page.click("#save")
    page.fill("#case-name", "A borrower's third renewal is refused")
    page.click("#check-case")
    page.click("#write-case")
    page.wait_for_selector("#saved")
    saved = (tmp_path / "model" / "slices" / "renew-loan.yaml").read_text()
    assert "a-borrowers-third-renewal-is-refused" in saved and saved.startswith((LIBRARY / "slices" / "renew-loan.yaml").read_text())
    checked = valid(tmp_path)
    assert (checked.returncode, checked.stdout) == (0, "valid: cases run: 47\n")


def test_another_way_from_an_earlier_step_keeps_the_first_try(serve, visit):
    page = visit(serve(LIBRARY))
    page.select_option("#start", RENEWED)
    page.click("#issue")
    verdict(page, "Accepted: loan renewed")
    page.click("#back")
    page.wait_for_selector("#verdict", state="detached")
    page.select_option("#who", "role librarian")
    page.wait_for_selector(".depends #act-ReturnCopy, .yes #act-ReturnCopy")
    page.click("#act-ReturnCopy")
    page.click("#issue")
    verdict(page, "Accepted: copy returned")
    page.select_option("#tries", "0")
    verdict(page, "Accepted: loan renewed")
    assert page.locator("#tries option").count() == 2


def test_what_is_missing_is_said_at_its_field(serve, visit):
    page = visit(serve(LIBRARY))
    page.select_option("#start", RENEWED)
    page.fill("#f-extra_days", "90")
    page.click("#issue")
    page.wait_for_selector("#f-extra_days[aria-invalid=true]")
    assert page.locator("#f-extra_days-note-wrong").inner_text() == "Needs a whole number, at least 1, at most 60"
    assert page.locator("#step-1").count() == 0 and page.locator("#f-extra_days").input_value() == "90"


def test_choices_made_quickly_are_followed_in_order(serve, visit):
    """A role picked while a start is still being read is not overwritten by it."""
    page = visit(serve(LIBRARY))
    page.route("**/api/play", lambda route: (page.wait_for_timeout(150), route.continue_()))
    page.evaluate("""start => {
        const pick = (id, value) => { const node = document.getElementById(id); node.value = value; node.dispatchEvent(new Event('change')); };
        pick('start', start);
        pick('who', 'role librarian');
    }""", RENEWED)
    page.wait_for_selector("#issue")
    page.wait_for_load_state("networkidle")
    page.wait_for_function("() => document.getElementById('who').value === 'role librarian'")


def test_an_automation_is_offered_and_then_acts(serve, visit):
    """The history of this start ends with the event that the automation answers."""
    page = visit(serve(LIBRARY))
    start = page.locator("#start option", has_text=re.compile("written", re.I)).first.get_attribute("value")
    page.select_option("#start", start)
    page.click("#react-0")
    page.wait_for_function("() => document.querySelector('#verdict')?.textContent.includes('An automation')")


def test_a_change_is_saved_only_after_asking_twice(serve, visit, tmp_path):
    page = visit(serve(LOCKER))
    path = tmp_path / "model" / "context.yaml"
    before = path.read_text()
    page.click("#tab-what")
    page.fill("#search", "compartment")
    page.locator(".choice", has_text="Compartment").click()
    page.fill("#control-1", "60")
    page.press("#control-1", "Enter")
    page.click("#save-change")
    assert path.read_text() == before
    page.click("#write-change")
    page.wait_for_selector("#discard", state="detached")
    assert path.read_text() == before.replace("max: 48", "max: 60")
    assert valid(tmp_path).returncode == 0


def test_a_permission_is_changed_with_boxes(serve, visit):
    page = visit(serve(LOCKER))
    page.click("#tab-what")
    page.locator(".choice", has_text="Who may do this").first.click()
    page.check("#may-automation")
    page.wait_for_selector("#difference")
    assert "+    issued_by: { roles: [courier], automation: true }" in page.locator("#difference").inner_text()
    page.check("#may-anyone")
    page.wait_for_function("() => document.querySelector('#difference').textContent.includes('{ anyone: true }')")
    page.click("#undo")
    page.wait_for_selector("#difference", state="detached")


HOSTILE = "<img src=x onerror=\"document.title='owned'\"><script>document.title='owned'</script>"


def hostile(text):
    """The small test model with markup wherever free text is allowed."""
    quoted = json.dumps(HOSTILE)
    text = text.replace("description: Works at the desk.", "description: " + quoted)
    text = text.replace("description: A small model used by the validator's tests.", "description: " + quoted)
    text = text.replace('{ text: "please close" }', "{ text: %s }" % quoted)
    text = text.replace("  AddNote:\n    aggregate: Ticket", "  AddNote:\n    description: %s\n    aggregate: Ticket" % quoted)
    assert text.count("onerror") == 4
    return text


def test_a_hostile_model_is_shown_as_text(serve, visit):
    page = visit(serve(BASE, hostile))
    for tab in ("model", "what", "try"):
        page.click("#tab-" + tab)
        page.wait_for_selector("#tab-%s[aria-current=page]" % tab)
        if tab == "model":
            assert HOSTILE in page.locator("#main").inner_text()
        if tab == "what":
            page.locator(".choice", has_text="When it acts").click()
            page.wait_for_selector("#control-1")
    page.click("#act-OpenTicket")
    page.fill("#f-ticket_id", HOSTILE)
    page.click("#issue")
    page.wait_for_selector("#verdict")
    assert HOSTILE in page.locator("#verdict").inner_text()
    assert page.locator("img, main script").count() == 0 and page.title() == "Model explorer"


def test_another_sites_page_cannot_use_the_explorer(serve, chrome):
    """A page served from another port stands for another site: it cannot read, and its requests are refused."""
    target, other = serve(LOCKER), None
    import http.server
    import threading

    class Site(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"<title>elsewhere</title>")

        def log_message(self, *_):
            pass

    other = http.server.HTTPServer(("127.0.0.1", 0), Site)
    thread = threading.Thread(target=other.serve_forever)
    thread.start()
    context = chrome.new_context()
    try:
        page = context.new_page()
        page.goto("http://127.0.0.1:%d/" % other.server_port)
        attack = """async ([url, token, mode]) => {
            const headers = mode === 'cors' ? {'Content-Type': 'application/json', 'X-Explorer-Token': token} : {'Content-Type': 'text/plain'};
            try { const r = await fetch(url, {method: 'POST', mode, headers, body: '{}'}); return r.type + ' ' + r.status; } catch (e) { return 'blocked'; }
        }"""
        url = "http://127.0.0.1:%d/api/model" % target.server_port
        calls = []
        target.api.calls["model"] = lambda request: calls.append(request) or {}
        assert page.evaluate(attack, [url, target.token, "cors"]) == "blocked", "even with the token"
        assert page.evaluate(attack, [url, target.token, "no-cors"]) in ("blocked", "opaque 0")
        assert calls == []
    finally:
        context.close()
        other.shutdown()
        thread.join()
        other.server_close()


def test_the_main_path_with_the_keyboard_alone(serve, visit):
    page = visit(serve(LIBRARY))

    def tab_to(name):
        for _ in range(80):
            if page.evaluate("document.activeElement.id") == name:
                return
            page.keyboard.press("Tab")
        raise AssertionError("the keyboard does not reach #" + name)

    tab_to("act-OpenMembership")
    page.keyboard.press("Enter")
    page.wait_for_selector("#issue")
    assert page.evaluate("document.activeElement.id") == "act-OpenMembership", "the focus stays where it was"
    tab_to("issue")
    outline = page.evaluate("getComputedStyle(document.activeElement).outlineStyle")
    assert outline == "solid"
    page.keyboard.press("Enter")
    verdict(page, "Accepted: membership opened")
    page.wait_for_function("() => document.activeElement.id === 'happened'")
    assert "Accepted" in page.locator("#said").inner_text()


def test_every_control_has_a_name(serve, visit):
    page = visit(serve(LIBRARY))
    unnamed = """() => [...document.querySelectorAll('button, select, input, textarea')].filter((node) =>
        !(node.textContent.trim() && node.tagName === 'BUTTON') && !node.getAttribute('aria-label') && !(node.labels && node.labels.length)).map((node) => node.outerHTML)"""
    page.select_option("#start", RENEWED)
    page.wait_for_selector("#issue")
    assert page.evaluate(unnamed) == []
    page.click("#tab-what")
    page.locator(".choice").nth(3).click()
    page.wait_for_selector("#yaml", state="attached")
    assert page.evaluate(unnamed) == []


@pytest.mark.parametrize("width", [768, 1024, 390])
def test_nothing_is_cut_off_on_a_tablet_or_a_phone(serve, visit, width):
    page = visit(serve(LIBRARY), viewport={"width": width, "height": 1000})
    page.select_option("#start", RENEWED)
    page.click("#issue")
    page.wait_for_selector("#verdict")
    hidden = "() => [...document.querySelectorAll('.scroll')].filter((node) => node.scrollWidth > node.clientWidth).map((node) => node.textContent)"
    assert page.evaluate(hidden) == []
    page.click("#act-RenewLoan") if width != 390 else None
    for tab in ("try", "model", "what"):
        page.click("#tab-" + tab)
        assert page.evaluate("document.documentElement.scrollWidth <= document.documentElement.clientWidth"), tab


def test_a_reload_keeps_working_and_an_old_page_says_what_to_do(serve, visit, chrome):
    server = serve(LOCKER)
    page = visit(server)
    assert server.token not in page.url
    page.reload()
    page.wait_for_selector("#who")
    context = chrome.new_context()
    stranger = context.new_page()
    stranger.goto("http://127.0.0.1:%d/" % server.server_port)
    stranger.wait_for_selector(".notice.fault")
    assert "Open the address that the explorer printed" in stranger.locator(".notice.fault").inner_text()
    context.close()


def test_one_answer_that_cannot_be_drawn_does_not_stop_the_page(serve, chrome):
    """Tasks wait for each other, so a failed one must not hold up the next."""
    context = chrome.new_context()
    try:
        page = context.new_page()
        faults = []
        page.on("pageerror", faults.append)
        page.goto(serve(LOCKER).url)
        page.wait_for_selector("#who")
        page.route("**/api/play", lambda route: route.fulfill(json={"playable": True}))
        with page.expect_event("pageerror"):
            page.select_option("#who", "automation")
        page.unroute("**/api/play")
        page.select_option("#who", "anyone")
        page.wait_for_function("() => document.querySelector('.no #act-StoreParcel, .depends #act-CollectParcel') && document.getElementById('who').value === 'anyone'")
        assert len(faults) == 1, "the fault is not hidden either"
    finally:
        context.close()


def test_the_key_is_not_left_in_the_browsers_storage(serve, visit):
    page = visit(serve(LOCKER))
    assert page.evaluate("() => sessionStorage.length + localStorage.length + document.cookie.length") == 0


def test_a_model_with_problems_says_where_they_are(serve, visit):
    page = visit(serve(BASE, lambda text: text.replace("issues: CloseTicket\n", "issues: Nothing\n")))
    assert "no command named 'Nothing'" in page.locator("main").inner_text() and page.locator("nav.tabs").count() == 0


def test_a_long_lifecycle_is_a_list_and_not_a_diagram(serve, visit):
    def longer(text):
        names = ["step%d" % number for number in range(12)]
        text = text.replace("values: [open, shut]", "values: [open, shut, %s]" % ", ".join(names))
        ways = "".join("        - { from: %s, to: %s, event: NoteAdded, guard: { eq: [{ ref: event.note.body }, { text: a%d }] } }\n" % (a, b, i)
                       for i, (a, b) in enumerate(zip(["open"] + names, names + ["open"])))
        return text.replace("        - { from: open, to: open, event: NoteAdded }\n",
                            '        - { from: open, to: open, event: NoteAdded, guard: { ne: [{ ref: event.note.body }, { text: a0 }] } }\n' + ways)

    page = visit(serve(BASE, longer))
    page.click("#tab-model")
    section = page.locator("#about-Ticket")
    assert section.locator("svg").count() == 0 and "leads to step11" in section.inner_text()
