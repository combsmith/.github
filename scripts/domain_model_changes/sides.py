"""Reading the two versions of every model: the files from git, and the models they hold.

A version that cannot be read stops the run with ReadError. It is never taken for a version without models.
"""

from __future__ import annotations

import os
import re
import subprocess
from typing import Dict, List, NamedTuple, Optional, Tuple

from domain_model import strict_yaml, structure
from domain_model.cases import CaseRunner
from domain_model.cli import _SUFFIXES, ReadError, _assemble, read_text
from domain_model.findings import Finding, Report, Src
from domain_model.model import Model
from domain_model.static import Declarations, Rules

Files = Dict[str, str]
# Problems with slices and cases leave the rules sound, so the model can still be compared.
_ABOUT_CASES = ("slice/", "case/")
_REGULAR = ("100644", "100755")
# The version of a new model, and the one that a base from before models had versions counts as.
FIRST_VERSION = "1.0.0"
_COMMIT = re.compile(r"([0-9a-f]{40,64}) commit [0-9]+\n")


class Claims(NamedTuple):
    """What the context file says of itself, read even when the model is not valid. Nothing here is checked."""

    file: str
    context: Optional[str]
    version: object
    assumed: bool  # the file has no version, and FIRST_VERSION stands in for it


class Unit(NamedTuple):
    """One model as it stands in one version: its files, what the validator says, and the model if it can be compared."""

    place: str
    files: Files
    report: Report
    findings: List[Finding]
    model: Optional[Model]
    claims: Claims

    def version_position(self) -> Tuple[int, int]:
        return self.report.position(Src(self.claims.file, ("version",)))

    @property
    def context(self) -> Optional[str]:
        return self.model.document["context"] if self.model else None


def _git(*args: str, given: bytes = b"") -> bytes:
    """Run git. What a caller or a pull request names goes in by ``given``, so it can never be read as an option."""
    try:
        done = subprocess.run(("git",) + args, input=given, capture_output=True, check=False)
    except OSError as error:
        raise ReadError("git cannot be run: %s" % error.strerror) from None
    if done.returncode:
        raise ReadError("git %s failed: %s" % (args[0], done.stderr.decode("utf-8", "replace").strip()))
    return done.stdout


def commit(revision: str) -> str:
    """The commit a revision names."""
    name = "" if "\n" in revision else revision  # each line is a name of its own
    found = _git("cat-file", "--batch-check", given=(name + "^{commit}\n").encode("utf-8", "surrogateescape")).decode("utf-8", "replace")
    answer = _COMMIT.fullmatch(found)
    if answer is None:
        raise ReadError("'%s' names no commit here" % revision)
    return answer.group(1)


def merge_base_of_event(event: str, base: str) -> str:
    """The commit a pull request or a merge queue entry is compared with.

    A pull request is checked out as a merge commit, whose first parent is the tip of the base branch. The commit in the
    event may be older, and would show the changes of others as changes of this pull request.
    """
    if event == "merge_group":
        if not base:
            raise ReadError("the merge_group event gives no base commit")
        return commit(base)
    if event != "pull_request":
        raise ReadError("the event '%s' has no base to compare with; use pull_request or merge_group" % event)
    parents = _git("rev-list", "--parents", "--max-count=1", "HEAD").decode("ascii").split()[1:]
    if len(parents) != 2:
        raise ReadError("HEAD is not the merge commit of a pull request: it has %d parents here, not 2" % len(parents))
    return commit(parents[0])


def check_root(root: str) -> str:
    if os.path.isabs(root) or os.pardir in root.split("/"):
        raise ReadError("'%s': name a path below the working directory" % root)
    return os.path.normpath(root)


def _text(data: bytes, path: str) -> str:
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ReadError("%s: is not UTF-8 text" % path) from None


def _inside(name: bytes, root: str) -> bool:
    """Whether a path that git lists is ``root`` or lies below it. Git is not given the root, which a caller chose."""
    return root == os.curdir or (name + b"/").startswith(os.fsencode(root) + b"/")


