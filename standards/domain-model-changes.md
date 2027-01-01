# Domain Model Changes

What may change in a [domain model](domain-model-language.md) without breaking anyone, and a script that checks it.
It compares a model with its version on the base branch and labels every change. It applies
[breaking changes](../docs/agents/breaking-changes.md) to models.
Decision record: [`domain-model-breaking-changes-adr.md`](../docs/initiatives/domain-model-breaking-changes-adr.md)
([#1887](https://github.com/combsmith/.github/issues/1887)).

| Verdict | Meaning | Blocks |
|---|---|---|
| safe | Nobody who relies on the old version breaks | No |
| **breaking** | Someone breaks | Yes |
| **undecided** | The script cannot show that nobody breaks, so a person must decide. Treated as breaking | Yes |

## Running it

```bash
pip install --require-hashes --only-binary :all: -r scripts/domain-model-requirements.txt
python3 scripts/compare-domain-models.py --base origin/main PATH [PATH ...]    # --format json for machines
python3 scripts/compare-domain-models.py --list-rules
```

`PATH` is a folder below the working directory, at any level above the models, or one model file. Without `--head REV` the working tree is compared,
so a change can be checked before it is committed. `--base` is the commit to compare with. Use the merge base
(`git merge-base origin/main HEAD`) when `main` has moved on, or the changes of others are reported as yours.

| Exit code | Meaning |
|---|---|
| 0 | Nothing blocks, or `--blocking=false` |
| 1 | A change is breaking or undecided |
| 2 | Usage error, or a version that cannot be read. No verdict, whatever `--blocking` says |
| 70 | A fault in the script. No verdict |

Each finding gives the verdict, the file and line, the rule, who breaks and, where there is one, an alternative that breaks
nobody. Something that is gone is shown at its line in the base. Findings are sorted, blocking ones first, and are the same on every run.

## Who can break

| Name | Who |
|---|---|
| `stored-events` | Events already stored. They are never rewritten, so this is the strictest group |
| `consumers` | Other contexts that consume the events |
| `callers` | Whoever issues a command |
| `readers` | Whoever reads a read model or runs a query |
| `roles` | People acting in a role |
| `instances` | Instances that exist, perhaps in a state the new rules no longer allow |
| `senders` | The outside source of an external input |
| `reactions` | Whoever relies on a policy or a translation acting |

The same change to a field or a type means different things in different places. A type that several use gets one
finding for each kind of place.

| A field of | Accepting or giving less | Accepting or giving more |
|---|---|---|
| a command, an external input, a query | Breaks the sender | Safe |
| a read model | Safe | Breaks the reader, except that a new field is safe |
| the state of an aggregate | Breaks existing instances | Safe |
| an event | Breaks stored events | Breaks consumers, except that a new optional field is safe |

The row for events is the rule of the event-driven services standard
([#1878](https://github.com/combsmith/.github/pull/1878)): adding an optional field raises `schema_version`, and any
other change is a new event type. A new list field counts as another change, because that rule names optional fields only.

## How changes are judged

- **Names.** Things are matched by name, and models by the `context` they name, not by folder. A rename is a removal
  and an addition. The report says so and names what was added, and does not guess. A precondition or an invariant
  is the exception: when all but its name is the same, it is the same rule, because nobody outside sees the name.
- **Rules.** Both versions are brought into one form, so that `not (a < b)` and `a >= b` are the same. Then the script looks for a
  proof that whatever the old rule allowed is still allowed. With a proof the change is safe. With a proof that
  the new rule allows nothing new, and none that it still allows everything, it is breaking. With neither it is undecided. Where a rule selects or gives a value (`when` of an
  emitted event, `where` of a query, a projection), looser is not safer, so any change of meaning is undecided.
- **Old cases.** The cases of the base run against the new rules, with the validator's own engine. An old case that
  has another outcome is breaking, whatever the other rules say. This finds a case that was edited to fit a
  changed rule. A command that was refused and is now accepted is safe.
- **Text.** Comments, layout and the order of keys are not changes. Descriptions, order without meaning, and cases are
  safe and are still listed.

## New, deleted, moved, split and broken models

| Situation | Result |
|---|---|
| The base has no such context | `context/added`, safe |
| The context is gone, renamed, or split into others | `context/removed`, breaking. What left a context that stays is reported one by one |
| The folder moved, or a slice moved to its own file | Safe. The context is the same |
| Two models name one context | `context/duplicated`, undecided |
| One version is not valid, or is in a language version the script does not know | `base/invalid` or `head/invalid`, undecided. If only slices or cases are wrong, the rest is compared |
| A broken model that this change does not touch | Not reported. The validator reports it |
| The base commit, a file or its text cannot be read, or a model is a link | Exit code 2, never "no changes" |
| No model at a given path in either version | Exit code 2. At the default path it is fine: the repo has no models |

## In CI

Copy [`workflows/domain-model-breaking.yml`](workflows/domain-model-breaking.yml). It calls
[`domain-model-breaking-reusable.yml`](../.github/workflows/domain-model-breaking-reusable.yml), which compares a pull
request with the tip of its base branch and a merge queue entry with the queue's base. It needs `contents: read` and no secrets.

**It only reports** until the pilot has passed. `blocking: true` makes a breaking or undecided change fail the
check. A run without a verdict fails in both modes.

**It cannot record an approval yet.** Nothing in the org can tell the Maintainer from an agent that acts as the
Maintainer, so a label, a comment, a review or a pull request text is not accepted, and no such way is
offered. The [decision record](../docs/initiatives/domain-model-breaking-changes-adr.md#approval) compares the options. Until one is chosen, a change that is
blocked can only be merged past the check by an organization admin. Each report ends with a fingerprint of what an approval would cover: both
versions of each affected context, and the findings that block. It changes when any of them does.

## What it cannot decide

- **Versions of stored events.** `schema_version` is not in the model. The script says when it must be raised, and cannot see
  whether it was. Nor can it see a converter for old events.
- **Which events are published.** The language does not say, so every event is treated as stored and consumed.
- **Who really uses something.** It reads one repo. It never says that nobody uses a thing.
- **Most changed rules.** The proof search is small. It knows literals, ranges, lists of values, and how `and`, `or`,
  `not`, `if`, `match`, `unwrap`, `all` and `any` combine. It does no arithmetic, and it does not combine two rules. Splitting one precondition into two is
  reported as a new one. Now and then a rule that means the same, written in a way the search cannot follow, is called
  tightened or undecided. It is never called safe without a proof.
- **Behaviour no old case shows.** An old case is evidence when it fails, and proves nothing when it passes.
- **Whether a wider permission is wise.** More issuers for a command, or a new policy, breaks nobody and is labelled safe.
- **Code.** Whether a service does what its model says is not checked here.
- **Changes over several pull requests.** Each is compared with its own base.

## Every kind of change

`--list-rules` prints this table. Every rule has a fixture in
[`test/domain-model/change_fixtures.py`](../test/domain-model/change_fixtures.py) or a test in `test_change_files.py` and `test_change_rules.py`. A test derives the
constructs from the language's schema and fails when one has no rule.

| Rule | Verdict | Who breaks | What changed |
|---|---|---|---|
| `aggregate/added` | safe | nobody | An aggregate is new. |
| `aggregate/identity-changed` | **breaking** | instances, callers | Another field identifies the aggregate. |
| `aggregate/refusal-added` | safe | nobody | The aggregate names a refusal it did not name. |
| `aggregate/refusal-changed` | **breaking** | callers | The aggregate refuses with another rejection. |
| `aggregate/refusal-removed` | safe | nobody | The aggregate no longer names a refusal; the change that made it unused is reported on its own. |
| `aggregate/removed` | **breaking** | instances, callers | An aggregate is gone. |
| `base/invalid` | **undecided** | stored-events, consumers, callers, readers, roles, instances | The version on the base branch is not a valid model, so the comparison is missing or incomplete. |
| `command/added` | safe | nobody | A command is new. |
| `command/aggregate-changed` | **breaking** | callers | The command acts on another aggregate. |
| `command/emit-added` | **undecided** | consumers, callers | The command emits one more event. If a state forbids that event, the whole command is refused. |
| `command/emit-condition-changed` | **undecided** | consumers | An event is emitted under another condition. |
| `command/emit-order-changed` | **undecided** | consumers | The events of the command come in another order. |
| `command/emit-removed` | **breaking** | consumers | The command no longer emits an event. |
| `command/emit-value-added` | safe | nobody | The command gives a value to an event field that is new. |
| `command/emit-value-changed` | **undecided** | consumers | An event field gets another value, so it may mean something else. |
| `command/field-now-optional` | safe | nobody | A required field became optional in a command. |
| `command/field-now-required` | **breaking** | callers | An optional field became required in a command. |
| `command/field-removed` | **breaking** | callers | A field is gone from a command. |
| `command/field-type-changed` | **breaking** | callers | A field has another type in a command. |
| `command/issuer-added` | safe | nobody | More issuers may issue the command. Check that this is intended; it breaks nobody. |
| `command/issuer-removed` | **breaking** | roles, callers, reactions | Someone who could issue the command no longer can. |
| `command/list-field-added` | safe | nobody | A list field is new in a command. |
| `command/optional-field-added` | safe | nobody | An optional field is new in a command. |
| `command/precondition-added` | **breaking** | callers | A precondition is new, so a command that was accepted may be refused. |
| `command/precondition-issuer-added` | **breaking** | roles, callers | A precondition now also holds for issuers it did not hold for. |
| `command/precondition-issuer-removed` | safe | nobody | A precondition no longer holds for some issuers. |
| `command/precondition-loosened` | safe | nobody | A precondition accepts everything it did, and more. |
| `command/precondition-order-changed` | **undecided** | callers | Preconditions are checked in another order, so a caller may get another rejection. |
| `command/precondition-removed` | safe | nobody | A precondition is gone, so more is accepted. |
| `command/precondition-tightened` | **breaking** | callers | A precondition accepts less. |
| `command/precondition-unclear` | **undecided** | callers | A precondition changed, and it cannot be shown that it only got looser. |
| `command/rejection-changed` | **breaking** | callers | A precondition refuses with another rejection. |
| `command/removed` | **breaking** | callers | A command is gone. |
| `command/repeat-changed` | **breaking** | callers | A repeated command is handled differently. |
| `command/required-field-added` | **breaking** | callers | A required field is new in a command. |
| `command/type-narrowed` | **breaking** | callers | A type that allows less is used in a command. |
| `command/type-unclear` | **undecided** | callers | A type whose limits cannot be compared is used in a command. |
| `command/type-widened` | safe | nobody | A type that allows more is used in a command. |
| `context/added` | safe | nobody | A context is new. |
| `context/duplicated` | **undecided** | stored-events, consumers, callers, readers, roles, instances | Two models name the same context, so the versions cannot be matched. |
| `context/moved` | safe | nobody | The files of a context moved; its name did not change. |
| `context/removed` | **breaking** | stored-events, consumers, callers, readers, roles, instances | A context is gone. A renamed or split context looks like this too. |
| `context/unclassified` | **undecided** | stored-events, consumers, callers, readers, roles, instances | The versions differ in a way no rule here covers. |
| `description/changed` | safe | nobody | Only a description changed. Nothing reads it. |
| `event/added` | safe | nobody | An event type is new. |
| `event/aggregate-changed` | **breaking** | stored-events, consumers | The event belongs to another aggregate. |
| `event/creation-changed` | **breaking** | stored-events, instances | The event started or stopped creating the aggregate. |
| `event/effect-added` | safe | nobody | The event also sets a state field that is new. |
| `event/effect-changed` | **undecided** | stored-events, instances | The event changes the state differently, so replaying stored events may give another state. |
| `event/field-now-optional` | **breaking** | stored-events, consumers | A required field became optional in an event. |
| `event/field-now-required` | **breaking** | stored-events, consumers | An optional field became required in an event. |
| `event/field-removed` | **breaking** | stored-events, consumers | A field is gone from an event. |
| `event/field-type-changed` | **breaking** | stored-events, consumers | A field has another type in an event. |
| `event/list-field-added` | **breaking** | stored-events, consumers | A list field is new in an event. |
| `event/optional-field-added` | safe | nobody | An optional field is new in an event. |
| `event/removed` | **breaking** | stored-events, consumers | An event type is gone, but events of that type stay stored. |
| `event/required-field-added` | **breaking** | stored-events, consumers | A required field is new in an event. |
| `event/type-narrowed` | **breaking** | stored-events, consumers | A type that allows less is used in an event. |
| `event/type-unclear` | **undecided** | stored-events, consumers | A type whose limits cannot be compared is used in an event. |
| `event/type-widened` | **breaking** | stored-events, consumers | A type that allows more is used in an event. |
| `external/added` | safe | nobody | An external input is new. |
| `external/field-now-optional` | safe | nobody | A required field became optional in an external input. |
| `external/field-now-required` | **breaking** | senders | An optional field became required in an external input. |
| `external/field-removed` | **breaking** | senders | A field is gone from an external input. |
| `external/field-type-changed` | **breaking** | senders | A field has another type in an external input. |
| `external/list-field-added` | safe | nobody | A list field is new in an external input. |
| `external/optional-field-added` | safe | nobody | An optional field is new in an external input. |
| `external/removed` | **breaking** | senders | An external input is no longer accepted. |
| `external/required-field-added` | **breaking** | senders | A required field is new in an external input. |
| `external/type-narrowed` | **breaking** | senders | A type that allows less is used in an external input. |
| `external/type-unclear` | **undecided** | senders | A type whose limits cannot be compared is used in an external input. |
| `external/type-widened` | safe | nobody | A type that allows more is used in an external input. |
| `field/value-may-not-fit` | **undecided** | stored-events, callers, readers, reactions | A new field gets a value that its type may refuse, or that may not exist. Then what worked until now stops. |
| `head/invalid` | **undecided** | stored-events, consumers, callers, readers, roles, instances | The new version is not a valid model, so the comparison is missing or incomplete. |
| `invariant/added` | **breaking** | instances, callers | An invariant is new. An existing instance may break it already. |
| `invariant/loosened` | safe | nobody | An invariant allows everything it did, and more. |
| `invariant/removed` | safe | nobody | An invariant is gone, so more is allowed. |
| `invariant/tightened` | **breaking** | instances, callers | An invariant allows less. An existing instance may break it already. |
| `invariant/unclear` | **undecided** | instances, callers | An invariant changed, and it cannot be shown that it only got looser. |
| `language/major-changed` | **undecided** | stored-events, consumers, callers, readers, roles, instances | The file names another major version of the language, which may mean something else. |
| `language/minor-changed` | safe | nobody | The file names another minor version of the language, which means the same. |
| `lifecycle/added` | **breaking** | instances, callers | An aggregate has a lifecycle it did not have. |
| `lifecycle/field-changed` | **breaking** | instances | Another field holds the state of the lifecycle. |
| `lifecycle/initial-changed` | **breaking** | instances | New instances start elsewhere, and replaying a stored creating event gives another state. |
| `lifecycle/removed` | **breaking** | instances, callers | An aggregate no longer has a lifecycle. |
| `lifecycle/terminal-added` | **breaking** | instances, callers | A state can no longer be left. |
| `lifecycle/terminal-removed` | **undecided** | consumers, readers | A state that was final can be left. Someone may rely on it being final. |
| `old-case/not-comparable` | **undecided** | stored-events, consumers, callers, readers, roles, instances | Old cases cannot be run against the new rules, so nothing is known about their outcome. |
| `old-case/now-accepted` | safe | nobody | A command that an old case shows refused is now accepted, or its issuer is now permitted. |
| `old-case/outcome-changed` | **breaking** | stored-events, consumers, callers, readers, roles, instances, reactions, senders | An old case has another outcome under the new rules. |
| `order/changed` | safe | nobody | Only the order of entries changed, where order has no meaning. |
| `policy/added` | safe | nobody | A policy is new. It issues commands nobody issued before; it breaks nobody. |
| `policy/condition-changed` | **undecided** | reactions | The policy acts under another condition. |
| `policy/lookup-changed` | **undecided** | reactions | The policy looks up another row. |
| `policy/removed` | **breaking** | reactions | A policy is gone, so its command is no longer issued. |
| `policy/rewired` | **breaking** | reactions | The policy reacts to another event or issues another command. |
| `policy/value-added` | safe | nobody | The policy gives a value to a command field that is new. |
| `policy/value-changed` | **undecided** | reactions | The policy gives a command field another value. |
| `query/added` | safe | nobody | A query is new. |
| `query/field-now-optional` | safe | nobody | A required field became optional in the parameters of a query. |
| `query/field-now-required` | **breaking** | readers | An optional field became required in the parameters of a query. |
| `query/field-removed` | **breaking** | readers | A field is gone from the parameters of a query. |
| `query/field-type-changed` | **breaking** | readers | A field has another type in the parameters of a query. |
| `query/filter-changed` | **undecided** | readers | The query selects rows by another rule. |
| `query/list-field-added` | safe | nobody | A list field is new in the parameters of a query. |
| `query/optional-field-added` | safe | nobody | An optional field is new in the parameters of a query. |
| `query/read-model-changed` | **breaking** | readers | The query reads another read model. |
| `query/removed` | **breaking** | readers | A query is gone. |
| `query/required-field-added` | **breaking** | readers | A required field is new in the parameters of a query. |
| `query/type-narrowed` | **breaking** | readers | A type that allows less is used in the parameters of a query. |
| `query/type-unclear` | **undecided** | readers | A type whose limits cannot be compared is used in the parameters of a query. |
| `query/type-widened` | safe | nobody | A type that allows more is used in the parameters of a query. |
| `read-model/added` | safe | nobody | A read model is new. |
| `read-model/field-now-optional` | **breaking** | readers | A required field became optional in a read model. |
| `read-model/field-now-required` | safe | nobody | An optional field became required in a read model. |
| `read-model/field-removed` | **breaking** | readers | A field is gone from a read model. |
| `read-model/field-type-changed` | **breaking** | readers | A field has another type in a read model. |
| `read-model/key-changed` | **breaking** | readers | Another field is the key of the rows. |
| `read-model/list-field-added` | safe | nobody | A list field is new in a read model. |
| `read-model/optional-field-added` | safe | nobody | An optional field is new in a read model. |
| `read-model/projection-added` | **undecided** | readers | The read model follows one more existing event, so rows differ from before. |
| `read-model/projection-changed` | **undecided** | readers | An event changes the rows differently. |
| `read-model/projection-for-new-event` | safe | nobody | The read model also follows an event type that is new. |
| `read-model/projection-removed` | **undecided** | readers | The read model no longer follows an event, so rows differ from before. |
| `read-model/projection-value-added` | safe | nobody | A projection gives a value to a field that is new. |
| `read-model/projection-value-changed` | **undecided** | readers | A projection gives a field another value. |
| `read-model/removed` | **breaking** | readers | A read model is gone. |
| `read-model/required-field-added` | safe | nobody | A required field is new in a read model. |
| `read-model/type-narrowed` | safe | nobody | A type that allows less is used in a read model. |
| `read-model/type-unclear` | **undecided** | readers | A type whose limits cannot be compared is used in a read model. |
| `read-model/type-widened` | **breaking** | readers | A type that allows more is used in a read model. |
| `role/added` | safe | nobody | A role is new. |
| `role/removed` | **breaking** | roles | A role is gone. |
| `rule/rewritten` | safe | nobody | A rule or a limit is written or named differently and means the same. |
| `slice/changed` | safe | nobody | Slices or cases changed. Cases are examples; the old ones are run against the new rules separately. |
| `state/field-now-optional` | safe | nobody | A required field became optional in the state of an aggregate. |
| `state/field-now-required` | **breaking** | instances | An optional field became required in the state of an aggregate. |
| `state/field-removed` | **breaking** | instances | A field is gone from the state of an aggregate. |
| `state/field-type-changed` | **breaking** | instances | A field has another type in the state of an aggregate. |
| `state/list-field-added` | safe | nobody | A list field is new in the state of an aggregate. |
| `state/optional-field-added` | safe | nobody | An optional field is new in the state of an aggregate. |
| `state/required-field-added` | **breaking** | instances | A required field is new in the state of an aggregate. |
| `state/type-narrowed` | **breaking** | instances | A type that allows less is used in the state of an aggregate. |
| `state/type-unclear` | **undecided** | instances | A type whose limits cannot be compared is used in the state of an aggregate. |
| `state/type-widened` | safe | nobody | A type that allows more is used in the state of an aggregate. |
| `transition/added` | safe | nobody | A transition is new, so more is allowed. |
| `transition/guard-loosened` | safe | nobody | A guard allows everything it did, and more. |
| `transition/guard-tightened` | **breaking** | instances, callers | A guard allows less. A stored event may not replay. |
| `transition/guard-unclear` | **undecided** | instances, callers | A guard changed, and it cannot be shown that it only got looser. |
| `transition/may-overlap` | **undecided** | instances, callers | Two transitions for one event may now both hold. Only one may, so the event would fail. |
| `transition/removed` | **breaking** | instances, callers | A transition is gone. Instances in its state lose that way out, and a stored event may not replay. |
| `translation/added` | safe | nobody | A translation is new. It issues commands nobody issued before; it breaks nobody. |
| `translation/removed` | **breaking** | senders, reactions | A translation is gone, so its command is no longer issued. |
| `translation/rewired` | **breaking** | senders, reactions | The translation takes another input or issues another command. |
| `translation/value-added` | safe | nobody | The translation gives a value to a command field that is new. |
| `translation/value-changed` | **undecided** | senders, reactions | The translation gives a command field another value. |
| `type/added` | safe | nobody | A type is new. |
| `type/removed` | **breaking** | consumers, callers, readers | A type that fields use is gone. |
| `type/unused-changed` | safe | nobody | A type changed that no field uses in both versions. |
| `type/unused-removed` | safe | nobody | A type that no field uses is gone. |

## Versions

Rule ids are part of the contract, like the validator's, and an id is never reused. Making a safe change breaking is itself a
breaking change for the repos that run the check in blocking mode. The script is released with the
language ([standards versioning](standards-versioning.md)).
