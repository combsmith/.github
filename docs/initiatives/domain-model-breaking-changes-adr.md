# ADR: Changes to a domain model are compared with the base, and only a person may approve a break

- **Status:** Proposed (2027-01-01). Merging this record accepts the detector and the report-only check. The
  [approval](#approval) is an open choice for the Maintainer.
- **Date:** 2027-01-01
- **Issue:** [#1887](https://github.com/combsmith/.github/issues/1887), part of
  [#1877](https://github.com/combsmith/.github/issues/1877)
- **Reference:** [`standards/domain-model-changes.md`](../../standards/domain-model-changes.md)
- **Related:** [`domain-model-language-adr.md`](domain-model-language-adr.md),
  [breaking changes](../agents/breaking-changes.md)

**Verdict:** a script labels every change to a model safe, breaking or undecided, by fixed rules, and a check reports it.
Undecided counts as breaking. Nothing in the org today can tell the Maintainer from an agent that acts as the
Maintainer, so the check offers no approval until the Maintainer has chosen a way that can.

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
8. **A base that cannot be read is an error**, and a base that is not valid needs a person. Neither is ever "no changes".
9. **Report only until the pilot passes**, with an input that turns on blocking.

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
- **Blocking on a wider permission or a new policy.** They deserve a look, and break nobody. They are listed as safe.

## Approval

The requirement is that an agent cannot approve. Agents here push, comment and call the API as the Maintainer's own account:
the dev-lead bot acts as `don-petry` ([persona standards](../../standards/persona-standards.md)). So anything that account can do through
the API, an agent that holds its token can do.

### What exists does not tell a person from an agent

| Mechanism | Why it is not enough |
|---|---|
| Code owners and the `pr-quality` ruleset | The owners are `@combsmith/org-leads`: the Maintainer's account, which agents use, and `donpetry-bot`, a machine user that approves |
| A label, a comment, a tick box or text in the pull request | Any agent can write it, as the Maintainer |
| "Trusted human" checks in the mention workflows | They look at the login and the author association, which an agent acting as the Maintainer shares |
| A manually started workflow, as in `canary-rollout.yml` | It is started with the same token |
| Admin bypass of a ruleset | It follows the account too, and an agent with an admin token has it |
| A protected environment | The one used nowhere yet: this repo and `markets` have no environment with a required reviewer |

### Options

| | Option | Can an agent pass it? | Cost and limits |
|---|---|---|---|
| A | Protected environment, with `don-petry` as the reviewer | **Yes.** GitHub's REST API approves a waiting deployment with a classic token with `repo` scope of a reviewer | None, and no protection |
| B | Protected environment, with a separate account that only the Maintainer uses as the only reviewer, and admin bypass off | Not by approving, as long as no token or signed-in browser of that account is anywhere agents run. An agent with an **admin** token could still change the environment or bypass the ruleset | One more account, and a tap in the browser or phone. On the org's plan required reviewers work in public repos only |
| C | A signature by a hardware key over the report's fingerprint, checked against a pinned public key | Not without a touch of the key. The same admin limit holds, and an agent on the same computer can ask for a touch the Maintainer did not mean to give | Scripts and a key to look after. Works in private repos. Clumsy away from the desk |
| D | Agents get identities of their own, and the Maintainer's account and its admin rights leave every place agents run | No, and then A or a review by the Maintainer is enough | The most work: every workflow and session that uses the Maintainer's token changes |

**Recommendation: B now, and D as the goal.** B is small, uses what GitHub offers, binds an approval to one run of one commit, and keeps a
record. It holds against an agent doing ordinary work. **It does not hold against an agent with an organization admin
token, and nor does any other setting on GitHub**, because such an agent can change the setting. Only D closes that, so the
requirement is fully met when B is in place *and* no agent holds an admin credential. Option A must not be used: it looks like a
human gate and is not one.

### What is built, and what waits

Built: the verdict, the blocking input, and a fingerprint (`what an approval would cover`) over both versions of each affected
context and its blocking findings. An approval bound to it is void when any of them changes.

Waiting for the choice. For B:

1. The Maintainer creates the account and the environment, with that account as the only reviewer and admin bypass off.
2. A second job, which runs only when the comparison blocks, waits in that environment and shows the fingerprint. It must
   first read the environment's rules and fail when the reviewer is missing, because GitHub creates an environment that does
   not exist, without any rules.
3. One final job, the required check, passes when nothing blocks or the second job was approved.

Until then `blocking: true` has no approval path: a blocked change is merged only through an organization admin's ruleset bypass.

### The caller file is part of the gate

On `pull_request` GitHub runs the caller file as the pull request has it, so a pull request could turn `blocking` off for
itself. Before the check is trusted to block, the caller must be required through an organization ruleset, as
[`instruction-hygiene`](../../standards/rulesets/instruction-hygiene.json) is. That is a setting, and it is not changed here.

## Consequences

- A change to a model shows who it breaks, before it merges.
- Some harmless changes are undecided and need a look. That is the intended side to err on.
- The language, its schema and the change rules now move together: a new construct needs a rule and a fixture.
- It compares models, not services. A service that does not do what its model says is not found.