def files_at(revision: str, root: str) -> Files:
    """The .yaml files below ``root`` in a commit."""
    files = {}
    for entry in _git("ls-tree", "-r", "-z", commit(revision)).split(b"\0")[:-1]:
        about, name = entry.split(b"\t", 1)
        if not _inside(name, root):
            continue
        mode, _, blob = about.decode("ascii").split()
        path = _text(name, root)
        if mode not in _REGULAR:
            raise ReadError("%s: is a link or a submodule; a model is made of plain files" % path)
        if path.endswith(_SUFFIXES):
            files[path] = _text(_git("cat-file", "blob", blob), path)
    return files


def files_here(root: str) -> Files:
    """The .yaml files below ``root`` in the working tree, without the ignored ones."""
    files = {}
    for name in _git("ls-files", "-z", "--cached", "--others", "--exclude-standard").split(b"\0")[:-1]:
        if not _inside(name, root):
            continue
        path = _text(name, root)
        if os.path.islink(path) or os.path.isdir(path):
            raise ReadError("%s: is a link or a submodule; a model is made of plain files" % path)
        if path.endswith(_SUFFIXES) and os.path.exists(path):  # a deleted file is still in the index
            files[path] = read_text(path)
    return files


def _place(path: str) -> str:
    folder = os.path.dirname(path)
    return os.path.dirname(folder) if os.path.basename(folder) == "slices" else folder


def _claims(documents: List[Tuple[str, dict]], base: bool) -> Tuple[Claims, List[Tuple[str, dict]]]:
    """What the one context file claims, and the documents to check. In a base without a version, the first one stands in."""
    about = [(file, document) for file, document in documents if isinstance(document, dict) and "slice" not in document]
    if len(about) != 1:
        return Claims(documents[0][0], None, None, False), documents
    file, document = about[0]
    assumed = base and "version" not in document
    if assumed:
        document = dict(document, version=FIRST_VERSION)
        documents = [(name, document if name == file else other) for name, other in documents]
    context = document.get("context")
    return Claims(file, context if isinstance(context, str) else None, document.get("version"), assumed), documents


def _check(place: str, files: Files, documents: List[Tuple[str, dict]], report: Report, base: bool) -> Unit:
    """Run the validator's layers. A model is given back when its names, types and rules are sound, whatever its cases are."""
    model = None
    claims, documents = _claims(documents, base)
    for file, document in documents:
        if not len(report):
            structure.check(document, file, report)
    if not len(report):
        model = _assemble(documents, place or ".", report)
    for layer in (Declarations, Rules):
        if model is not None and not len(report):
            layer(model).run()
    if any(not finding.rule.startswith(_ABOUT_CASES) for finding in report.findings()):
        return Unit(place, files, report, report.findings(), None, claims)
    if not len(report):
        CaseRunner(model).run()
    return Unit(place, files, report, report.findings(), model, claims)


def units(files: Files, base: bool = False) -> List[Unit]:
    """The models in a set of files: one for each folder, or one for each file where a folder holds several whole models.

    A ``base`` may be older than the field ``version``; the new version may not.
    """
    folders: Dict[str, List[str]] = {}
    for path in sorted(files):
        folders.setdefault(_place(path), []).append(path)
    found = []
    for folder, paths in folders.items():
        report = Report()
        documents = [(path, strict_yaml.load(files[path], path, report)) for path in paths]
        whole = [document for _, document in documents if isinstance(document, dict) and "slice" not in document]
        unread = [document for _, document in documents if document is None]
        if len(whole) > 1 and len(whole) + len(unread) == len(paths):
            for path in paths:
                alone = Report()
                found.append(_check(path, {path: files[path]}, [(path, strict_yaml.load(files[path], path, alone))], alone, base))
        else:
            found.append(_check(folder, {path: files[path] for path in paths}, documents, report, base))
    return found
