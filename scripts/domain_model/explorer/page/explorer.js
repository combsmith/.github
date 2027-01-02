// The explorer's page. It holds the session and draws it; every answer about the model comes from the server's engine.
// Text from the model is only ever put into text nodes, never into markup.
"use strict";

const SVG = "http://www.w3.org/2000/svg";
const MOST_STATES = 12; // past this, the lines of a state diagram are hard to follow and a list is shown instead
const MARK = { accepted: "✓", refused: "✕", broken: "!" };

const state = {
  tab: "try", model: null, rules: [], version: "", path: "", problems: [],
  who: null, identified: {}, start: null, steps: [], at: 0, tries: [], focus: null,
  answer: null, chosen: null, example: "0", form: {}, wrong: [], save: null, asking: false,
  edits: [], rule: null, search: "", compared: null, error: "",
};
let token = "";
let last = Promise.resolve();

// Building the page.

function put(node, name, value) {
  if (name === "on") for (const [event, run] of Object.entries(value)) node.addEventListener(event, run);
  else if (name === "value") node.value = value;
  else if (value === true) node.setAttribute(name, "");
  else if (value !== false && value !== null && value !== undefined) node.setAttribute(name, String(value));
}

function fill(node, parts) {
  for (const part of parts.flat(Infinity)) {
    if (part === null || part === undefined || part === false || part === "") continue;
    node.append(part instanceof Node ? part : document.createTextNode(String(part)));
  }
  return node;
}

function el(name, attributes, ...parts) {
  const node = document.createElement(name);
  const { value, ...rest } = attributes || {};
  for (const [key, item] of Object.entries(rest)) put(node, key, item);
  fill(node, parts);
  if (value !== undefined) node.value = value; // after the options of a select exist
  return node;
}

function draw(name, attributes, ...parts) {
  const node = document.createElementNS(SVG, name);
  for (const [key, item] of Object.entries(attributes || {})) put(node, key, item);
  return fill(node, parts);
}

function button(label, run, attributes) {
  return el("button", { type: "button", class: "button", on: { click: run }, ...attributes }, label);
}

function select(options, value, run, attributes) {
  return el("select", { ...attributes, value, on: { change: (event) => run(event.target.value) } },
    options.map((option) => el("option", { value: option.value }, option.label)));
}

function plural(count, one, many) {
  return `${count} ${count === 1 ? one : many || one + "s"}`;
}

function say(text) {
  document.getElementById("said").textContent = text;
}

// Asking the server.

async function ask(call, request) {
  const response = await fetch("/api/" + call, {
    method: "POST", headers: { "Content-Type": "application/json", "X-Explorer-Token": token }, body: JSON.stringify(request || {}),
  });
  const answer = await response.json();
  if (!response.ok) throw new Error(answer.error);
  return answer;
}

// Runs a task that talks to the server, and shows what went wrong if it fails. Tasks run one after the other, in the
// order the person asked for them, so that a slow answer never undoes a later choice. A fault of the page itself is
// reported to the browser's console and does not hold up the next task.
function attempt(task) {
  last = last.then(() => run(task)).catch(reportError);
}

async function run(task) {
  state.error = "";
  try {
    await task();
  } catch (error) {
    state.error = error instanceof TypeError ? "The explorer does not answer. Is it still running in the terminal?" : error.message;
    say(state.error);
  }
  render();
}

function session(steps) {
  return { start: state.start, steps: steps || state.steps.slice(0, state.at), who: state.who, focus: state.focus, edits: state.edits };
}

async function play() {
  const answer = await ask("play", session());
  state.answer = answer;
  if (!answer.playable) return;
  state.identified = answer.identified;
  const things = answer.now.things;
  const held = state.focus && things.some((thing) => same(thing, state.focus));
  if (!held) state.focus = things.length ? key(things[things.length - 1]) : null;
}

const capital = (text) => text.slice(0, 1).toUpperCase() + text.slice(1);
const key = (thing) => ({ aggregate: thing.aggregate, id: thing.id });
const same = (one, other) => one.aggregate === other.aggregate && one.id === other.id;

async function readModel() {
  const told = await ask("model");
  Object.assign(state, { model: told.model, rules: told.rules, version: told.version, path: told.path, problems: told.problems });
  if (state.save && state.save.draft && !state.save.done) state.save.draft = null; // a preview belongs to the model version it was checked on
  if (state.model) state.identified = state.model.identified; // until a play says which the changed rules ask for
  if (state.model && !state.who) state.who = firstWho();
  if (state.model) await play();
}

function firstWho() {
  const role = state.model.roles[0];
  return role ? withIdentity({ role: role.name }) : { anyone: true };
}

function withIdentity(who) {
  const known = state.identified[who.role];
  return known ? { role: who.role, id: known[0] || "" } : who;
}

const command = (name) => state.model.commands.find((entry) => entry.name === name);

// Doing things.

function choose(name) {
  state.chosen = state.chosen === name ? null : name;
  state.wrong = [];
  state.form = {};
  state.example = "0";
  if (state.chosen) prepare(command(name).examples[0]);
  render();
}

// Fills the form with what a case fills in, for the instance that is being looked at.
function prepare(example) {
  const entry = command(state.chosen);
  const data = example ? structuredClone(example.data) : {};
  const identity = state.model.aggregates.find((aggregate) => aggregate.name === entry.aggregate).identity;
  const action = state.answer.actions.find((item) => item.name === entry.name);
  if (action.target !== null) data[identity] = action.target;
  else if (entry.new) data[identity] = unused(entry.aggregate, data[identity] || "");
  state.form = data;
}

function unused(aggregate, name) {
  const taken = new Set(state.answer.now.things.filter((thing) => thing.aggregate === aggregate).map((thing) => thing.id));
  let found = name;
  for (let number = 2; taken.has(found); number += 1) found = name.replace(/-\d{1,9}$/, "") + "-" + number;
  return found;
}

async function issue(name, who, data) {
  const step = { command: name, who, data };
  const formAtSend = structuredClone(state.form);
  const steps = [...state.steps.slice(0, state.at), step];
  const answer = await ask("play", { ...session(steps), focus: null });
  if (!answer.playable) throw new Error(answer.problems.map((problem) => problem.message).join(". ") || "The rules do not allow this start.");
  const turn = answer.turns[answer.turns.length - 1];
  if (turn.result === "incomplete") {
    state.wrong = turn.problems;
    // Edits made while the command was pending stay; the submitted values are only put back when nothing was typed since.
    if (JSON.stringify(state.form) === JSON.stringify(formAtSend)) state.form = data;
    say(turn.headline + ". " + turn.problems.map((problem) => `${problem.label}: ${problem.message}`).join(". "));
    return;
  }
  if (state.at < state.steps.length) state.tries.push({ start: state.start, steps: state.steps });
  Object.assign(state, { steps, at: steps.length, chosen: null, wrong: [], form: {}, save: null, focus: { aggregate: turn.aggregate, id: turn.instance } });
  await play();
  say(`${turn.headline}. ${turn.why}`);
  later(() => document.getElementById("happened").focus({ preventScroll: matchMedia("(min-width: 701px)").matches }));
}

