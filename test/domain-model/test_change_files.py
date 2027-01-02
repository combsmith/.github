"""Two versions in a real git repository: new, deleted, moved, split and broken models, and a base that cannot be read."""

import json
import os
import re
import shutil
import subprocess
import sys

import pytest

import rule_fixtures
from conftest import EXAMPLES, SCRIPTS
from domain_model import strict_yaml
from domain_model.findings import Report
from domain_model_changes import cli, report, sides

BASE = rule_fixtures.BASE
CLOSED_LOOSER = ('{ decimal: "500.00" }', '{ decimal: "600.00" }')
QUERY = "queries:\n  ListTickets:\n    read_model: TicketList\n    where: { not: { ref: row.is_closed } }\n"
SCRIPT = SCRIPTS / "compare-domain-models.py"


def git(*args, cwd="."):
    settings = ("-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main", "-c", "core.hooksPath=/dev/null")
    return subprocess.run(("git",) + settings + args, cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()


@pytest.fixture
def repo(tmp_path, monkeypatch):
    """A repository with an unrelated first commit, entered as the working directory."""
    monkeypatch.chdir(tmp_path)
    git("init", "-q")
    write({"README.md": "x\n"})
    save()
    return tmp_path


def write(files):
    for path, text in files.items():
        if text is None:
            os.remove(path)
            continue
        os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
        with open(path, "wb") as handle:
            handle.write(text if isinstance(text, bytes) else text.encode("utf-8"))


def save():
    git("add", "-A")
    git("commit", "-q", "--allow-empty", "-m", "change")
    return git("rev-parse", "HEAD")


@pytest.fixture
def run(repo, capsys):
    def call(*args):
        code = cli.main([str(arg) for arg in args])
        captured = capsys.readouterr()
        return code, captured.out, captured.err
    return call


@pytest.fixture
def compared(run):
    """Commit ``old``, write ``new`` on top, and return (exit code, [(rule, side, file, message)])."""
    def call(old, new):
        write(old)
        save()
        write(new)
        code, out, err = run("--base", "HEAD", "--format", "json", "models")
        assert err == ""
        payload = json.loads(out)
        assert payload["fails"] == (code == 1)
        return code, [(c["rule"], c["side"], c["file"], c["message"]) for c in payload["changes"]]
    return call


def at(version, text=BASE):
    """The model at another version than the first."""
    assert 'version: "1.0.0"' in text
    return text.replace('version: "1.0.0"', 'version: "%s"' % version)


def rules(found):
    return [change[0] for change in found]


MODEL = {"models/desk/context.yaml": BASE}


def test_a_base_without_models_makes_every_model_new(compared):
    code, found = compared({}, MODEL)
    assert (code, found) == (0, [("context/added", "head", "models/desk/context.yaml", "the context 'help-desk' is new")])


def test_an_unchanged_model_has_no_changes(run, repo):
    write(MODEL)
    save()
    assert run("--base", "HEAD", "models") == (0, "changes: 0 breaking, 0 undecided, 0 safe. Models compared: 1\n", "")


def test_comments_layout_and_key_order_are_no_change(compared):
    data = strict_yaml.load(BASE, "x", Report())
    backwards = "# a comment\n" + json.dumps({key: data[key] for key in reversed(list(data))}, indent=3) + "\n"
    assert compared(MODEL, {"models/desk/context.yaml": backwards}) == (0, [])


def test_a_deleted_model_is_found_in_the_base(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": None})
    assert code == 1 and found == [("context/removed", "base", "models/desk/context.yaml", "the context 'help-desk' is gone")]


def test_a_moved_folder_is_the_same_model(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": None, "models/help/context.yaml": BASE})
    assert (code, rules(found)) == (0, ["context/moved"])


def test_a_moved_folder_hides_no_change(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": None, "models/help/context.yaml": BASE.replace(QUERY, "")})
    assert (code, rules(found)) == (1, ["query/removed", "context/moved"])


def test_a_slice_moved_to_its_own_file_is_no_change(compared):
    start = BASE.index("  file-mail-as-note:\n")
    body = re.sub(r"^  ", "", BASE[start:].split("\n", 1)[1], flags=re.M)
    body = re.sub(r"^  ", "", body, flags=re.M)
    sliced = 'language: "1.0"\ncontext: help-desk\nslice: file-mail-as-note\n' + body
    assert compared(MODEL, {"models/desk/context.yaml": BASE[:start], "models/desk/slices/file-mail.yaml": sliced}) == (0, [])


def test_a_renamed_context_is_a_removal_and_an_addition(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": BASE.replace("context: help-desk", "context: front-desk")})
    assert (code, rules(found)) == (1, ["context/removed", "context/added"])
    assert "new in the same change: front-desk. A rename or a split cannot be told from a removal and an addition" in found[0][3]


def test_a_context_is_retired_by_emptying_it_and_then_deleting_it(run, repo):
    place = "models/desk/context.yaml"
    write(MODEL)
    save()
    write({place: None})
    code, out, _ = run("--base", "HEAD", "models")
    assert code == 1 and "version/no-bump-counts: models/desk/context.yaml:2:1 (base): help-desk: no version settles this. A model that is gone has none to raise" in out
    write({place: 'language: "1.0"\ncontext: help-desk\nversion: "2.0.0"\n'})
    code, out, _ = run("--base", "HEAD", "models")
    assert code == 0 and "aggregate/removed" in out and "found a major one (1.0.0 -> 2.0.0)" in out
    save()
    write({place: None})
    code, out, _ = run("--base", "HEAD", "models")
    assert code == 0 and "context/empty-removed" in out and "version: models/desk/context.yaml:2:1 (base): help-desk: gone, was at 2.0.0" in out


def test_a_split_context_loses_what_moved_out(compared):
    other = 'language: "1.0"\ncontext: tickets-search\nversion: "1.0.0"\nroles:\n  reader: {}\n'
    code, found = compared(MODEL, {"models/desk/context.yaml": BASE.replace(QUERY, ""), "models/search/context.yaml": other})
    assert (code, rules(found)) == (1, ["query/removed", "context/added"])


def test_one_folder_may_hold_several_whole_models(compared):
    other = BASE.replace("context: help-desk", "context: front-desk")
    code, found = compared({"models/a.yaml": BASE, "models/b.yaml": other}, {"models/b.yaml": other.replace(QUERY, "")})
    assert (code, found[0][:3]) == (1, ("query/removed", "base", "models/b.yaml"))


def test_one_unreadable_file_does_not_hide_the_models_beside_it(compared):
    other = BASE.replace("context: help-desk", "context: front-desk")
    third = BASE.replace("context: help-desk", "context: back-desk")
    old = {"models/a.yaml": BASE, "models/b.yaml": other, "models/c.yaml": third}
    code, found = compared(old, {"models/b.yaml": other.replace(QUERY, ""), "models/c.yaml": "a: [\n"})
    assert code == 1 and {("query/removed", "models/b.yaml"), ("head/invalid", "models/c.yaml")} <= {(rule, file) for rule, _, file, _ in found}


def test_two_models_with_one_context_cannot_be_matched(compared):
    code, found = compared(MODEL, {"models/copy/context.yaml": BASE})
    assert code == 1 and ("context/duplicated", "head", "models/desk/context.yaml", "the context 'help-desk' is also in 'models/copy'") in found


BROKEN = BASE.replace("roles:\n", "roles: ~\nextra:\n", 1)


def test_a_base_that_is_not_valid_needs_a_person_even_when_the_change_mends_it(compared):
    code, found = compared({"models/desk/context.yaml": BROKEN}, MODEL)
    assert (code, rules(found)) == (1, ["base/invalid", "context/added"])
    assert found[0][3] == "1 problems, the model is not compared. The first: yaml/null: null or empty value is not allowed"


def test_a_new_version_that_is_not_valid_is_not_called_removed(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": BROKEN})
    assert (code, rules(found)) == (1, ["head/invalid"])


def test_a_broken_model_that_did_not_change_is_no_change(compared):
    assert compared({"models/desk/context.yaml": BROKEN}, {"models/other.yaml": BASE})[1] == [
        ("context/added", "head", "models/other.yaml", "the context 'help-desk' is new")]


def test_a_broken_model_that_did_not_change_stays_no_change_when_another_joins_it(compared):
    other = BASE.replace("context: help-desk", "context: front-desk")
    code, found = compared({"models/a.yaml": BASE + "extra: 1\n"}, {"models/b.yaml": other})
    assert (code, rules(found)) == (0, ["context/added"])


def test_a_base_in_which_only_a_case_fails_is_compared_all_the_same(compared):
    wrong = BASE.replace("rejected: NoteIsEmpty", "rejected: NoteSignedForAnother", 1)
    code, found = compared({"models/desk/context.yaml": wrong}, {"models/desk/context.yaml": wrong.replace(QUERY, "")})
    assert code == 1 and sorted(rules(found)) == ["base/invalid", "head/invalid", "query/removed"]
    assert all("compared all the same" in message for rule, _, _, message in found if rule.endswith("/invalid"))


def test_a_case_of_the_base_that_its_own_version_cannot_run_is_left_out(compared):
    wrong = BASE.replace("when: { mail_id: m-1, ", "when: { ", 1)
    code, found = compared({"models/desk/context.yaml": wrong}, MODEL)
    assert code == 1 and rules(found) == ["base/invalid", "slice/changed"]


@pytest.mark.parametrize("side", ["base", "head"])
def test_a_version_in_a_language_the_tool_does_not_know_is_never_no_changes(compared, side):
    other = {"models/desk/context.yaml": BASE.replace('language: "1.0"', 'language: "3.1"')}
    code, found = compared(*((other, MODEL) if side == "base" else (MODEL, other)))
    assert code == 1 and found[0][0] == side + "/invalid"
    assert "language '3.1' is not supported" in found[0][3]


def test_an_old_case_that_now_stops_is_evidence(compared):
    code, found = compared(MODEL, {"models/desk/context.yaml": BASE.replace('{ decimal: "500.00" }', '{ decimal: "10.00" }')})
    evidence = [message for rule, _, _, message in found if rule == "old-case/outcome-changed"]
    assert code == 1 and any('"stopped": "after TicketOpened: invariant' in message for message in evidence)


# A version that cannot be read: an error, never "no changes".

def refused(run, *args):
    code, out, err = run(*args)
    assert (code, out) == (2, "")
    assert "No verdict is given: this does not mean that nothing changed." in err
    return err


def test_an_unknown_base_is_an_error(run, repo):
    write(MODEL)
    save()
    for name in ("no-such-branch", "--all", "", "HEAD\nHEAD", "HEAD:README.md"):
        assert "names no commit here" in refused(run, "--base=" + name, "models")


def test_no_repository_no_git_no_models_and_no_way_out_are_errors(run, repo, monkeypatch, tmp_path_factory):
    assert "no model below models, on the base or now; check the path" in refused(run, "--base", "HEAD", "models")
    for path in ("../other", "/etc"):
        args = ("--base", "HEAD", path)
        assert run(*args)[0] == 2
    assert "name a path below the working directory" in refused(run, "--base", "HEAD", "models/../../x")
    monkeypatch.setenv("PATH", "/nonexistent")
    assert "git cannot be run" in refused(run, "--base", "HEAD", "models")
    monkeypatch.undo()
    monkeypatch.chdir(tmp_path_factory.mktemp("plain"))
    monkeypatch.setenv("GIT_CEILING_DIRECTORIES", os.path.dirname(os.getcwd()))
    assert "git cat-file failed" in refused(run, "--base", "HEAD", "models")


def test_links_and_text_that_is_not_utf8_are_errors_in_either_version(run, repo):
    write(MODEL)
    clean = save()
    os.symlink("desk", "models/link")
    assert "models/link: is a link or a submodule" in refused(run, "--base", clean, "models")
    linked = save()
    assert "models/link: is a link or a submodule" in refused(run, "--base", linked, "models")
    os.remove("models/link")
    write({"models/desk/context.yaml": b"context: \xff\n"})
    assert "is not UTF-8 text" in refused(run, "--base", clean, "models")
    wrong = save()
    write(MODEL)
    assert "is not UTF-8 text" in refused(run, "--base", wrong, "models")


def test_usage_errors_give_no_verdict(run, repo):
    for args in ((), ("models",), ("--base", "HEAD", "--event", "pull_request", "models"), ("--base", "HEAD", "--blocking=maybe")):
        assert run(*args)[0] == 2
    assert run("--help")[0] == 0
    code, out, _ = run("--list-rules")
    assert code == 0 and out == report.rule_table() + "\n" + report.version_rule_table()


# The base of a GitHub event.

def test_a_pull_request_is_compared_with_the_base_branch_as_it_is_now(run, repo):
    """The changes of others that landed on the base are not reported as changes of this pull request."""
    write(MODEL)
    save()
    git("checkout", "-q", "-b", "feature")
    write({"models/desk/context.yaml": at("1.1.0", BASE.replace(*CLOSED_LOOSER))})
    save()
    git("checkout", "-q", "main")
    write({"models/other/context.yaml": 'language: "1.0"\ncontext: other\nversion: "1.0.0"\n'})
    tip = save()
    git("merge", "-q", "--no-ff", "-m", "merge", "feature")
    code, out, _ = run("--event", "pull_request", "--head", "HEAD", "--format", "json", "models")
    assert code == 0 and [change["rule"] for change in json.loads(out)["changes"]] == ["invariant/loosened"]
    assert sides.merge_base_of_event("merge_group", tip) == tip


def test_an_event_without_a_base_is_an_error(run, repo):
    write(MODEL)
    save()
    assert "HEAD is not the merge commit of a pull request: it has 1 parents here, not 2" in refused(run, "--event", "pull_request", "models")
    assert "the merge_group event gives no base commit" in refused(run, "--event", "merge_group", "models")
    assert "the event 'push' has no base to compare with" in refused(run, "--event", "push", "models")


def test_a_shallow_checkout_without_the_base_is_an_error(repo, run, monkeypatch, tmp_path_factory):
    write(MODEL)
    save()
    git("checkout", "-q", "-b", "feature")
    save()
    git("checkout", "-q", "main")
    save()
    git("merge", "-q", "--no-ff", "-m", "merge", "feature")
    shallow = tmp_path_factory.mktemp("shallow")
    git("clone", "-q", "--depth", "1", "file://%s" % repo, str(shallow))
    monkeypatch.chdir(shallow)
    refused(run, "--event", "pull_request", "models")


# What is printed.

def test_the_text_names_the_place_the_rule_who_breaks_and_the_alternative(run, repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": BASE.replace(QUERY, "").replace(*CLOSED_LOOSER)})
    code, out, _ = run("--base", "HEAD", "models")
    lines = out.splitlines()
    line = BASE.splitlines().index("  ListTickets:") + 1
    assert code == 1
    assert lines[0] == "breaking: models/desk/context.yaml:%d:3 (base): query/removed: query 'ListTickets' is gone (at /queries/ListTickets)" % line
    assert lines[1:4] == ["    what: A query is gone.", "    breaks: whoever reads the read model or runs the query",
                          "    instead: Add the new one beside the old one, move its users over, and remove the old one in a later, approved change."]
    assert lines[4].startswith("safe: models/desk/context.yaml:") and "invariant/loosened" in lines[4]
    at_version = BASE.splitlines().index('version: "1.0.0"') + 1
    assert lines[-4:] == [
        "version/too-small: models/desk/context.yaml:%d:1: help-desk: needs a major bump, found none (1.0.0 -> 1.0.0). Use 2.0.0, or a change that needs less" % at_version,
        "    because of: query/removed at /queries/ListTickets",
        "changes: 1 breaking, 0 undecided, 1 safe. Models compared: 1. Versions that do not fit: 1",
        "A major bump declares a break. It does not show that a person approved it: that happens in the review of the pull request."]
    assert run("--base", "HEAD", "models")[1] == out


def test_a_safe_change_that_needs_something_says_so(run, repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": at("1.1.0", BASE).replace("      added_on: { type: date }\n      note: { type: Note }\n    changes:",
                                                    "      added_on: { type: date }\n      note: { type: Note }\n      via: { type: text, optional: true }\n    changes:")})
    code, out, _ = run("--base", "HEAD", "models")
    assert code == 0 and "    note: Raise the event's schema_version by one. It is not in the model.\n" in out
    assert "version: models/desk/context.yaml:3:1: help-desk: needs a minor bump, found a minor one (1.0.0 -> 1.1.0)\n    because of: event/optional-field-added at " in out
    assert "approved" not in out


def test_a_sufficient_bump_passes_and_still_lists_what_breaks(run, repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": at("2.0.0", BASE.replace(QUERY, ""))})
    code, out, _ = run("--base", "HEAD", "models", "--annotations")
    assert code == 0 and out.startswith("breaking: models/desk/context.yaml:") and "query/removed" in out
    assert "version: models/desk/context.yaml:3:1: help-desk: needs a major bump, found a major one (1.0.0 -> 2.0.0)" in out
    assert "It does not show that a person approved it" in out
    assert "::warning title=breaking query/removed::" in out and "::error" not in out


def test_a_break_of_stored_events_is_said_plainly_however_large_the_bump(run, repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": at("2.0.0", BASE).replace("values: [low, high]", "values: [low, high, urgent]")})
    code, out, _ = run("--base", "HEAD", "models")
    assert code == 0
    assert "    stored events: no version makes events already stored readable again. This breaks them, or may: event/type-widened at " in out
    assert "the alternative given with each" in out


def test_each_context_needs_a_bump_of_its_own(run, repo):
    other = BASE.replace("context: help-desk", "context: front-desk")
    write({"models/a/context.yaml": BASE, "models/b/context.yaml": other})
    save()
    write({"models/a/context.yaml": at("2.0.0", BASE.replace(QUERY, "")), "models/b/context.yaml": other.replace(QUERY, "")})
    code, out, _ = run("--base", "HEAD", "models", "--annotations", "--format", "json")
    payload = json.loads(out[:out.index("\n::")])
    assert code == 1 and {one["context"]: one["problem"] for one in payload["versions"]} == {"help-desk": "", "front-desk": "version/too-small"}
    assert payload["versions"][0]["causes"] == [{"rule": "query/removed", "file": "models/b/context.yaml", "line": payload["changes"][0]["line"], "path": "/queries/ListTickets"}]
    levels = [line.split(" ")[0] for line in out.splitlines() if line.startswith("::")]
    assert sorted(levels) == ["::error", "::error", "::warning"]  # the version and the break of one context, the break of the other


def test_report_mode_says_the_same_and_does_not_block(run, repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": BASE.replace(QUERY, "")})
    blocked = run("--base", "HEAD", "models", "--annotations")
    reported = run("--base", "HEAD", "models", "--annotations", "--blocking=false")
    assert (blocked[0], reported[0]) == (1, 0)
    assert blocked[1].replace("::error ", "::warning ") == reported[1]
    assert refused(run, "--base", "nowhere", "--blocking=false", "models")


def test_an_error_is_annotated_too(run, repo):
    code, out, _ = run("--base", "nowhere", "--annotations", "models")
    assert code == 2 and out.startswith("::error title=domain models not compared::'nowhere' names no commit here")


HOSTILE = "::error::x\n##[add-mask]y%0A```\n</details>@someone \u202e \x1b[31m"


def test_a_summary_that_cannot_be_written_is_an_error(run, repo, monkeypatch):
    write(MODEL)
    save()
    monkeypatch.delenv("GITHUB_STEP_SUMMARY", raising=False)
    assert "GITHUB_STEP_SUMMARY names no file" in refused(run, "--base", "HEAD", "models", "--summary")
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", "no/such/folder")
    assert "the job summary cannot be written" in refused(run, "--base", "HEAD", "models", "--summary")


def test_model_text_cannot_issue_a_command_or_leave_the_summary(run, repo, monkeypatch):
    """Names, file names and values come from a pull request."""
    name = "models/a\n::error::b,c=d%0A`````.yaml"
    write({"models/x.yaml": 'language: "1.0"\ncontext: x\nversion: "1.0.0"\n'})
    save()
    write({name: "context: %s\n" % json.dumps(HOSTILE)})
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", "summary.md")
    code, out, _ = run("--base", "HEAD", "models", "--annotations", "--summary")
    assert code == 1
    commands = [line for line in out.splitlines() if line.lstrip().startswith("::") or "##[" in line]
    assert len(commands) == 1 and commands[0].startswith("::error file=models/a\\n%3A %3Aerror%3A %3Ab%2Cc=d%250A`````.yaml,line=1,col=1,title=undecided head/invalid::")
    assert commands[0].count("::") == 2 and out.isascii()
    text = (repo / "summary.md").read_text(encoding="utf-8")
    fence = re.search(r"^(`+)text$", text, flags=re.M).group(1)
    assert len(fence) == 6 and text.count(fence) == 2 and text.endswith(fence + "\n")
    assert "This check fails while a version does not fit the change." in text
    assert report.clean(HOSTILE) == ": :error: :x\\n## [add-mask]y%0A```\\n</details>@someone \\u202e \\x1b[31m"
    assert "::" not in report.clean(":::::")


def test_a_long_summary_is_cut_and_says_so():
    text = report.summary("a line\n" * 100_000, False)
    assert len(text) < report.SUMMARY_LIMIT + 1000
    assert "[cut here; the job log holds the whole report]" in text and "This check only reports. It does not block." in text


# The whole thing, as a program.

def test_the_samples_compared_with_themselves_and_with_one_change(repo):
    for sample in ("lending-library", "parcel-locker"):
        shutil.copytree(EXAMPLES / sample, repo / "models" / sample)
    save()
    command = [sys.executable, str(SCRIPT), "--base", "HEAD", "models"]
    done = subprocess.run(command, capture_output=True, text=True)
    assert (done.returncode, done.stderr) == (0, "") and "Models compared: 2" in done.stdout
    path = repo / "models" / "parcel-locker" / "context.yaml"
    path.write_text(path.read_text().replace("    max: 48\n", "    max: 40\n"))
    done = subprocess.run(command, capture_output=True, text=True)
    assert done.returncode == 1 and "event/type-narrowed" in done.stdout


def test_each_path_that_is_named_must_hold_a_model(run, repo):
    write(MODEL)
    save()
    assert "no model below misspelled, on the base or now; check the path" in refused(run, "--base", "HEAD", "models", "misspelled")


def test_a_fault_in_the_script_is_not_a_verdict(repo):
    code = "import runpy, sys; sys.path.insert(0, %r); import domain_model_changes.cli as c; c.main = lambda: 1 / 0\nrunpy.run_path(%r, run_name='__main__')" % (str(SCRIPTS), str(SCRIPT))
    done = subprocess.run([sys.executable, "-c", code], capture_output=True, text=True)
    assert done.returncode == 70 and "ZeroDivisionError" in done.stderr and "not a verdict on the model" in done.stderr


def test_the_output_does_not_depend_on_the_hash_seed(repo):
    write(MODEL)
    save()
    write({"models/desk/context.yaml": BASE.replace("values: [low, high]", "values: [low, urgent, late, high]").replace(QUERY, "").replace(
        "issued_by: { roles: [agent], automation: true }", "issued_by: { anyone: true }")})
    outputs = {subprocess.run([sys.executable, str(SCRIPT), "--base", "HEAD", "models"], capture_output=True, text=True,
                              env=dict(os.environ, PYTHONHASHSEED=seed)).stdout for seed in ("0", "1", "2", "3")}
    assert len(outputs) == 1 and "command/issuer-added" in outputs.pop()


def test_a_path_may_hold_several_lines(run, repo):
    write({**MODEL, "more/context.yaml": 'language: "1.0"\ncontext: other\nversion: "1.0.0"\n'})
    save()
    assert "Models compared: 2" in run("--base", "HEAD", "models\nmore\n\n")[1]


def test_a_repo_without_models_has_no_changes_and_its_default_folder_is_found(run, repo):
    assert run("--base", "HEAD", "") == (0, "changes: 0 breaking, 0 undecided, 0 safe. Models compared: 0\n", "")
    write({cli.DEFAULT_PATH + "/desk/context.yaml": BASE})
    code, out, _ = run("--base", "HEAD", "")
    assert code == 0 and "context/added" in out
