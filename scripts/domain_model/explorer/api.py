"""What the page can ask for. Each request holds the whole session, and the answer depends on it and the files only."""

from __future__ import annotations

from typing import Callable, Dict, List, Optional

from ..cases import Problem
from ..expr import EvalError
from . import casebook, whatif
from .describe import describe, identified
from .play import Player
from .workspace import Loaded, RequestError, Texts, Workspace

_MAX_STEPS = 200


class Api:
    """The requests by name. Only ``save_case`` and ``save_change`` write, and only what the person was shown."""

    def __init__(self, workspace: Workspace) -> None:
        self.workspace = workspace
        self.calls: Dict[str, Callable[[dict], dict]] = {
            "model": self.model, "play": self.play, "compare": self.compare,
            "draft_case": self.draft_case, "save_case": self.save_case, "save_change": self.save_change}

    def _texts(self, request: dict) -> Texts:
        """The model's files with the person's working changes, if any."""
        return whatif.changed(self.workspace.texts(), _list(request, "edits"))

    @staticmethod
    def _problems(loaded: Loaded) -> List[dict]:
        return [{"rule": f.rule, "message": f.message, "file": f.file, "line": f.line} for f in loaded.findings]

    def model(self, request: dict) -> dict:
        """The model in words, and the rules that can be changed. Always the files as they are, without working changes."""
        texts = self.workspace.texts()
        loaded = self.workspace.load(texts)
        told = {"version": self.workspace.version(texts), "path": self.workspace.path, "problems": self._problems(loaded), "model": None, "rules": []}
        if loaded.model is not None:
            told.update(model=describe(loaded.model), rules=whatif.changeable(loaded.model))
        return told

    def play(self, request: dict) -> dict:
        """The session so far, and what the chosen person may do now. Played with the working changes when there are any."""
        loaded = self.workspace.load(self._texts(request))
        if loaded.model is None:
            return {"playable": False, "problems": self._problems(loaded)}
        player = Player(loaded.model)
        steps = _list(request, "steps")
        try:
            world = player.start(_optional(request, "start"))
        except (Problem, EvalError) as broken:
            return {"playable": False, "problems": [{"rule": getattr(broken, "rule", ""), "message": str(broken), "file": "", "line": 0}]}
        turns = player.turns(world, steps)
        now = turns[-1].after if turns else world
        fresh = len(now.events) - len(turns[-1].before.events) if turns else min(len(now.events), 1)
        return {"playable": True, "start": player.picture(world), "turns": [turn.shown for turn in turns], "now": player.picture(now),
                "reactions": player.reactions(now, fresh), "identified": identified(loaded.model),
                "actions": player.actions(now, _optional(request, "who") or {"anyone": True}, _optional(request, "focus"))}

    def compare(self, request: dict) -> dict:
        texts = self.workspace.texts()
        edits = _list(request, "edits")
        after = whatif.changed(texts, edits)
        before, tried = self.workspace.load(texts), self.workspace.load(after)
        told = {"difference": whatif.difference(texts, after), "playable": tried.model is not None, "problems": self._problems(tried),
                "already": self._problems(before), "session": [], "cases": {"total": 0, "changed": []}}
        if before.model is not None and tried.model is not None:
            told.update(whatif.compare(before, tried, _optional(request, "start"), _list(request, "steps")))
        return told

    # Saving.
    def _draft(self, request: dict) -> dict:
        if _list(request, "edits"):
            raise RequestError("A change to a rule is being tried. Save or discard it first: a case is checked against the model as it is saved.")
        return casebook.draft(self.workspace, self.workspace.texts(), _optional(request, "start"), _list(request, "steps"),
                              _text(request, "name"), _text(request, "description"))

    def draft_case(self, request: dict) -> dict:
        found = self._draft(request)
        del found["texts"]
        return found

    def save_case(self, request: dict) -> dict:
        found = self._draft(request)
        texts = found.pop("texts")
        written = self.workspace.write(texts, _text(request, "version")) if found["valid"] else []
        return dict(found, saved=bool(written), version=self.workspace.version(self.workspace.texts()))

    def save_change(self, request: dict) -> dict:
        """Write the working change. A change that leaves the model unreadable is refused; cases that now fail are reported."""
        after = self._texts(request)
        loaded = self.workspace.load(after)
        if loaded.model is None:
            return {"saved": False, "files": [], "problems": self._problems(loaded), "version": ""}
        written = self.workspace.write(after, _text(request, "version"))
        return {"saved": bool(written), "files": written, "problems": self._problems(loaded), "version": self.workspace.version(self.workspace.texts())}


def _list(request: dict, key: str) -> List[dict]:
    value = request.get(key, [])
    if not isinstance(value, list) or not all(isinstance(item, dict) for item in value) or len(value) > _MAX_STEPS:
        raise RequestError("The request is not in the form the page sends: %s." % key)
    return value


def _optional(request: dict, key: str) -> Optional[dict]:
    value = request.get(key)
    if value is not None and not isinstance(value, dict):
        raise RequestError("The request is not in the form the page sends: %s." % key)
    return value


def _text(request: dict, key: str) -> str:
    value = request.get(key, "")
    if not isinstance(value, str):
        raise RequestError("The request is not in the form the page sends: %s." % key)
    return value
