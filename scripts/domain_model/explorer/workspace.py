"""The model on disk: read, checked, tried with changes, and written only when a person saves."""

from __future__ import annotations

import contextlib
import hashlib
import os
import shutil
import tempfile
from typing import Dict, List, NamedTuple, Optional, Tuple

from .. import strict_yaml
from ..cases import CaseRunner
from ..cli import ReadError, checked_model, confined, model_files, read_text
from ..findings import Finding, Report
from ..model import Model

Texts = Dict[str, str]  # the text of each file of the model, by the path it is shown with
_KEPT = 6


class RequestError(Exception):
    """A request that cannot be carried out. The message is for the person who made it."""


class Conflict(RequestError):
    """The files changed after the person last saw them."""


class Loaded(NamedTuple):
    texts: Texts
    documents: Dict[str, dict]
    findings: List[Finding]
    model: Optional[Model]  # None when the model cannot be played: a layer before the cases found something
    runner: Optional[CaseRunner]


class Workspace:
    def __init__(self, path: str) -> None:
        self.path = path
        real = confined(path)
        self._root = real if os.path.isdir(real) else os.path.dirname(real)
        self._cache: Dict[Tuple[Tuple[str, str], ...], Loaded] = {}
        self._places()

    def _places(self) -> Dict[str, str]:
        """The model's files as they are now: the shown path and the real one, which must lie in the model's folder."""
        places = {}
        for path in model_files(self.path):
            real = confined(path)
            if os.path.commonpath([self._root, real]) != self._root:
                raise ReadError("%s: leads out of the model's folder" % path)
            places[path.replace(os.sep, "/")] = real
        return places

    def texts(self) -> Texts:
        return {shown: read_text(real) for shown, real in self._places().items()}

    @staticmethod
    def version(texts: Texts) -> str:
        digest = hashlib.sha256()
        for name, text in sorted(texts.items()):
            digest.update(("%d %s %d " % (len(name), name, len(text))).encode("utf-8") + text.encode("utf-8"))
        return digest.hexdigest()

    def load(self, texts: Texts) -> Loaded:
        """Check the texts with the validator, layer by layer, and run every case."""
        key = tuple(sorted(texts.items()))
        if key not in self._cache:
            while len(self._cache) >= _KEPT:
                del self._cache[next(iter(self._cache))]
            self._cache[key] = self._load(texts)
        return self._cache[key]

    def _load(self, texts: Texts) -> Loaded:
        report = Report()
        documents = {file: strict_yaml.load(text, file, report) for file, text in texts.items()}
        model = None if len(report) else checked_model(list(documents.items()), self.path, report)
        runner = None
        if model is not None:
            runner = CaseRunner(model)
            runner.run()
        return Loaded(texts, documents, report.findings(), model, runner)

    def write(self, texts: Texts, version: str) -> List[str]:
        """Write the files that differ. Refused when the files are not the ones the person saw."""
        places = self._places()
        now = {shown: read_text(real) for shown, real in places.items()}
        if self.version(now) != version:
            raise Conflict("The model's files changed on disk after this page read them. Nothing was written. Reload and try again.")
        changed = [shown for shown in places if texts.get(shown, now[shown]) != now[shown]]
        for shown in changed:
            _write(places[shown], texts[shown])
        return changed


def _write(path: str, text: str) -> None:
    """Replace a file in one step, so that a failure leaves the old file whole."""
    content = text.encode("utf-8")
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".explorer-")
    try:
        with os.fdopen(handle, "wb") as out:
            out.write(content)
        shutil.copymode(path, temporary)
        os.replace(temporary, path)
    except BaseException:  # also when the person stops the explorer: no half-made file stays behind
        with contextlib.suppress(FileNotFoundError):  # os.replace may already have moved it
            os.unlink(temporary)
        raise
