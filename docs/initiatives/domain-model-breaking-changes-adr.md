# ADR: Changes to a domain model are compared with the base, and a break needs a major version

- **Status:** Proposed (2027-01-01). The Maintainer decided that a break needs a
  [major version](#a-break-needs-a-major-version); merging this record accepts the detail, the detector and the report-only check.
- **Date:** 2027-01-01
- **Issue:** [#1887](https://github.com/combsmith/.github/issues/1887), part of
  [#1877](https://github.com/combsmith/.github/issues/1877)
- **Reference:** [`standards/domain-model-changes.md`](../../standards/domain-model-changes.md)
- **Related:** [`domain-model-language-adr.md`](domain-model-language-adr.md),
  [breaking changes](../agents/breaking-changes.md)

**Verdict:** a script labels every change to a model safe, breaking or undecided, by fixed rules, and a check reports it.
Undecided counts as breaking. Every model carries a version, and a breaking change must raise its major number. The bump
declares the break. It is not an approval, which a person still gives in the review of the pull request.

## Context

A model is a contract with several parties. A change can break one and not another, and none of them sees it in a diff.
The validator says whether a model is sound, not whether it still keeps its promises.

| Group | What it relies on | What breaks it |
|---|---|---|
| Stored events | Every event ever stored can still be read and replayed | Any change of shape but a new optional field; a transition or a guard that no longer accepts an old event |
| Other contexts that consume events | The shape and meaning of an event, and that it is emitted | A new or wider value, a missing field, an event that is no longer emitted |
| Callers of a command | What was accepted is accepted, and a refusal has a known name | A new required field, a tighter rule, another rejection, another way to handle a repeat |
| Readers of a read model or query | The fields, the key and what a row means | A missing field, a value never seen before, another filter |
| People in a role | They may do what they could do | A role removed from a command |
| Instances that exist | Their state is allowed and has a way out | A tighter invariant, a removed state or transition |
| Senders of external input | What they send is understood | A new required field |
| Whoever relies on an automation | It acts | A policy removed, or acting under another condition |

## Decision

1. **Every construct has a rule.** `scripts/domain_model_changes/rules.py` lists each construct of the schema and its
   rules. A test derives the constructs from the schema, so the language cannot grow without a verdict.
2. **Position decides.** The same change to a type is safe in one place and breaking in another, so a field is judged by where it
   stands: input, output, state or stored event.
3. **Events follow the standard.** A new optional field is safe and raises `schema_version`. Anything else is a new event type.
   The language has no event versions, so the script reminds and cannot verify.
4. **A rule is looser only with a proof.** Two rule trees are normalised and a small set of sound steps looks for a proof. A test
   checks those steps against the evaluator on thousands of random rules. Without a proof the verdict is undecided.
5. **A rename is a removal and an addition.** The report says so. It does not guess.
6. **Old cases run against the new rules.** See below.
7. **Models are matched by context name.** A moved folder is the same model. A renamed or split context is not.
8. **A base that cannot be read is an error**, and a base that is not valid needs a major bump above the version it names. Neither is ever "no changes".
9. **Every model has a version, and it must rise as far as the changes ask.** See below.
10. **Report only until the pilot passes**, with an input that makes a version that does not fit fail the check.

### Running old cases earns its place

It costs about a hundred lines, because the validator's engine does the work. It finds what comparing text cannot: that removing one precondition
gives some callers another rejection, or that a looser guard moves an old history elsewhere. It also answers the one way to hide a
change behind safe edits, which is to change a case together with its rule. And its message is the clearest in the report:
"this case gave X and now gives Y". Fields that only the new version has are left out of the comparison, so an added field
is not taken for a change. A refused command that is now accepted is safe.

### Considered and not taken

- **A full solver for rules.** It would decide more, and bring a large dependency whose answers are hard to explain. A wrong
  "undecided" costs one look.
- **Guessing renames by likeness.** A wrong guess hides a break.
- **A safe label for what no consumer uses.** One repo cannot know its consumers.
- **Calling a wider permission or a new policy breaking.** They deserve a look, and break nobody. They are listed as safe.

## A break needs a major version

Decided by the Maintainer on 2027-01-01: "Lets include a version in the DSL and require major version bump if breaking change".
The question had been how a person approves a breaking change, when agents act through the Maintainer's own account. The
decision replaces it: the check asks for a declaration, and approval stays where it was.

### What the bump is, and what it is not

- **It makes a break explicit.** Nobody can break a model and have the check stay silent. The declaration is one line in the diff, beside the
  change, and the report lists what made it necessary.
- **It is not proof that a person approved.** An agent can write it. [Breaking changes](../agents/breaking-changes.md) still
  requires human approval, which happens in the review of the pull request. The check does not see it and does not claim to.
- **It does not make stored events readable.** They keep the shape they were stored in. The report says so for each break that reaches them
  and points to the alternative. There is no separate gate for it: with a major bump such a change passes. That is a known limit.

### The detail, which was left to this record

- **The field is `version`, in the context document.** It is required. `language` stays what it was, the version of the language.
- **MAJOR is at least 1.** In common use, 0.x means that anything may change, so a model could stay there and never declare a break.
  The case for 0.x is a model still being drafted. That model lives on its branch, where only the last state is compared with
  the base. Once merged, others can rely on it.
- **Three plain numbers, and nothing else.** A pre-release or build suffix would need rules of its own for what is higher, and a model on
  the main branch is not a pre-release. At most nine digits each, so that every tool can hold them as a whole number.
- **Three levels.** Anything breaking or undecided needs MAJOR. Of what is safe, whatever changes what the model means needs MINOR, and wording,
  cases, order and rewritten rules need PATCH. The table of rules names the level of each.
- **What the script does not see needs no bump:** comments, layout, the order of keys. Nor does moving a model or a slice
  to another file: the model is the same. A bump for these could not be checked.
- **Too large is allowed, down is not.** A larger bump hides nothing. The author may know of a break that the script cannot see.
  A lower version would make two different models share one version.
- **A base without a version counts as 1.0.0.** Every model today is such a base. Taking any first version as enough would
  have let a break through once in each model.
- **No bump settles** a new version that is not valid, two models with one context, a base whose version cannot be read, or a deleted
  context. A deletion that passed would be the way around every rule: rename the context, and change what you like.
  So a context is retired in two steps: emptied with a major bump, which reports every part that goes, and then deleted.

**No new version of the language.** The field is required, which would normally need a new major version. The language was merged on
2027-01-01, in [#1879](https://github.com/combsmith/.github/pull/1879). On that day no release tag of the standards held it, and a
search of the organization's repositories found no model outside this one. The skills in `bmad-bgreat-suite` describe how
to write a model and hold none.

### Options not taken

| Option | Why not |
|---|---|
| A label, a comment, a tick box, a code owner's review or a manually started workflow, read by the check | Each can come from the Maintainer's account, which agents use. It would look like proof and be none |
| A protected environment with the Maintainer as reviewer | The same: GitHub's API approves a waiting deployment with that account's token |
| A protected environment with a second account that only the Maintainer uses | It holds against ordinary agent work, but not against an agent with an admin token. One more account, and a tap for every break |
| A signature by a hardware key over the findings | It holds as well, with the same admin limit. Scripts and a key to look after |
| Identities of their own for all agents | The only full separation, and a change to every workflow and session, far beyond this check |

Nothing here prevents one of them later. Until then the check claims only what it can show.

### The caller file is part of the gate

On `pull_request` GitHub runs the caller file as the pull request has it, so a pull request could turn `blocking` off for
itself. Before the check is trusted to block, the caller must be required through an organization ruleset, as
[`instruction-hygiene`](../../standards/rulesets/instruction-hygiene.json) is. That is a setting, and it is not changed here.

## Consequences

- A change to a model shows who it breaks, before it merges, and its version says that it does.
- Nearly every change to a model edits its version, so two pull requests on one model conflict there. That is the moment to compare again.
- Some harmless changes are undecided and need a look. That is the intended side to err on.
- The language, its schema and the change rules now move together: a new construct needs a rule, a bump and a fixture.
- It compares models, not services. A service that does not do what its model says is not found.
