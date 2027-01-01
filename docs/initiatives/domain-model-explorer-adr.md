# ADR: The domain explorer is a small local Python server with a static page

- **Status:** Proposed (2027-01-01). The Maintainer asked for the explorer; merging this record accepts how it is built.
- **Date:** 2027-01-01
- **Issue:** [#1888](https://github.com/combsmith/.github/issues/1888)
- **Extends:** [the domain model language](domain-model-language-adr.md)
- **How to use it:** [Exploring a model](../../standards/domain-model-language.md#exploring-a-model)

**Verdict:** `scripts/explore-domain-model.py` serves one static page on `127.0.0.1` with Python's standard library.
The validator's engine gives every answer. The page has no build step, no library and no outside request.

## Context

People who know the business must be able to see a model, try it and question its rules without reading YAML. The
validator already decides what a command does. A second engine in the browser would sooner or later disagree with it.

## Decision

1. **One engine.** `scripts/domain_model/` evaluates every rule. What it lacked was added there with tests: rules as
   sentences (`readable.py`), what is permitted when some fields are unknown (`foresee.py`), and edits that keep a
   file's text (`yaml_text.py`). The page only draws.
2. **A local Python server and a static page.** HTML, CSS and JavaScript are plain files. A session is held by the
   page and replayed by the server on each request, so a step back or a changed rule is the same replay.
3. **Nothing is written silently.** Two requests write: save a case, save a change. Each needs a second click after
   the person saw what will be written, and is refused if the files changed meanwhile.
4. **Browser tests use Playwright** (Apache-2.0), as a test dependency only, with the Chrome already on the CI runner.

## Server or Pyodide

| | Local Python server | Python in the browser (Pyodide, MPL-2.0) |
|---|---|---|
| Engine | The same files the validator runs | The same files, in a WebAssembly build of Python |
| What we would ship | Nothing new | A runtime of several megabytes and its packages, committed and kept up to date, or a download |
| Saving to the model | An ordinary file write | Needs the browser's file access, which not every browser has, or a download to copy back |
| Attack surface | A local port, which needs the checks below | No port |
| Sharing by link | Not possible | Possible on a static site |

The server wins because saving is part of the job and there is no runtime to keep. Pyodide becomes the better choice
if people without a checkout need to explore a model by link. The page and the engine would carry over; only the
way they talk would change.

## Security

Any site open in the same browser can send requests to a local port, and a model can come from a pull request.

- Every request must name this server as its `Host`, which stops DNS rebinding, and carry no other `Origin`.
- Every call needs a key made for that run. It is in the part of the address after `#`, which browsers do not send.
- The server reads only the given model, through the validator's own path checks, and serves three fixed files.
- Text from a model goes only into text nodes. The content security policy permits no inline script, no outside
  address and no markup from strings. A browser test loads a model full of script tags.

It does not protect against another program run by the same user, which could read the files anyway.

## Consequences

- It needs Python and a checkout, like the validator.
- The state diagram is our own drawing. An aggregate with more than 12 states is shown as a list, because the lines
  are hard to follow past that. Larger models may justify a layout library later.
- It replays a session on every click. That is fast for models of the size of the samples; large models are untested.
- The browser job fails if the runner image stops holding Chrome. It does not skip.