async function goTo(at) {
  at = Math.max(0, Math.min(at, state.steps.length));
  Object.assign(state, { at, chosen: null, wrong: [], save: null });
  await play();
  say(at ? `After step ${at}` : "At the start");
}

async function startFrom(value) {
  if (state.steps.length) state.tries.push({ start: state.start, steps: state.steps });
  Object.assign(state, { start: null, steps: [], at: 0, focus: null, chosen: null, wrong: [], save: null });
  const [slice, name] = value.split("/");
  if (name) state.start = { slice, case: name };
  await play();
  const about = state.model.slices.find((entry) => entry.name === slice);
  if (!name || about.type !== "state-change" || !state.answer.playable) return;
  // A case of a command: make ready to do what the case does.
  const example = command(about.about).examples.find((entry) => entry.slice === slice && entry.case === name);
  state.who = { ...example.who };
  const identity = state.model.aggregates.find((aggregate) => aggregate.name === command(about.about).aggregate).identity;
  const thing = state.answer.now.things.find((item) => item.id === example.data[identity]);
  if (thing) state.focus = key(thing);
  await play();
  state.chosen = about.about;
  state.form = structuredClone(example.data);
  state.example = String(command(about.about).examples.indexOf(example));
}

// Work done after the page is drawn.
const waiting = [];
function later(run) {
  waiting.push(run);
}

// Drawing. The page is drawn anew each time; the focus goes back to where it was.

function render() {
  const active = document.activeElement && document.activeElement.id;
  const top = document.getElementById("top");
  const main = document.getElementById("main");
  top.replaceChildren(...header());
  const pages = { model: modelPage, try: tryPage, what: whatPage };
  main.replaceChildren(...(state.model ? pages[state.tab]() : problemPage()));
  if (active && document.getElementById(active)) document.getElementById(active).focus({ preventScroll: true });
  for (const run of waiting.splice(0)) run();
}

function header() {
  const tabs = [["model", "The model"], ["try", "Try it"], ["what", "What if"]];
  const parts = [el("div", { class: "bar" },
    el("h1", {}, state.model ? state.model.label : "Model explorer", el("span", {}, state.path)),
    state.model && el("nav", { class: "tabs", "aria-label": "Views" }, tabs.map(([name, label]) =>
      el("button", { type: "button", id: "tab-" + name, "aria-current": state.tab === name && "page", on: { click: () => show(name) } }, label))))];
  if (state.error) parts.push(el("p", { class: "notice fault", id: "fault", role: "alert" }, el("strong", {}, "That did not work. "), state.error));
  if (state.model && state.problems.length) {
    parts.push(el("details", { class: "notice fault" }, el("summary", {}, `The validator finds ${plural(state.problems.length, "problem")} in this model`),
      problemList(state.problems)));
  }
  if (state.edits.length) {
    parts.push(el("div", { class: "notice row" }, el("span", {}, el("strong", {}, "You are trying a change. "),
      `${plural(state.edits.length, "edit")} to the rules, only on this page. The model's files are as they were.`),
      state.tab !== "what" && button("Compare before and after", () => show("what"), { id: "to-compare" }),
      button("Discard the change", () => attempt(async () => { state.asking = false; state.edits = []; await refresh(); }), { id: "discard" })));
  }
  return parts;
}

function show(tab) {
  state.tab = tab;
  attempt(async () => { if (tab === "what") await compare(); });
  window.scrollTo(0, 0);
}

async function refresh() {
  await play();
  await compare();
}

function problemList(problems) {
  return el("ul", { class: "rules" }, problems.map((problem) => el("li", {}, problem.message,
    problem.file && el("span", { class: "quiet small" }, ` ${problem.file}, line ${problem.line} (${problem.rule})`))));
}

function problemPage() {
  if (!state.problems.length) return [el("p", { class: "wait" }, state.error ? "There is nothing to show." : "Reading the model…")];
  return [el("div", { class: "book" }, el("section", { class: "sheet stack" }, el("h2", {}, "This model cannot be tried yet"),
    el("p", {}, "The validator found problems in how it is written. Put these right in the files, then reload this page."), problemList(state.problems)))];
}

// Try it.

function tryPage() {
  const answer = state.answer;
  if (!answer) return [el("p", { class: "wait" }, "Reading the model…")];
  const parts = [sentence()];
  if (!answer.playable) {
    return [...parts, el("div", { class: "book" }, el("section", { class: "sheet stack" }, el("h2", {}, "This cannot be played"),
      el("p", {}, state.edits.length ? "With the change you are trying, the rules do not allow this start, or cannot be read."
        : "The rules do not allow this start."), problemList(answer.problems)))];
  }
  return [...parts, track(), el("div", { class: "desk" }, stands(), can(), happened())];
}

function sentence() {
  const who = state.who;
  const roles = [...state.model.roles.map((role) => ({ value: "role " + role.name, label: role.label })),
    { value: "automation", label: "An automation" }, { value: "anyone", label: "Someone with no role" }];
  const value = who.role ? "role " + who.role : who.automation ? "automation" : "anyone";
  const starts = state.model.slices.map((slice) => ({ slice, cases: slice.cases.filter((entry) => entry.history) })).filter((entry) => entry.cases.length);
  const known = who.role && state.identified[who.role];
  const change = (next) => attempt(async () => { state.who = next; await play(); });
  return el("div", { class: "sentence" },
    el("label", { for: "who" }, "Acting as"),
    select(roles, value, (picked) => change(picked.startsWith("role ") ? withIdentity({ role: picked.slice(5) }) : { [picked]: true }), { id: "who" }),
    known && [el("label", { for: "who-id" }, "whose identity is"),
      el("input", { id: "who-id", size: 14, value: who.id || "", list: "who-ids", on: { change: (event) => change({ role: who.role, id: event.target.value }) } }),
      el("datalist", { id: "who-ids" }, known.map((identity) => el("option", { value: identity })))],
    el("label", { for: "start" }, "starting from"),
    el("select", { id: "start", value: state.start ? `${state.start.slice}/${state.start.case}` : "", on: { change: (event) => attempt(() => startFrom(event.target.value)) } },
      el("option", { value: "" }, "Nothing: no history yet"),
      starts.map(({ slice, cases }) => el("optgroup", { label: slice.label },
        cases.map((entry) => el("option", { value: `${slice.name}/${entry.name}` }, entry.label))))));
}

