"""A session as a case in the model's own format, checked by the validator before it is written."""

from __future__ import annotations

import re
from typing import List, Optional

from .. import yaml_text
from ..model import Model
from .play import Player
from .wording import raw_record, words
from .workspace import RequestError, Texts, Workspace


def draft(workspace: Workspace, texts: Texts, start: Optional[dict], steps: List[dict], name: str, description: str) -> dict:
    """The case the last command of the session makes, where it would go, and what the validator says about it.

    Nothing is written. ``valid`` is the validator's verdict on the whole model with the case in it.
    """
    loaded = workspace.load(texts)
    if loaded.model is None:
        raise RequestError("The model has problems, so no case can be made from it.")
    case = _case(loaded.model, start, steps, _slug(name), description.strip())
    command = str(steps[-1]["command"])
    held = next(((body, src) for body, src in loaded.model.slices.values() if body.get("command") == command), None)
    if held is None:
        raise RequestError("The command %s has no state-change slice to hold a case, so none can be saved." % command)
    body, src = held
    path = src.path + ("cases",)
    after = dict(texts, **{src.file: yaml_text.append(texts[src.file], path, case)})
    found = workspace.load(after).findings
    earlier = {finding.message for finding in loaded.findings}
    return {"name": case["name"], "file": src.file, "yaml": "\n".join(yaml_text.block([case])) + "\n", "valid": not found, "texts": after,
            "problems": [{"rule": f.rule, "message": f.message, "file": f.file, "line": f.line, "earlier": f.message in earlier} for f in found]}


def _slug(name: str) -> str:
    slug = "-".join(re.findall(r"[a-z0-9]+", words(name) if name.isidentifier() else name.lower().replace("'", "")))
    if not re.match(r"[a-z]", slug):
        raise RequestError("Give the case a name that starts with a letter and says what it shows.")
    return slug


def _case(model: Model, start: Optional[dict], steps: List[dict], name: str, description: str) -> dict:
    if not steps:
        raise RequestError("There is nothing to save yet: issue a command first.")
    player = Player(model)
    turn = player.turns(player.start(start), steps)[-1]
    if turn.outcome is None or turn.data is None:
        raise RequestError("The last command had no outcome that a case can state. A case shows a command that is accepted or refused.")
    aggregate = model.section("commands")[turn.command]["aggregate"]
    identity = model.section("aggregates")[aggregate]["identity"]

    def written(events) -> List[dict]:
        return [{"event": event, "with": raw_record(record, model.fields("events", event), model)} for event, record in events]

    case: dict = {"name": name}
    if description:
        case["description"] = description
    given = [(event, record) for event, record in turn.before.events
             if model.section("events")[event]["aggregate"] == aggregate and record[identity] == turn.data[identity]]
    if given:
        case["given"] = written(given)
    case["issuer"] = turn.issuer
    case["when"] = raw_record(turn.data, model.fields("commands", turn.command), model)
    case["then"] = {"rejected": turn.outcome.rejected} if turn.outcome.rejected else {"events": written(turn.outcome.events)}
    return case
