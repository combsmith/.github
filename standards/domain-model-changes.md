# Domain Model Changes

What may change in a [domain model](domain-model-language.md) without breaking anyone, and a script that checks it.
It compares a model with the base branch, labels every change, and checks that the
[version of the model](domain-model-language.md#the-version-of-a-model) rose far enough. It applies
[breaking changes](../docs/agents/breaking-changes.md) to models.
Decision record: [`domain-model-breaking-changes-adr.md`](../docs/initiatives/domain-model-breaking-changes-adr.md)
([#1887](https://github.com/combsmith/.github/issues/1887)).

| Verdict | Meaning | Bump of the version |
|---|---|---|
| safe | Nobody who relies on the old version breaks | MINOR, or PATCH when nothing changed in meaning |
| **breaking** | Someone breaks | MAJOR |
| **undecided** | The script cannot show that nobody breaks. Treated as breaking | MAJOR |

**A bump is not an approval.** It makes a break explicit and puts it in the diff. Whoever edits the model writes it, an agent too.
[Breaking changes](../docs/agents/breaking-changes.md) still asks for a person's approval, which is given in the review of the pull request.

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
| 0 | The version of every model fits its changes, or `--blocking=false` |
| 1 | A version does not fit, or a change is one that no version settles |
| 2 | Usage error, or a commit or a file that cannot be read. No verdict, whatever `--blocking` says |
| 70 | A fault in the script. No verdict |

Each finding gives the verdict, the file and line, the rule, who breaks and, where there is one, an alternative that breaks
nobody. Something that is gone is shown at its line in the base. Findings are sorted, those that are not safe first, and are the same on every run.

After the findings comes one entry for each model that changed: the bump that is needed, the one that was found, and the
findings that ask for it, each with its rule id. When the bump suffices the run passes, and the breaking changes are still listed.

## The version

| What changed | The version must |
|---|---|
| Anything breaking or undecided | raise MAJOR |
| Otherwise, something safe that changes what the model means, such as a new event or a new optional field | raise at least MINOR |
| Otherwise, something safe that changes nothing in meaning: a description, a case, the order of entries, a rule written another way | raise at least PATCH |
| Nothing the script sees: a comment, the layout, the order of keys, a slice or a model moved to another file or folder | do nothing |

- **Numbers below the one that rises go back to 0:** `1.4.2` becomes `1.4.3`, `1.5.0` or `2.0.0`.
- **More than is needed is allowed,** and so is skipping a number. It misleads nobody into missing a break.
- **Down is an error,** whatever changed.
- **A new model starts at `1.0.0`.**
- **A base without a version** is from before the field existed, and counts as `1.0.0`. Adding `version: "1.0.0"` alone fits; a break
  in the same change needs `2.0.0`.
- **Several pull requests.** Each is compared with its own base. When another one lands first, compare again with the new base.

Some changes no version settles, and they fail whatever it says (`version/no-bump-counts`):

- **The new version is not valid**, or two models name one context. Mend it.
- **The base is not valid and its version cannot be read.** Nothing shows that the new version is higher. If the version can be
  read, a major bump settles it. If only the base had two models for one context, the one that stays rises above both.
- **A context is gone, or renamed.** It has no version left to raise. To retire one, first empty it: keep `language`, `context` and `version`,
  remove the rest, and raise MAJOR. Every part that goes is then reported, with who breaks. Deleting the empty model in a later change is safe.
  For a rename, add the new context beside the old one and retire the old one this way.

**A bump does not mend stored events.** Events already stored keep their old shape, whatever the version says. When a break reaches them, the
report says so on a line of its own and points to the alternative, which is usually a new event type. Nothing more is checked:
with a major bump such a change passes, so it is for the reviewer to ask how the old events are still read.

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
| a read model | Safe, except that a narrower type is undecided: a stored event may give the view a value the type refuses | Breaks the reader, except that a new field is safe |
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
| The context is gone, renamed, or split into others | `context/removed`, breaking, and [no version settles it](#the-version). What left a context that stays is reported one by one |
| The context is gone, and declared nothing any more | `context/empty-removed`, safe |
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

**It only reports** until the pilot has passed. `blocking: true` makes the check fail when a version does not fit: when the bump is too
small, or when no bump settles the change. A run without a verdict fails in both modes.

On `pull_request` GitHub runs the caller file as the pull request has it, so a pull request could turn `blocking` off for itself. Before the
check is relied on, the caller must be required through an organization ruleset.

## What it cannot decide

- **Whether a person approved a break.** It sees a version, not who wrote it or why. See [above](#domain-model-changes).
- **Whether stored events can still be read** after a major bump. See [the version](#the-version).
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

## Every version rule

`--list-rules` prints this table after the next one. Each rule has fixtures in
[`test/domain-model/test_change_versions.py`](../test/domain-model/test_change_versions.py).

| Rule | What must hold |
|---|---|
| `version/new-model` | A new model starts at 1.0.0. |
| `version/no-bump-counts` | The change is one that a version can settle: not a deleted context, two models with one context, a new version that is not valid, or a base whose version cannot be read. |
| `version/not-reset` | When a number rises, the ones after it go back to 0. |
| `version/too-small` | The version rises at least as far as the changes ask. |
| `version/went-down` | The version never goes down. |

## Every kind of change

`--list-rules` prints this table. Every rule has a fixture in
[`test/domain-model/change_fixtures.py`](../test/domain-model/change_fixtures.py) or a test in `test_change_files.py` and `test_change_rules.py`. A test derives the
constructs from the language's schema and fails when one has no rule.

| Rule | Verdict | Bump | Who breaks | What changed |
|---|---|---|---|---|
| `aggregate/added` | safe | minor | nobody | An aggregate is new. |
| `aggregate/identity-changed` | **breaking** | major | instances, callers | Another field identifies the aggregate. |
| `aggregate/refusal-added` | safe | minor | nobody | The aggregate names a refusal it did not name. |
| `aggregate/refusal-changed` | **breaking** | major | callers | The aggregate refuses with another rejection. |
| `aggregate/refusal-removed` | safe | minor | nobody | The aggregate no longer names a refusal; the change that made it unused is reported on its own. |
| `aggregate/removed` | **breaking** | major | instances, callers | An aggregate is gone. |
| `base/invalid` | **undecided** | major | stored-events, consumers, callers, readers, roles, instances | The version on the base branch is not a valid model, so the comparison is missing or incomplete. |
| `command/added` | safe | minor | nobody | A command is new. |
| `command/aggregate-changed` | **breaking** | major | callers | The command acts on another aggregate. |
| `command/emit-added` | **undecided** | major | consumers, callers | The command emits one more event. If a state forbids that event, the whole command is refused. |
| `command/emit-condition-changed` | **undecided** | major | consumers | An event is emitted under another condition. |
| `command/emit-order-changed` | **undecided** | major | consumers | The events of the command come in another order. |
| `command/emit-removed` | **breaking** | major | consumers | The command no longer emits an event. |
| `command/emit-value-added` | safe | minor | nobody | The command gives a value to an event field that is new. |
| `command/emit-value-changed` | **undecided** | major | consumers | An event field gets another value, so it may mean something else. |
| `command/field-now-optional` | safe | minor | nobody | A required field became optional in a command. |
| `command/field-now-required` | **breaking** | major | callers | An optional field became required in a command. |
| `command/field-removed` | **breaking** | major | callers | A field is gone from a command. |
| `command/field-type-changed` | **breaking** | major | callers | A field has another type in a command. |
| `command/issuer-added` | safe | minor | nobody | More issuers may issue the command. Check that this is intended; it breaks nobody. |
| `command/issuer-removed` | **breaking** | major | roles, callers, reactions | Someone who could issue the command no longer can. |
| `command/list-field-added` | safe | minor | nobody | A list field is new in a command. |
| `command/optional-field-added` | safe | minor | nobody | An optional field is new in a command. |
| `command/precondition-added` | **breaking** | major | callers | A precondition is new, so a command that was accepted may be refused. |
| `command/precondition-issuer-added` | **breaking** | major | roles, callers | A precondition now also holds for issuers it did not hold for. |
| `command/precondition-issuer-removed` | safe | minor | nobody | A precondition no longer holds for some issuers. |
| `command/precondition-loosened` | safe | minor | nobody | A precondition accepts everything it did, and more. |
| `command/precondition-order-changed` | **undecided** | major | callers | Preconditions are checked in another order, so a caller may get another rejection. |
| `command/precondition-removed` | safe | minor | nobody | A precondition is gone, so more is accepted. |
| `command/precondition-tightened` | **breaking** | major | callers | A precondition accepts less. |
| `command/precondition-unclear` | **undecided** | major | callers | A precondition changed, and it cannot be shown that it only got looser. |
| `command/rejection-changed` | **breaking** | major | callers | A precondition refuses with another rejection. |
| `command/removed` | **breaking** | major | callers | A command is gone. |
| `command/repeat-changed` | **breaking** | major | callers | A repeated command is handled differently. |
| `command/required-field-added` | **breaking** | major | callers | A required field is new in a command. |
| `command/type-narrowed` | **breaking** | major | callers | A type that allows less is used in a command. |
| `command/type-unclear` | **undecided** | major | callers | A type whose limits cannot be compared is used in a command. |
| `command/type-widened` | safe | minor | nobody | A type that allows more is used in a command. |
| `context/added` | safe | none | nobody | A context is new. |
| `context/duplicated` | **undecided** | no version settles it | stored-events, consumers, callers, readers, roles, instances | Two models name the same context, so the versions cannot be matched. |
| `context/empty-removed` | safe | none | nobody | A context is gone that declared nothing any more. |
| `context/moved` | safe | none | nobody | The files of a context moved; its name did not change. |
| `context/removed` | **breaking** | no version settles it | stored-events, consumers, callers, readers, roles, instances | A context is gone. A renamed or split context looks like this too. |
| `context/unclassified` | **undecided** | major | stored-events, consumers, callers, readers, roles, instances | The versions differ in a way no rule here covers. |
| `description/changed` | safe | patch | nobody | Only a description changed. Nothing reads it. |
| `event/added` | safe | minor | nobody | An event type is new. |
| `event/aggregate-changed` | **breaking** | major | stored-events, consumers | The event belongs to another aggregate. |
| `event/creation-changed` | **breaking** | major | stored-events, instances | The event started or stopped creating the aggregate. |
| `event/effect-added` | safe | minor | nobody | The event also sets a state field that is new. |
| `event/effect-changed` | **undecided** | major | stored-events, instances | The event changes the state differently, so replaying stored events may give another state. |
| `event/field-now-optional` | **breaking** | major | stored-events, consumers | A required field became optional in an event. |
| `event/field-now-required` | **breaking** | major | stored-events, consumers | An optional field became required in an event. |
| `event/field-removed` | **breaking** | major | stored-events, consumers | A field is gone from an event. |
| `event/field-type-changed` | **breaking** | major | stored-events, consumers | A field has another type in an event. |
| `event/list-field-added` | **breaking** | major | stored-events, consumers | A list field is new in an event. |
| `event/optional-field-added` | safe | minor | nobody | An optional field is new in an event. |
| `event/removed` | **breaking** | major | stored-events, consumers | An event type is gone, but events of that type stay stored. |
| `event/required-field-added` | **breaking** | major | stored-events, consumers | A required field is new in an event. |
| `event/type-narrowed` | **breaking** | major | stored-events, consumers | A type that allows less is used in an event. |
| `event/type-unclear` | **undecided** | major | stored-events, consumers | A type whose limits cannot be compared is used in an event. |
| `event/type-widened` | **breaking** | major | stored-events, consumers | A type that allows more is used in an event. |
| `external/added` | safe | minor | nobody | An external input is new. |
| `external/field-now-optional` | safe | minor | nobody | A required field became optional in an external input. |
| `external/field-now-required` | **breaking** | major | senders | An optional field became required in an external input. |
| `external/field-removed` | **breaking** | major | senders | A field is gone from an external input. |
| `external/field-type-changed` | **breaking** | major | senders | A field has another type in an external input. |
| `external/list-field-added` | safe | minor | nobody | A list field is new in an external input. |
| `external/optional-field-added` | safe | minor | nobody | An optional field is new in an external input. |
| `external/removed` | **breaking** | major | senders | An external input is no longer accepted. |
| `external/required-field-added` | **breaking** | major | senders | A required field is new in an external input. |
| `external/type-narrowed` | **breaking** | major | senders | A type that allows less is used in an external input. |
| `external/type-unclear` | **undecided** | major | senders | A type whose limits cannot be compared is used in an external input. |
| `external/type-widened` | safe | minor | nobody | A type that allows more is used in an external input. |
| `field/value-may-not-fit` | **undecided** | major | stored-events, callers, readers, reactions | A new field gets a value that its type may refuse, or that may not exist. Then what worked until now stops. |
| `head/invalid` | **undecided** | no version settles it | stored-events, consumers, callers, readers, roles, instances | The new version is not a valid model, so the comparison is missing or incomplete. |
| `invariant/added` | **breaking** | major | instances, callers | An invariant is new. An existing instance may break it already. |
| `invariant/loosened` | safe | minor | nobody | An invariant allows everything it did, and more. |
| `invariant/removed` | safe | minor | nobody | An invariant is gone, so more is allowed. |
| `invariant/tightened` | **breaking** | major | instances, callers | An invariant allows less. An existing instance may break it already. |
| `invariant/unclear` | **undecided** | major | instances, callers | An invariant changed, and it cannot be shown that it only got looser. |
| `language/major-changed` | **undecided** | major | stored-events, consumers, callers, readers, roles, instances | The file names another major version of the language, which may mean something else. |
| `language/minor-changed` | safe | patch | nobody | The file names another minor version of the language, which means the same. |
| `lifecycle/added` | **breaking** | major | instances, callers | An aggregate has a lifecycle it did not have. |
| `lifecycle/field-changed` | **breaking** | major | instances | Another field holds the state of the lifecycle. |
| `lifecycle/initial-changed` | **breaking** | major | instances | New instances start elsewhere, and replaying a stored creating event gives another state. |
| `lifecycle/removed` | **breaking** | major | instances, callers | An aggregate no longer has a lifecycle. |
| `lifecycle/terminal-added` | **breaking** | major | instances, callers | A state can no longer be left. |
| `lifecycle/terminal-removed` | **undecided** | major | consumers, readers | A state that was final can be left. Someone may rely on it being final. |
| `old-case/not-comparable` | **undecided** | major | stored-events, consumers, callers, readers, roles, instances | Old cases cannot be run against the new rules, so nothing is known about their outcome. |
| `old-case/now-accepted` | safe | minor | nobody | A command that an old case shows refused is now accepted, or its issuer is now permitted. |
| `old-case/outcome-changed` | **breaking** | major | stored-events, consumers, callers, readers, roles, instances, reactions, senders | An old case has another outcome under the new rules. |
| `order/changed` | safe | patch | nobody | Only the order of entries changed, where order has no meaning. |
| `policy/added` | safe | minor | nobody | A policy is new. It issues commands nobody issued before; it breaks nobody. |
| `policy/condition-changed` | **undecided** | major | reactions | The policy acts under another condition. |
| `policy/lookup-changed` | **undecided** | major | reactions | The policy looks up another row. |
| `policy/removed` | **breaking** | major | reactions | A policy is gone, so its command is no longer issued. |
| `policy/rewired` | **breaking** | major | reactions | The policy reacts to another event or issues another command. |
| `policy/value-added` | safe | minor | nobody | The policy gives a value to a command field that is new. |
| `policy/value-changed` | **undecided** | major | reactions | The policy gives a command field another value. |
| `query/added` | safe | minor | nobody | A query is new. |
| `query/field-now-optional` | safe | minor | nobody | A required field became optional in the parameters of a query. |
| `query/field-now-required` | **breaking** | major | readers | An optional field became required in the parameters of a query. |
| `query/field-removed` | **breaking** | major | readers | A field is gone from the parameters of a query. |
| `query/field-type-changed` | **breaking** | major | readers | A field has another type in the parameters of a query. |
| `query/filter-changed` | **undecided** | major | readers | The query selects rows by another rule. |
| `query/list-field-added` | safe | minor | nobody | A list field is new in the parameters of a query. |
| `query/optional-field-added` | safe | minor | nobody | An optional field is new in the parameters of a query. |
| `query/read-model-changed` | **breaking** | major | readers | The query reads another read model. |
| `query/removed` | **breaking** | major | readers | A query is gone. |
| `query/required-field-added` | **breaking** | major | readers | A required field is new in the parameters of a query. |
| `query/type-narrowed` | **breaking** | major | readers | A type that allows less is used in the parameters of a query. |
| `query/type-unclear` | **undecided** | major | readers | A type whose limits cannot be compared is used in the parameters of a query. |
| `query/type-widened` | safe | minor | nobody | A type that allows more is used in the parameters of a query. |
| `read-model/added` | safe | minor | nobody | A read model is new. |
| `read-model/field-now-optional` | **breaking** | major | readers | A required field became optional in a read model. |
| `read-model/field-now-required` | safe | minor | nobody | An optional field became required in a read model. |
| `read-model/field-removed` | **breaking** | major | readers | A field is gone from a read model. |
| `read-model/field-type-changed` | **breaking** | major | readers | A field has another type in a read model. |
| `read-model/key-changed` | **breaking** | major | readers | Another field is the key of the rows. |
| `read-model/list-field-added` | safe | minor | nobody | A list field is new in a read model. |
| `read-model/optional-field-added` | safe | minor | nobody | An optional field is new in a read model. |
| `read-model/projection-added` | **undecided** | major | readers | The read model follows one more existing event, so rows differ from before. |
| `read-model/projection-changed` | **undecided** | major | readers | An event changes the rows differently. |
| `read-model/projection-for-new-event` | safe | minor | nobody | The read model also follows an event type that is new. |
| `read-model/projection-removed` | **undecided** | major | readers | The read model no longer follows an event, so rows differ from before. |
| `read-model/projection-value-added` | safe | minor | nobody | A projection gives a value to a field that is new. |
| `read-model/projection-value-changed` | **undecided** | major | readers | A projection gives a field another value. |
| `read-model/removed` | **breaking** | major | readers | A read model is gone. |
| `read-model/required-field-added` | safe | minor | nobody | A required field is new in a read model. |
| `read-model/type-narrowed` | **undecided** | major | readers | A type that allows less is used in a read model. |
| `read-model/type-unclear` | **undecided** | major | readers | A type whose limits cannot be compared is used in a read model. |
| `read-model/type-widened` | **breaking** | major | readers | A type that allows more is used in a read model. |
| `role/added` | safe | minor | nobody | A role is new. |
| `role/removed` | **breaking** | major | roles | A role is gone. |
| `rule/rewritten` | safe | patch | nobody | A rule or a limit is written or named differently and means the same. |
| `slice/changed` | safe | patch | nobody | Slices or cases changed. Cases are examples; the old ones are run against the new rules separately. |
| `state/field-now-optional` | safe | minor | nobody | A required field became optional in the state of an aggregate. |
| `state/field-now-required` | **breaking** | major | instances | An optional field became required in the state of an aggregate. |
| `state/field-removed` | **breaking** | major | instances | A field is gone from the state of an aggregate. |
| `state/field-type-changed` | **breaking** | major | instances | A field has another type in the state of an aggregate. |
| `state/list-field-added` | safe | minor | nobody | A list field is new in the state of an aggregate. |
| `state/optional-field-added` | safe | minor | nobody | An optional field is new in the state of an aggregate. |
| `state/required-field-added` | **breaking** | major | instances | A required field is new in the state of an aggregate. |
| `state/type-narrowed` | **breaking** | major | instances | A type that allows less is used in the state of an aggregate. |
| `state/type-unclear` | **undecided** | major | instances | A type whose limits cannot be compared is used in the state of an aggregate. |
| `state/type-widened` | safe | minor | nobody | A type that allows more is used in the state of an aggregate. |
| `transition/added` | safe | minor | nobody | A transition is new, so more is allowed. |
| `transition/guard-loosened` | safe | minor | nobody | A guard allows everything it did, and more. |
| `transition/guard-tightened` | **breaking** | major | instances, callers | A guard allows less. A stored event may not replay. |
| `transition/guard-unclear` | **undecided** | major | instances, callers | A guard changed, and it cannot be shown that it only got looser. |
| `transition/may-overlap` | **undecided** | major | instances, callers | Two transitions for one event may now both hold, or a new guard beside an old one may have no value. Then the event fails. |
| `transition/removed` | **breaking** | major | instances, callers | A transition is gone. Instances in its state lose that way out, and a stored event may not replay. |
| `translation/added` | safe | minor | nobody | A translation is new. It issues commands nobody issued before; it breaks nobody. |
| `translation/removed` | **breaking** | major | senders, reactions | A translation is gone, so its command is no longer issued. |
| `translation/rewired` | **breaking** | major | senders, reactions | The translation takes another input or issues another command. |
| `translation/value-added` | safe | minor | nobody | The translation gives a value to a command field that is new. |
| `translation/value-changed` | **undecided** | major | senders, reactions | The translation gives a command field another value. |
| `type/added` | safe | minor | nobody | A type is new. |
| `type/removed` | **breaking** | major | consumers, callers, readers | A type that fields use is gone. |
| `type/unused-changed` | safe | minor | nobody | A type changed that no field uses in both versions. |
| `type/unused-removed` | safe | minor | nobody | A type that no field uses is gone. |

## Versions of the rules

Rule ids are part of the contract, like the validator's, and an id is never reused. Making a safe change breaking is itself a
breaking change for the repos that run the check in blocking mode. The script is released with the
language ([standards versioning](standards-versioning.md)).