function track() {
  const results = state.answer.turns.map((turn) => turn.result);
  const steps = [{ label: "Start", result: "" }, ...state.steps.map((step, index) => ({ label: command(step.command).label, result: results[index] || "later" }))];
  return el("nav", { class: "track row", "aria-label": "What was done so far" },
    el("ol", {}, steps.map((step, index) => el("li", {},
      el("button", {
        type: "button", id: "step-" + index, class: "step " + step.result, "aria-current": index === state.at && "step",
        on: { click: () => attempt(() => goTo(index)) },
      }, step.result === "later" && el("span", { class: "unseen" }, "later: "), MARK[step.result] && [el("span", { class: "mark", "aria-hidden": "true" }, MARK[step.result]), el("span", { class: "unseen" }, step.result + ": ")], step.label)))),
    button("Step back", () => attempt(() => goTo(state.at - 1)), { id: "back", disabled: state.at === 0 }),
    state.at < state.steps.length && el("span", { class: "quiet small" }, "Do something else from here and the later steps are kept as an earlier try."),
    state.tries.length > 0 && select([{ value: "", label: `Earlier tries (${state.tries.length})` }, ...state.tries.map((entry, index) =>
      ({ value: index, label: `${index + 1}: ${entry.steps.map((step) => command(step.command).label).join(", ")}` }))], "",
      (picked) => attempt(() => resume(Number(picked))), { id: "tries", "aria-label": "Go back to an earlier try" }));
}

async function resume(index) {
  const [found] = state.tries.splice(index, 1);
  if (state.steps.length) state.tries.push({ start: state.start, steps: state.steps });
  Object.assign(state, { start: found.start, steps: found.steps, focus: null });
  await goTo(found.steps.length);
}

function stands() {
  const things = state.answer.now.things;
  const thing = things.find((item) => state.focus && same(item, state.focus));
  const sheet = el("section", { class: "sheet stands", "aria-label": "Where things stand" }, el("h2", {}, "Where things stand"));
  if (!thing) return fill(sheet, [el("p", { class: "empty" }, "Nothing exists yet. Do something that makes a new thing, or start from the history of a case.")]);
  const turn = state.answer.turns[state.at - 1];
  const changed = new Map(turn && turn.aggregate === thing.aggregate && turn.instance === thing.id ? turn.changes.map((change) => [change.label, change]) : []);
  const aggregate = state.model.aggregates.find((entry) => entry.name === thing.aggregate);
  return fill(sheet, [
    el("div", { class: "pick", role: "group", "aria-label": "Look at" }, things.map((item) => el("button", {
      type: "button", id: `thing-${item.aggregate}-${item.id}`, "aria-pressed": String(item === thing),
      on: { click: () => attempt(async () => { state.focus = key(item); state.chosen = null; await play(); }) },
    }, `${item.label}: ${item.id}`))),
    thing.state && el("p", {}, "It is ", el("strong", {}, thing.state_label), "."),
    aggregate.lifecycle && machine(aggregate, thing.state),
    el("dl", { class: "facts" }, thing.fields.map((field) => [el("dt", {}, field.label),
      el("dd", { class: changed.has(field.label) && "new" }, field.value, changed.has(field.label) && el("span", { class: "unseen" }, " (just changed)"))])),
  ]);
}

function can() {
  const actions = state.answer.actions;
  const groups = [["yes", "Can do now"], ["depends", "Depends on what is filled in"], ["no", "Not now, and why"]];
  const role = state.model.roles.find((entry) => entry.name === state.who.role);
  return el("section", { class: "sheet", "aria-label": "What can be done" },
    el("h2", {}, "What ", role ? role.one : state.who.automation ? "an automation" : "someone with no role", " can do"),
    role && role.description && el("p", { class: "quiet small" }, role.description),
    groups.map(([verdict, label]) => {
      const found = actions.filter((action) => action.verdict === verdict);
      return found.length > 0 && el("div", { class: "group " + verdict }, el("h3", {}, label), el("ul", {}, found.map(actionItem)));
    }));
}

function actionItem(action) {
  const chosen = state.chosen === action.name;
  const on = action.new ? `Makes a new ${action.aggregate.toLowerCase()}` : action.target ? `Acts on ${action.target}` : `Acts on a ${action.aggregate.toLowerCase()}`;
  return el("li", { class: "act" + (chosen ? " chosen" : "") },
    el("button", { type: "button", id: "act-" + action.name, "data-verdict": action.verdict, "aria-expanded": String(chosen), on: { click: () => choose(action.name) } },
      el("strong", {}, action.label),
      el("span", {}, action.verdict === "no" ? action.why : action.quiet ? on + ". It would change nothing now" : on)),
    chosen && el("div", { class: "stack" },
      action.description && el("p", { class: "small" }, action.description),
      action.rule && ruleCard(action.rule),
      action.depends.length > 0 && el("div", { class: "small" }, el("h4", {}, "It is accepted only if"), el("ul", { class: "rules" }, action.depends.map((text) => el("li", {}, text)))),
      commandForm(action)));
}

function ruleCard(rule) {
  return el("div", { class: "rule tight" }, el("h4", {}, rule.title), el("p", { class: "says" }, rule.text + "."),
    rule.only && el("p", { class: "small quiet" }, rule.only), rule.description && el("p", { class: "small quiet" }, rule.description),
    state.rules.some((entry) => entry.id === rule.id) &&
      button("What if this rule were different?", () => { state.rule = rule.id; show("what"); }, { class: "link", id: "what-if" }));
}

function commandForm(action) {
  const entry = command(action.name);
  const inputs = entry.fields.map((field) => fieldInput(field, state.form[field.name], ["f", field.name], state.wrong.find((item) => item.field === field.name)));
  const read = () => Object.fromEntries(entry.fields.map((field, index) => [field.name, inputs[index].read()]));
  const keep = () => { state.form = read(); }; // what was typed is still there when the page is drawn anew
  const other = state.wrong.filter((item) => !item.field);
  const submit = (event) => {
    event.preventDefault();
    const data = read();
    attempt(() => issue(entry.name, state.who, data));
  };
  return el("form", { class: "form", novalidate: true, on: { submit } },
    entry.examples.length > 0 && el("div", { class: "field" }, el("label", { for: "example" }, "Filled in like the case"),
      select([...entry.examples.map((example, index) => ({ value: index, label: example.label })), { value: "blank", label: "Nothing: start with empty fields" }],
        state.example,
        (picked) => { state.example = picked; if (picked === "blank") state.form = {}; else prepare(entry.examples[Number(picked)]); state.wrong = []; render(); }, { id: "example" })),
    el("div", { class: "form", on: { input: keep, click: keep } }, inputs.map((input) => input.node)),
    other.map((item) => el("p", { class: "field" }, el("span", { class: "wrong" }, `${item.label}: ${item.message}`))),
    el("div", { class: "row" }, el("button", { type: "submit", class: "button main", id: "issue" }, action.verdict === "no" ? `${entry.label} anyway` : entry.label),
      action.verdict === "no" && el("span", { class: "small quiet" }, "It will be refused. Try it to see how.")));
}

// One input for a field, and a way to read it. A record has an input for each part, a list one for each item.
function fieldInput(field, value, path, wrong) {
  const id = path.join("-");
  const note = id + "-note";
  const notes = [el("span", { class: "hint", id: note }, field.hint), wrong && el("span", { class: "wrong", id: note + "-wrong" }, wrong.message)];
  if (field.list) return listInput(field, Array.isArray(value) ? value : [], path, notes);
  if (field.type === "record") {
    const given = value && typeof value === "object" ? value : {};
    const inner = field.fields.map((part) => fieldInput(part, given[part.name], [...path, part.name]));
    const read = () => {
      const data = Object.fromEntries(field.fields.map((part, index) => [part.name, inner[index].read()]));
      const empty = (item) => item === "" || (Array.isArray(item) && item.every(empty)) || (item !== null && typeof item === "object" && !Array.isArray(item) && Object.values(item).every(empty));
      const blank = Object.values(data).every(empty);
      return field.optional && blank ? "" : data;
    };
    return { node: el("fieldset", { class: "field" }, el("legend", {}, field.label), notes, el("div", { class: "nest" }, inner.map((part) => part.node))), read };
  }
  const attributes = { id, "aria-describedby": note + (wrong ? ` ${note}-wrong` : ""), "aria-invalid": wrong && "true", value: value === undefined ? "" : String(value) };
  const options = field.type === "bool" ? [{ value: "true", label: "yes" }, { value: "false", label: "no" }] : field.options;
  const input = field.type === "bool" || field.type === "enum"
    ? el("select", attributes, el("option", { value: "" }, "Choose"), options.map((option) => el("option", { value: option.value }, option.label)))
    : el("input", { ...attributes, type: field.type === "date" ? "date" : "text", inputmode: field.type === "int" ? "numeric" : field.type === "decimal" && "decimal",
      placeholder: field.type === "instant" && "2026-01-31T09:00:00Z", autocomplete: "off", spellcheck: "false" });
  return { node: el("div", { class: "field" }, el("label", { for: id }, field.label), input, notes), read: () => input.value };
}

function listInput(field, values, path, notes) {
  const one = { ...field, list: false, optional: false, hint: "" };
  const items = [];
  const nest = el("div", { class: "nest" });
  const add = (value) => {
    const item = fieldInput({ ...one, label: `${field.label} ${items.length + 1}` }, value, [...path, items.length]);
    const entry = { ...item, gone: false };
    const box = el("div", {}, item.node, button("Remove", () => { entry.gone = true; box.remove(); }, { class: "link" }));
    items.push(entry);
    nest.append(box);
  };
  values.forEach(add);
  return {
    node: el("fieldset", { class: "field" }, el("legend", {}, field.label), notes, nest, button("Add one", () => add(undefined))),
    read: () => items.filter((item) => !item.gone).map((item) => item.read()),
  };
}

function happened() {
  const { turns, now, reactions } = state.answer;
  const turn = turns[state.at - 1];
  const sheet = el("section", { class: "sheet happened", "aria-label": "What just happened" }, el("h2", { id: "happened", tabindex: "-1" }, "What just happened"));
  if (turn) {
    fill(sheet, [el("section", { class: "stack" },
      el("div", { class: "verdict tight " + turn.result, id: "verdict" },
        el("p", { class: "quiet" }, `${turn.who}: ${turn.label.toLowerCase()}${turn.instance ? ", " + turn.instance : ""}`),
        el("h3", {}, turn.headline), turn.why && el("p", {}, turn.why)),
      // A step can stop fitting when a limit is changed after it was sent.
      turn.problems.length > 0 && el("ul", { class: "rules", id: "problems" }, turn.problems.map((problem) => el("li", {}, `${problem.label}: ${problem.message}`))),
      turn.rule && ruleCard(turn.rule),
      turn.facts.length > 0 && el("div", {}, el("h4", {}, "What the rule looked at"),
        el("dl", { class: "facts" }, turn.facts.map((fact) => [el("dt", {}, fact.label), el("dd", {}, fact.value)]))),
      turn.changes.length > 0 && el("div", { id: "changes" }, el("h4", {}, "What changed"), turn.changes.map((change) => el("div", { class: "change" }, el("span", {}, change.label),
        el("span", {}, change.before && [el("span", { class: "unseen" }, "from "), el("del", {}, change.before), " → "], el("ins", {}, change.after))))),
      ["refused", "incomplete"].includes(turn.result) && el("p", { class: "quiet" }, "Nothing changed."),
      turn.sent && el("details", {}, el("summary", {}, "What was sent"), el("dl", { class: "facts" }, turn.sent.map((fact) => [el("dt", {}, fact.label), el("dd", {}, fact.value)]))))]);
  } else {
    fill(sheet, [el("p", { class: "empty" }, now.events.length ? `Nothing yet. This start has ${plural(now.events.length, "event")} behind it. Choose something to do.`
      : "Nothing yet. Choose something to do.")]);
  }
  return fill(sheet, [reactions.length > 0 && reactionPart(reactions), listsPart(now), historyPart(now, turn), turn && savePart(turn)]);
}

function reactionPart(reactions) {
  return el("section", {}, el("h3", {}, "What this sets off"), reactions.map((reaction, index) => el("div", { class: "record tight" },
    el("strong", {}, reaction.label), reaction.description && el("p", { class: "small quiet" }, reaction.description),
    reaction.command ? [el("p", {}, `It would ask for: ${reaction.command.label.toLowerCase()} (${reaction.command.sent.map((fact) => `${fact.label.toLowerCase()} ${fact.value}`).join(", ")})`),
      button(`Let it: ${reaction.command.label.toLowerCase()}`, () => attempt(() => issue(reaction.command.name, { automation: true }, reaction.command.data)), { id: "react-" + index })]
      : el("p", {}, reaction.why))));
}

function listsPart(now) {
  return now.lists.length > 0 && el("section", {}, el("h3", {}, "What people see"), now.lists.map((list) => el("details", { open: list.rows.length > 0 || Boolean(list.problem) },
    el("summary", {}, `${list.label}: ${list.problem ? "broken" : plural(list.rows.length, "row")}`),
    list.description && el("p", { class: "small quiet" }, list.description),
    list.problem && el("p", { class: "tone-broken" }, `The rules for this list break here: ${list.problem}`),
    list.rows.length > 0 && el("div", { class: list.columns.length > 3 ? "scroll many" : "scroll", tabindex: "0", role: "region", "aria-label": list.label }, el("table", {},
      el("thead", {}, el("tr", {}, list.columns.map((column) => el("th", { scope: "col" }, column)))),
      el("tbody", {}, list.rows.map((row) => el("tr", {}, row.map((cell, index) => el("td", { "data-label": list.columns[index] }, cell))))))))));
}

function historyPart(now, turn) {
  const fresh = turn ? turn.events.length : 0;
  return now.events.length > 0 && el("section", {}, el("details", { open: fresh > 0 }, el("summary", {}, `Everything recorded: ${plural(now.events.length, "event")}`),
    el("ol", {}, now.events.map((event, index) => el("li", { class: "record" }, el("strong", {}, `${index + 1}. ${event.label}`),
      index >= now.events.length - fresh && el("span", { class: "tone-accepted small" }, " just now"),
      el("p", { class: "small quiet" }, event.fields.map((field) => `${field.label.toLowerCase()} ${field.value}`).join(", ")))))));
}

// Saving the session as a case.

function savePart(turn) {
  if (["broken", "incomplete"].includes(turn.result)) return null;
  const save = state.save;
  // A preview was checked against one set of rule edits; it is dropped when they change.
  if (save && save.draft && !save.done && save.checked && JSON.stringify(save.checked.edits) !== JSON.stringify(state.edits)) {
    save.draft = null;
    save.checked = null;
  }
  if (!save) {
    return el("section", {}, button("Save this as a case", () => { state.save = { name: "", description: "", draft: null }; render(); document.getElementById("case-name").focus(); }, { id: "save" }));
  }
  const request = () => ({ start: state.start, steps: state.steps.slice(0, state.at), edits: state.edits, name: save.name, description: save.description, version: state.version });
  // What is saved is what was shown, so another name or note has to be checked again.
  const edit = (part) => (event) => {
    save[part] = event.target.value;
    save.draft = null;
    document.getElementById("draft")?.remove();
  };
  const check = (event) => {
    event.preventDefault();
    attempt(async () => {
      const sent = request();
      const draft = await ask("draft_case", sent);
      if (JSON.stringify(sent) !== JSON.stringify(request())) return; // what was checked is no longer what is asked for
      save.draft = draft;
      save.checked = sent;
      say(save.draft.valid ? "The validator accepts this case" : "The validator does not accept this case");
    });
  };
  const write = () => attempt(async () => {
    const saved = await ask("save_case", save.checked || request());
    save.draft = saved;
    if (!saved.saved) return;
    state.save = { ...save, done: `Saved in ${saved.file} as ${saved.name}.` };
    await readModel();
    say(state.save.done);
  });
  return el("section", { class: "stack", "aria-label": "Save this as a case" }, el("h3", {}, "Save this as a case"),
    el("p", { class: "small quiet" }, "A case is an example the validator checks from then on: this history, this request, this outcome."),
    save.done ? [el("p", { id: "saved", class: "tone-accepted" }, save.done), button("Done", () => { state.save = null; render(); })]
      : [el("form", { class: "form", on: { submit: check } },
        el("div", { class: "field" }, el("label", { for: "case-name" }, "What does it show?"),
          el("input", { id: "case-name", value: save.name, placeholder: "a short sentence", on: { input: edit("name") } })),
        el("div", { class: "field" }, el("label", { for: "case-note" }, "Note (may be left empty)"),
          el("input", { id: "case-note", value: save.description, on: { input: edit("description") } })),
        el("div", { class: "row" }, el("button", { type: "submit", class: "button", id: "check-case" }, "Check it"), button("Cancel", () => { state.save = null; render(); }))),
      save.draft && el("div", { class: "stack", id: "draft" },
        el("p", { class: save.draft.valid ? "tone-accepted" : "tone-refused" }, save.draft.valid ? "The validator accepts the model with this case in it." : "Not saved. The validator does not accept the model with this case in it:"),
        !save.draft.valid && [problemList(save.draft.problems), save.draft.problems.some((problem) => problem.earlier) &&
          el("p", { class: "small" }, "Some of these problems were in the model before. They have to be put right first.")],
        el("pre", { class: "diff", tabindex: "0", "aria-label": "The case as YAML" }, save.draft.yaml),
        save.draft.valid && button(`Save to ${save.draft.file}`, write, { class: "button main", id: "write-case" }))]);
}

// A state diagram. Each state is a box with the events that leave it below; a line leads each event to the state it ends in.

function machine(aggregate, here) {
  const { states, transitions } = aggregate.lifecycle;
  const label = (name) => states.find((entry) => entry.name === name).label;
  const list = el("ul", { class: "rules small" }, transitions.map((way) =>
    el("li", {}, `${capital(label(way.from))}: ${way.label} leads to ${label(way.to)}${way.guard ? `. Only if: ${way.guard}` : ""}.`)));
  const inWords = el("details", { open: states.length > MOST_STATES }, el("summary", {}, "The same in words, with every “if”"), list);
  if (states.length > MOST_STATES) return inWords;
  const wide = (text, size) => text.length * size;
  const line = 21, boxHeight = 26, left = 1;
  const order = ordered(states, transitions);
  const rows = new Map();
  let y = 2;
  for (const entry of order) {
    const ways = transitions.filter((way) => way.from === entry.name);
    rows.set(entry.name, { entry, ways, y });
    y += boxHeight + ways.length * line + 16;
  }
  const text = (way) => way.label + (way.guard ? " (if…)" : "") + (way.to === way.from ? " ↺" : "");
  const edge = 26 + Math.max(0, ...transitions.map((way) => wide(text(way), 7.1)), ...states.map((entry) => wide(entry.label, 8.2) + 14));
  const targets = order.filter((entry) => transitions.some((way) => way.to === entry.name && way.from !== entry.name));
  // The state furthest from the events that lead to it gets the outermost line, so that lines cross less.
  const reach = (entry) => Math.max(...transitions.filter((way) => way.to === entry.name && way.from !== entry.name).map((way) => Math.abs(rows.get(way.from).y - rows.get(entry.name).y)));
  const lanes = new Map([...targets].sort((one, other) => reach(one) - reach(other)).map((entry, index) => [entry.name, edge + 12 + index * 16]));
  const width = edge + 20 + targets.length * 16;
  const ways = { rest: [], open: [] };
  const names = [];
  for (const { entry, ways: leaving, y: top } of rows.values()) {
    leaving.forEach((way, index) => {
      const open = way.from === here;
      const at = top + boxHeight + 15 + index * line;
      names.push(draw("text", { x: left + 18, y: at + 4, class: "event" + (open ? " open" : "") }, text(way), draw("title", {}, way.guard || way.label)));
      if (way.to === way.from) return;
      const lane = lanes.get(way.to), into = rows.get(way.to);
      const end = left + wide(into.entry.label, 8.2) + 24, middle = into.y + boxHeight / 2;
      const begin = left + 24 + wide(text(way), 7.1);
      const bend = middle > at ? 6 : -6;
      (open ? ways.open : ways.rest).push(
        draw("path", { class: "way" + (open ? " open" : ""), d: `M${begin} ${at}H${lane - 6}Q${lane} ${at} ${lane} ${at + bend}V${middle - bend}Q${lane} ${middle} ${lane - 6} ${middle}H${end + 6}` }),
        draw("path", { class: "tip" + (open ? " open" : ""), d: `M${end} ${middle}l9 -5v10z` }));
    });
    names.push(draw("g", { class: (entry.name === here ? "here " : "") + (entry.last ? "last" : "") },
      draw("rect", { class: "box", x: left + 1, y: top, rx: 6, width: wide(entry.label, 8.2) + 20, height: boxHeight }),
      draw("text", { class: "name", x: left + 11, y: top + 17.5 }, entry.label)));
  }
  return el("figure", {}, draw("svg", { class: "machine" + (here ? "" : " plain"), viewBox: `0 0 ${width} ${y}`, width, height: y, "aria-hidden": "true" }, ways.rest, ways.open, names), inWords);
}

// States in the order a reader meets them: the first one, then those it leads to. An ending comes after the states that lead to it.
function ordered(states, transitions) {
  const depth = new Map([[states.find((entry) => entry.first).name, 0]]);
  for (let round = 0; round < states.length; round += 1) {
    for (const way of transitions) {
      const next = depth.get(way.from) + 1;
      const known = depth.get(way.to);
      const ends = states.find((entry) => entry.name === way.to).last;
      if (!Number.isNaN(next) && (known === undefined || (ends && known < next))) depth.set(way.to, next);
    }
  }
  return [...states].sort((one, other) => one.last - other.last || depth.get(one.name) - depth.get(other.name));
}

// The model.

function modelPage() {
  const model = state.model;
  return [el("div", { class: "book" },
    el("p", { class: "lead" }, model.description || "This model has no description."),
    el("section", { class: "sheet" }, el("h2", {}, "Who takes part"), el("dl", { class: "facts" },
      model.roles.map((role) => [el("dt", {}, role.label), el("dd", {}, role.description || "No description")]),
      el("dt", {}, "An automation"), el("dd", {}, "The system itself, with no person behind it"))),
    model.aggregates.map(chapter),
    model.policies.length + model.translations.length > 0 && el("section", { class: "sheet" }, el("h2", {}, "What happens by itself"), el("div", { class: "cards" },
      model.policies.map((policy) => el("div", { class: "tight" }, el("h3", {}, policy.label), policy.description && el("p", { class: "quiet" }, policy.description),
        el("p", {}, `After ${policy.event_label.toLowerCase()}, it asks for: ${policy.issues_label.toLowerCase()}.`),
        policy.when && el("p", {}, `Only if: ${policy.when}.`), policy.reads && el("p", { class: "small quiet" }, `It looks in the list “${policy.reads}”.`))),
      model.translations.map((entry) => el("div", { class: "tight" }, el("h3", {}, entry.label), entry.description && el("p", { class: "quiet" }, entry.description),
        el("p", {}, `When a ${entry.source.toLowerCase()} comes in from outside, it asks for: ${entry.issues_label.toLowerCase()}.`),
        el("ul", { class: "rules small" }, entry.given.map((part) => el("li", {}, `${part.label}: ${part.text}`))))))),
    model.read_models.length > 0 && el("section", { class: "sheet" }, el("h2", {}, "Lists people look at"), el("div", { class: "cards" }, model.read_models.map((list) =>
      el("div", { class: "tight" }, el("h3", {}, list.label), list.description && el("p", { class: "quiet" }, list.description),
        el("p", { class: "small" }, "Shows: ", list.fields.map((field) => field.label.toLowerCase()).join(", ")),
        el("ul", { class: "rules small" }, list.projections.map((part) => el("li", {}, `${part.label}: ${part.does}`))),
        model.queries.filter((query) => query.read_model === list.label).map((query) => el("p", { class: "small" }, el("strong", {}, query.label), `: ${query.where}`)))))),
    model.values.length + model.enums.length > 0 && el("section", { class: "sheet" }, el("h2", {}, "Limits and fixed choices"), el("dl", { class: "facts" },
      model.values.map((value) => [el("dt", {}, value.label, value.description && el("span", { class: "small" }, ` ${value.description}`)),
        el("dd", {}, value.hint || value.fields.map((field) => field.label.toLowerCase()).join(", "), value.invariants.map((rule) => el("p", { class: "small" }, `${rule.text}.`)))]),
      model.enums.map((entry) => [el("dt", {}, entry.label, entry.description && el("span", { class: "small" }, ` ${entry.description}`)), el("dd", {}, entry.members.join(", "))]))))];
}

function chapter(aggregate) {
  const model = state.model;
  const own = model.commands.filter((entry) => entry.aggregate === aggregate.name);
  return el("section", { class: "sheet", id: "about-" + aggregate.name },
    el("h2", {}, aggregate.label), aggregate.description && el("p", { class: "lead" }, aggregate.description),
    el("div", { class: "chapter" },
      el("div", { class: "stack" },
        aggregate.lifecycle ? [el("h3", {}, "The states it goes through"), machine(aggregate, null)] : el("p", { class: "quiet" }, "It has no states: once made, anything below can happen at any time."),
        aggregate.invariants.length > 0 && el("div", {}, el("h3", {}, "Always true"), el("ul", { class: "rules" }, aggregate.invariants.map((rule) => el("li", {}, rule.text + ".")))),
        el("details", {}, el("summary", {}, `What is known about it: ${plural(aggregate.fields.length, "field")}`),
          el("dl", { class: "facts" }, aggregate.fields.map((field) => [el("dt", {}, field.label), el("dd", {}, field.hint)])))),
      el("div", {}, el("div", { class: "flow" }, ["Who", "May do", "What is recorded", "What follows"].map((text) => el("div", { class: "head" }, text)), own.map(flowRow)))));
}

function flowRow(entry) {
  const model = state.model;
  const slice = model.slices.find((item) => item.type === "state-change" && item.about === entry.name);
  const follows = entry.emits.flatMap((emit) => [
    ...model.policies.filter((policy) => policy.event === emit.event).map((policy) => `${policy.label} acts`),
    ...model.read_models.flatMap((list) => list.projections.filter((part) => part.event === emit.event).map((part) => `${list.label}: ${part.does}`))]);
  return [el("div", { class: "quiet" }, capital(entry.who)),
    el("div", { class: "tight" }, el("h3", {}, entry.label), entry.description && el("p", { class: "small quiet" }, entry.description),
      entry.requires.length > 0 && el("details", {}, el("summary", {}, `Refused unless ${plural(entry.requires.length, "rule")} ${entry.requires.length === 1 ? "is" : "are"} met`),
        el("ul", { class: "rules small" }, entry.requires.map((rule) => el("li", {}, `${rule.text}.`, el("p", { class: "quiet" }, [rule.only, `Otherwise: ${rule.rejection.toLowerCase()}`].filter(Boolean).join(". ")))))),
      el("p", { class: "small quiet" }, entry.repeat, slice && ` ${plural(slice.cases.length, "case")} checked.`)),
    el("div", { class: "tight" }, entry.emits.map((emit) => el("div", { class: "to" }, emit.label, emit.when && el("p", { class: "small quiet" }, `Only if: ${emit.when}`),
      emit.worked_out.length > 0 && el("details", {}, el("summary", {}, "How it is worked out"),
        el("ul", { class: "rules small" }, emit.worked_out.map((part) => el("li", {}, `${part.label}: ${part.text}`))))))),
    el("div", { class: "tight small" }, follows.length ? follows.map((text) => el("div", { class: "to" }, text)) : el("span", { class: "quiet" }, "Nothing else"))];
}

// What if.

async function compare() {
  state.compared = state.edits.length ? await ask("compare", session()) : null;
}

const place = (edit) => `${edit.file}#${edit.path.join("/")}`;

// Adds an edit, or takes the place of an earlier one. A change of a whole rule takes the place of changes inside it, and the reverse.
async function change(edit) {
  const inside = (one, other) => place(one) === place(other) || place(one).startsWith(place(other) + "/");
  const whole = (one) => !["operator", "literal"].includes(one.kind);
  const earlier = state.edits;
  state.asking = false; // a confirmation belongs to the change it showed
  state.edits = [...earlier.filter((old) => place(old) !== place(edit) && !(whole(edit) && inside(old, edit)) && !(whole(old) && inside(edit, old))), edit];
  try {
    await refresh();
  } catch (error) {
    state.edits = earlier;
    await refresh();
    throw error;
  }
  say(comparedLine());
}

function comparedLine() {
  const compared = state.compared;
  if (!compared) return "";
  if (!compared.playable) return "With this change the model cannot be read";
  return `${plural(compared.cases.changed.length, "case")} of ${compared.cases.total} ${compared.cases.changed.length === 1 ? "changes" : "change"} outcome`;
}

function whatPage() {
  const wanted = state.search.toLowerCase();
  const groups = new Map();
  for (const rule of state.rules) {
    if (![rule.group, rule.title, rule.text].some((text) => text.toLowerCase().includes(wanted))) continue;
    groups.set(rule.group, [...(groups.get(rule.group) || []), rule]);
  }
  const rule = state.rules.find((entry) => entry.id === state.rule);
  return [el("div", { class: "bench" },
    el("section", { class: "sheet index", "aria-label": "Rules" }, el("h2", {}, "Choose a rule to change"),
      el("label", { for: "search", class: "unseen" }, "Find a rule"),
      el("input", { id: "search", type: "search", placeholder: "Find a rule", value: state.search, on: { input: (event) => { state.search = event.target.value; render(); } } }),
      [...groups].map(([name, rules]) => el("div", { class: "group" }, el("h4", {}, name), rules.map((entry) => el("button", {
        type: "button", class: "choice", id: "rule-" + entry.id, "aria-pressed": String(entry === rule), on: { click: () => { state.rule = entry.id; render(); } },
      }, entry.title, editsOf(entry).length > 0 && el("span", { class: "edited" }, " changed"))))),
      groups.size === 0 && el("p", { class: "empty" }, "No rule has these words.")),
    el("div", { class: "stack" }, rule ? editor(rule) : el("section", { class: "sheet" }, el("p", { class: "empty" },
      "Choose a rule, a limit or a permission. Change it here to see what would be different. The model's files stay as they are until you save.")),
      state.compared && comparison()))];
}

const editsOf = (rule) => state.edits.filter((edit) => place(edit) === rule.id || place(edit).startsWith(rule.id + "/"));

function editor(rule) {
  const edits = editsOf(rule);
  // A value given as a function is worked out when its turn comes, so it builds on the choices made before it.
  const make = (path, kind, value) => attempt(() => change({ file: rule.file, path, kind, value: typeof value === "function" ? value() : value }));
  const now = (control) => { const found = edits.find((edit) => place(edit) === `${rule.file}#${control.path.join("/")}`); return found ? found.value : control.value; };
  const whole = edits.find((edit) => place(edit) === rule.id);
  // A rule with one comparison needs no more than "Comparison" and "Value"; in a longer one each says which part it is in.
  const parts = new Set(rule.controls.filter((control) => control.kind === "operator").map((control) => control.label));
  const named = (control) => {
    if (!parts.has(control.label)) return control.label;
    const kind = control.kind === "operator" ? "Comparison" : "Value";
    return parts.size === 1 ? kind : `${kind} in: ${control.label}`;
  };
  return el("section", { class: "sheet stack", "aria-label": "Change the rule" },
    el("div", { class: "tight" }, el("p", { class: "quiet" }, rule.group), el("h2", {}, rule.title), rule.description && el("p", { class: "quiet" }, rule.description)),
    el("div", { class: "rule" }, el("h4", {}, "In the model now"), el("p", { class: "says" }, rule.text + ".")),
    whole && whole.kind === "off" && el("p", { class: "tone-broken" }, "You have switched this rule off."),
    rule.permission && permission(rule, whole ? whole.value : rule.permission, make),
    rule.controls.length > 0 && el("div", {}, rule.controls.map((control, index) => {
      const id = "control-" + index;
      return el("div", { class: "control" }, el("label", { for: id }, named(control)),
        control.type === "choice" ? select(control.options, now(control), (value) => make(control.path, control.kind, value), { id })
          : el("input", { id, type: control.type === "date" ? "date" : "text", value: now(control), on: { change: (event) => make(control.path, control.kind, event.target.value) } }));
    })),
    el("div", { class: "row" },
      rule.off && button("Switch this rule off", () => make(rule.path, "off", null), { id: "off", disabled: Boolean(whole && whole.kind === "off") }),
      edits.length > 0 && button("Undo my change to this rule", () => attempt(async () => { state.asking = false; state.edits = state.edits.filter((edit) => !edits.includes(edit)); await refresh(); }), { id: "undo" })),
    rule.yaml && !rule.permission && el("details", {}, el("summary", { id: "own-rule" }, "Write the rule yourself, as YAML"), el("div", { class: "stack" },
      el("label", { for: "yaml", class: "small" }, "For people who know the model language. The validator checks what you write."),
      el("textarea", { id: "yaml", spellcheck: "false", value: whole && whole.kind === "rule" ? whole.value : rule.yaml }),
      button("Try this rule", () => make(rule.path, "rule", document.getElementById("yaml").value), { id: "try-yaml" }))));
}

function permission(rule, allowed, make) {
  const box = (id, label, checked, run) => el("div", { class: "row" }, el("input", { type: "checkbox", id, checked, on: { change: (event) => run(event.target.checked) } }), el("label", { for: id }, label));
  // "Anyone" is every box at once, so taking one away leaves the others.
  const every = { roles: state.model.roles.map((role) => role.name), automation: true };
  const now = allowed.anyone ? every : { roles: allowed.roles || [], automation: Boolean(allowed.automation) };
  const set = (next) => make(rule.path, "permission", next);
  // A click builds on the latest pending choice, not on what was drawn before an earlier click finished.
  const latest = () => {
    const pending = state.edits.find((edit) => place(edit) === rule.id && edit.kind === "permission");
    const value = pending ? pending.value : allowed;
    return value.anyone ? every : { roles: value.roles || [], automation: Boolean(value.automation) };
  };
  return el("fieldset", { class: "tight" }, el("legend", { class: "unseen" }, "Who may do this"),
    state.model.roles.map((role) => box("may-" + role.name, role.label, now.roles.includes(role.name),
      (on) => set(() => { const base = latest(); return { ...base, roles: on ? [...base.roles.filter((name) => name !== role.name), role.name] : base.roles.filter((name) => name !== role.name) }; })),
    box("may-automation", "An automation", now.automation, (on) => set(() => ({ ...latest(), automation: on }))),
    box("may-anyone", "Anyone, also without a role", Boolean(allowed.anyone), (on) => set(on ? { anyone: true } : every)));
}

function side(turn) {
  return el("div", { class: "tight" }, el("p", { class: "tone-" + turn.result }, turn.headline), turn.why && turn.result !== "accepted" && el("p", { class: "small" }, turn.why),
    (turn.changes || []).map((item) => el("p", { class: "small" }, `${item.label}: ${item.before ? item.before + " → " : ""}${item.after}`)),
    (turn.lines || []).map((text) => el("p", { class: "small" }, text)));
}

function comparison() {
  const compared = state.compared;
  const { session: pairs, cases } = compared;
  const parts = [el("h2", { id: "compared" }, "What would be different")];
  if (!compared.playable) {
    parts.push(el("p", { class: "tone-refused" }, "With this change the model no longer holds together, so there is nothing to compare:"), problemList(compared.problems));
  } else {
    const heads = () => [el("p", { class: "head" }, "Before: the model as it is"), el("p", { class: "head" }, "After: with your change")];
    parts.push(el("section", {}, el("h3", {}, "Your session"),
      pairs.length ? [el("div", { class: "twin" }, heads()), pairs.map((pair, index) => el("div", { class: "pair" + (pair.same ? " same" : ""), id: "pair-" + index },
        el("h4", {}, `${index + 1}. ${pair.who}: ${pair.label.toLowerCase()}${pair.same ? " (no difference)" : ""}`), pair.same ? side({ ...pair.before, changes: [], why: "" }) : el("div", { class: "twin" }, side(pair.before), side(pair.after))))]
        : el("p", { class: "quiet" }, "You have not done anything yet under “Try it”. Do something there to see it compared here.")));
    parts.push(el("section", {}, el("h3", { id: "cases-changed" }, `The model's own cases: ${comparedLine()}`),
      cases.changed.length > 0 && el("div", { class: "twin" }, heads()),
      cases.changed.map((entry) => el("div", { class: "pair" }, el("h4", {}, `${entry.about}: ${entry.label.toLowerCase()}`), el("div", { class: "twin" }, side(entry.before), side(entry.after)))),
      cases.changed.length > 0 && el("p", { class: "small quiet" }, "A case says what should happen. If the change is right, these cases have to be rewritten too.")),
    compared.problems.length > 0 && el("details", {}, el("summary", {}, `What the validator would say: ${plural(compared.problems.length, "problem")}`), problemList(compared.problems)));
  }
  parts.push(el("section", { class: "stack" }, el("h3", {}, "The change in the model's files"),
    compared.difference ? [el("pre", { class: "diff", id: "difference", tabindex: "0", "aria-label": "The change as YAML" }, compared.difference.split("\n").filter((text, index, all) => text || index < all.length - 1).map((text) =>
      el("span", { class: /^\+(?!\+\+ )/.test(text) ? "plus" : /^-(?!-- )/.test(text) ? "minus" : null }, text || " "))),
      el("div", { class: "row" }, button("Copy the change", () => attempt(async () => { await navigator.clipboard.writeText(compared.difference); say("Copied"); }), { id: "copy" }),
        compared.playable && !state.asking && button("Save the change to the files…", () => { state.asking = { edits: state.edits, version: state.version }; render(); document.getElementById("write-change").focus(); }, { id: "save-change" })),
      state.asking && compared.playable && el("div", { class: "rule stack" }, el("p", {}, compared.problems.length
        ? `This writes the change into the model's files. The validator will then report ${plural(compared.problems.length, "problem")}, until the cases and rules agree again.` : "This writes the change into the model's files."),
      el("div", { class: "row" }, button("Write it", writeChange, { class: "button main", id: "write-change" }), button("Cancel", () => { state.asking = false; render(); })))]
      : el("p", { class: "quiet" }, "None: what you chose is what the model says already.")));
  return fill(el("section", { class: "sheet stack", "aria-label": "Comparison" }), parts);
}

function writeChange() {
  const confirmed = state.asking; // the edits and version the confirmation showed; a change made since has dropped it
  if (!confirmed) return;
  state.asking = false;
  const { edits, version } = confirmed;
  render();
  attempt(async () => {
    const saved = await ask("save_change", { edits, version });
    if (!saved.saved) throw new Error("The change was not saved, because the model would not hold together.");
    state.edits = [];
    state.compared = null;
    await readModel();
    say(`Saved in ${saved.files.join(", ")}`);
  });
}

// Starting. The token comes after the '#' and is taken out of the address. This tab's history entry keeps it for a reload.
function begin() {
  token = location.hash.slice(1) || (history.state && history.state.token) || "";
  history.replaceState({ token }, "", "/");
  // The skip link moves the focus and leaves the address, and with it the token, alone.
  document.querySelector("a.skip").addEventListener("click", (event) => { event.preventDefault(); document.getElementById("main").focus(); });
  attempt(readModel);
}
begin();
