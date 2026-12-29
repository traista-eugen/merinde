import { createApi } from "./api.js";
import {
  change,
  errorText,
  noneUsable,
  price,
  seconds,
  serverLines,
  TASKS,
  usageRows,
  when,
} from "./format.js";
import { createSession } from "./session.js";

const session = createSession();
const root = document.getElementById("app");

const ui = {
  view: "providers",
  /** The settings, as the backend last sent them. */
  state: null,
  busy: false,
  /** Counts sign-outs, to drop answers that arrive after one. */
  signOuts: 0,
  /** { text, bad?, undo? } */
  notice: null,
};

// --- DOM ---

/** Builds an element. Text always goes in as text, never as HTML. */
function h(tag, props = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (value === undefined || value === null || value === false) continue;
    if (name.startsWith("on")) element.addEventListener(name.slice(2), value);
    else if (name === "class") element.className = value;
    else element.setAttribute(name, value === true ? "" : value);
  }
  element.append(...children.flat(3).filter((c) => c || c === 0));
  return element;
}

const button = (text, onclick, props = {}) =>
  h("button", {
    type: "button",
    class: "button",
    disabled: ui.busy,
    onclick,
    ...props,
  }, text);
const link = (text, onclick, props = {}) =>
  button(text, onclick, { class: "link", ...props });

function select(value, options, onchange, props = {}) {
  const element = h(
    "select",
    {
      class: "field",
      disabled: ui.busy,
      onchange: () => onchange(element.value),
      ...props,
    },
    options.map(([id, text]) => h("option", { value: id }, text)),
  );
  element.value = value;
  return element;
}

/** Draws again and puts the focus back where it was. */
let lastFocus = null;
function draw(...nodes) {
  lastFocus = document.activeElement?.id || lastFocus;
  root.replaceChildren(...nodes);
  if (lastFocus && !document.querySelector("dialog[open]")) {
    document.getElementById(lastFocus)?.focus();
  }
}

// --- Backend ---

const api = createApi();

/** Calls the backend. Returns null when it worked, or `{ error, reason? }`. */
async function call(body) {
  const { signOuts } = ui;
  const answer = await api(body);
  // Signed out meanwhile: the sign-in form stays.
  if (ui.signOuts !== signOuts) return { error: "unauthorized" };
  if (answer.state) ui.state = answer.state;
  if (answer.error === "unauthorized") {
    session.end();
    signedOut("Your session ended. Sign in again.");
  }
  return answer.error ? answer : null;
}

/** Runs one change from the page and says how it went. */
async function save(body, done, { name = "The provider", undo } = {}) {
  ui.busy = true;
  ui.notice = null;
  drawPage();
  const problem = await call(body);
  if (problem?.error === "unauthorized") return;
  ui.busy = false;
  ui.notice = problem
    ? { text: errorText(problem, name), bad: true }
    : { text: done, undo };
  drawPage();
}

const provider = (id) => ui.state.providers.find((p) => p.id === id);

/** Changes which providers are in use; Undo puts the order and tasks back. */
function setOrder(order, done, extra = {}) {
  const before = { order: ui.state.order, tasks: ui.state.tasks };
  const turnedOn = order.find((id) => !before.order.includes(id));
  const undo = async () => {
    await save(
      {
        action: "set_order",
        expected: order,
        order: before.order,
        // It was on before, so this was settled then.
        age_rule_settled: true,
      },
      "Last change undone.",
      { name: provider(before.order[0]).label },
    );
    for (const [task, id] of Object.entries(before.tasks)) {
      if (!ui.state || ui.notice?.bad) return;
      if (ui.state.tasks[task] === id) continue;
      await save(
        { action: "set_task", task, provider: id },
        "Last change undone.",
      );
    }
  };
  return save(
    { action: "set_order", expected: before.order, order, ...extra },
    done,
    {
      name: provider(turnedOn ?? order[0]).label,
      // The first primary can't be undone: there's always one.
      undo: before.order.length > 0 ? undo : undefined,
    },
  );
}

// --- Pages ---

function drawPage() {
  if (!ui.state) return;
  const nav = (view, text) =>
    h("button", {
      type: "button",
      id: `nav-${view}`,
      class: "nav",
      "aria-current": ui.view === view ? "page" : null,
      onclick: () => {
        ui.view = view;
        ui.notice = null;
        drawPage();
      },
    }, text);
  draw(h(
    "div",
    { class: "shell" },
    h(
      "nav",
      { class: "side", "aria-label": "Admin" },
      h(
        "div",
        { class: "side-head" },
        h("div", { class: "brand" }, "Merinde"),
        h("div", { class: "muted small" }, "Admin"),
      ),
      nav("providers", "AI providers"),
      nav("activity", "Usage and server"),
      h("button", {
        type: "button",
        class: "nav muted",
        onclick: async () => {
          await session.signOut();
          signedOut();
        },
      }, "Sign out"),
    ),
    h(
      "main",
      { class: "main", "aria-busy": String(ui.busy) },
      ui.view === "providers" && serverLines(ui.state.server).filter((l) => l.bad).map((l) =>
        h("div", { class: "box notice bad", role: "alert" }, h("span", { class: "bold" }, `${l.name}: ${l.text}`))
      ),
      ui.view === "providers" ? providersPage() : activityPage(),
    ),
  ));
}

function notice() {
  const text = ui.busy ? "Working on it…" : ui.notice?.text;
  const tone = ui.busy ? "" : ui.notice?.bad ? "bad" : "good";
  return h(
    "div",
    { role: "status" },
    text && h(
      "div",
      { class: `box notice ${tone}` },
      h("span", { class: "bold" }, text),
      !ui.busy && ui.notice.undo &&
        link("Undo", ui.notice.undo, { id: "undo" }),
    ),
  );
}

function providersPage() {
  const { order, providers } = ui.state;
  const unused = providers.filter((p) => !order.includes(p.id));
  return h(
    "div",
    { class: "stack" },
    h(
      "div",
      { class: "stack-xs" },
      h("h1", {}, "AI providers"),
      h(
        "p",
        { class: "muted narrow" },
        "These settings apply to every Merinde user. A change takes effect at once, with no app update.",
      ),
    ),
    notice(),
    h(
      "section",
      { class: "stack-s" },
      h(
        "div",
        {},
        h("h2", {}, "In use"),
        h(
          "p",
          { class: "muted" },
          order.length > 0
            ? "The primary answers every request. If it's down or answers wrongly twice, the next one takes over."
            : "Nothing is set here yet, so the backend uses the keys in its own settings. The first key you add becomes the primary.",
        ),
      ),
      noneUsable(ui.state) &&
        h(
          "p",
          { class: "box bad", role: "alert" },
          "AI is off: none of these providers has a key the server can use. Save a key again.",
        ),
      order.map((id, index) => usedCard(provider(id), index)),
    ),
    h(
      "section",
      { class: "stack-s" },
      h("h2", {}, "Not in use"),
      h(
        "div",
        { class: "card" },
        unused.length > 0
          ? unused.map(unusedRow)
          : h("p", { class: "row muted" }, "All providers are in use."),
      ),
    ),
    order.length > 0 && h(
      "section",
      { class: "stack-s" },
      h(
        "div",
        {},
        h("h2", {}, "A different provider for one task"),
        h(
          "p",
          { class: "muted" },
          "Optional. Everything follows the primary unless you change it here.",
        ),
      ),
      h("div", { class: "card tasks" }, Object.keys(TASKS).map(taskSelect)),
    ),
  );
}

function testPill(p) {
  const test = p.key_test;
  if (p.key?.unreadable) {
    return h("span", { class: "pill bad" }, "Can't be read · save it again");
  }
  if (!test) return h("span", { class: "pill" }, "Not tested yet");
  return h(
    "span",
    { class: `pill ${test.ok ? "good" : "bad"}` },
    `${test.ok ? "Works" : "Failed"} · tested ${when(test.at)}`,
  );
}

function keyName(p) {
  if (p.key?.source === "saved") return `•••• ${p.key.last4}`;
  return p.key ? "In the server's settings" : "Missing";
}

function usedCard(p, index) {
  const { order } = ui.state;
  const model = p.models.find((m) => m.id === p.model);
  const saved = p.key?.source === "saved";
  const setModel = (id, done, undo) =>
    save({ action: "set_model", provider: p.id, model: id }, done, {
      name: p.label,
      undo,
    });
  const moveUp = () => {
    const next = [...order];
    next.splice(index, 1);
    next.splice(index - 1, 0, p.id);
    return setOrder(next, `${p.label} is now backup ${index - 1}.`);
  };
  return h(
    "article",
    { class: `card provider ${index === 0 ? "first" : ""}` },
    h(
      "div",
      { class: "stack-xs" },
      h("h3", {}, p.label),
      h(
        "span",
        { class: `pill ${index === 0 ? "primary" : ""}` },
        index === 0 ? "Primary" : `Backup ${index}`,
      ),
    ),
    h(
      "label",
      { class: "label model" },
      h("span", { class: "muted small" }, "Model"),
      select(
        p.model,
        p.models.map((m) => [m.id, m.label]),
        (id) =>
          setModel(
            id,
            `${p.label} now uses ${p.models.find((m) => m.id === id).label}.`,
            () => setModel(p.model, "Last change undone."),
          ),
        { id: `model-${p.id}` },
      ),
      h("span", { class: "muted small num" }, price(model.price)),
    ),
    h(
      "div",
      { class: "stack-xs" },
      h("span", { class: "muted small" }, "API key"),
      h("span", { class: "num bold" }, keyName(p)),
      testPill(p),
      saved && h(
        "span",
        { class: "muted small" },
        `Saved ${when(p.key.saved_at)}${
          p.key.saved_by ? ` by ${p.key.saved_by}` : ""
        }`,
      ),
    ),
    h(
      "div",
      { class: "actions" },
      index > 0 && button("Make primary", () => primaryDialog(p), {
        class: "button primary",
        id: `primary-${p.id}`,
        "aria-label": `Make ${p.label} primary`,
      }),
      index > 1 && link("Move up", moveUp, {
        id: `up-${p.id}`,
        "aria-label": `Move ${p.label} up`,
      }),
      link(saved ? "Replace key" : "Add key", () => keyDialog(p), {
        id: `key-${p.id}`,
        "aria-label": saved
          ? `Replace the ${p.label} key`
          : `Add a key for ${p.label}`,
      }),
      index > 0 && link(
        "Turn off",
        () =>
          setOrder(
            order.filter((id) => id !== p.id),
            `${p.label} turned off.`,
          ),
        { id: `off-${p.id}`, "aria-label": `Turn off ${p.label}` },
      ),
    ),
  );
}

function unusedRow(p) {
  const model = p.models.find((m) => m.id === p.model);
  const saved = p.key?.source === "saved";
  const status = p.key?.unreadable
    ? "The saved key can't be read. Save it again."
    : saved
    ? `Key saved, ending ${p.key.last4}.`
    : p.key
    ? "Key in the server's settings."
    : "No key yet.";
  return h(
    "div",
    { class: "row" },
    h(
      "div",
      { class: "grow" },
      h("h3", {}, p.label),
      h(
        "div",
        { class: "muted small num" },
        `${model.label} · ${price(model.price)}`,
      ),
    ),
    h(
      "span",
      { class: "muted grow-more" },
      p.id === "gemini"
        ? `${status} Not for apps likely to be used by under-18s.`
        : status,
    ),
    saved && link("Remove key", () => removeDialog(p), {
      id: `remove-${p.id}`,
      "aria-label": `Remove the ${p.label} key`,
    }),
    // The key in the settings can be wrong or revoked; a key saved here replaces it.
    p.key && !saved && link("Add key", () => keyDialog(p), {
      id: `key-${p.id}`,
      "aria-label": `Add a key for ${p.label}`,
    }),
    p.key && !p.key.unreadable
      ? button(
        ui.state.order.length > 0 ? "Use as backup" : "Use as primary",
        () => turnOn(p),
        { id: `on-${p.id}`, "aria-label": `Use ${p.label}` },
      )
      : button("Add key", () => keyDialog(p), {
        id: `key-${p.id}`,
        "aria-label": `Add a key for ${p.label}`,
      }),
  );
}

function turnOn(p) {
  if (p.id === "gemini") return geminiDialog(p);
  const { order } = ui.state;
  return setOrder(
    [...order, p.id],
    order.length > 0
      ? `${p.label} turned on as a backup.`
      : `${p.label} is now the primary.`,
  );
}

function taskSelect(task) {
  const { order, tasks } = ui.state;
  const current = tasks[task] ?? "";
  const set = (value, done, undo) =>
    save({ action: "set_task", task, provider: value || null }, done, { undo });
  return h(
    "label",
    { class: "label" },
    h("span", { class: "bold" }, TASKS[task]),
    select(
      current,
      [["", "Primary"], ...order.map((id) => [id, provider(id).label])],
      (value) =>
        set(
          value,
          value
            ? `${TASKS[task]}: ${provider(value).label}.`
            : `${TASKS[task]}: follows the primary.`,
          () => set(current, "Last change undone."),
        ),
      { id: `task-${task}` },
    ),
  );
}

function activityPage() {
  const { usage, history, providers, month_start } = ui.state;
  const month = new Date(month_start).toLocaleDateString("en-GB", {
    month: "long",
    timeZone: "Europe/Bucharest",
  });
  const rows = usageRows(usage, providers);
  const cells = (row) => [
    h("th", { scope: "row" }, row.name),
    [row.calls, row.failed, row.average, row.cost].map((v) => h("td", {}, v)),
  ];
  const columns = ["Provider", "Calls", "Failed", "Average time", "Cost"];
  const server = serverLines(ui.state.server);
  return h(
    "div",
    { class: "stack" },
    h(
      "div",
      { class: "stack-xs" },
      h("h1", {}, "Usage and server"),
      h(
        "p",
        { class: "muted" },
        `${month}, all users. Costs are estimates; each provider's bill is the exact figure.`,
      ),
    ),
    h(
      "section",
      { class: "stack-s" },
      h("h2", {}, "By provider"),
      h(
        "div",
        { class: "card scroll" },
        rows.length === 0
          ? h("p", { class: "row muted" }, "No AI calls yet this month.")
          : h(
            "table",
            { class: "num" },
            h(
              "thead",
              { class: "muted small" },
              h("tr", {}, columns.map((t) => h("th", { scope: "col" }, t))),
            ),
            h(
              "tbody",
              {},
              rows.slice(0, -1).map((row) => h("tr", {}, cells(row))),
            ),
            h("tfoot", {}, h("tr", {}, cells(rows.at(-1)))),
          ),
      ),
    ),
    server.length > 0 && h(
      "section",
      { class: "stack-s" },
      h("h2", {}, "Server"),
      h(
        "div",
        { class: "card" },
        server.map(({ name, text, bad }) =>
          h(
            "div",
            { class: "row" },
            h("span", { class: "bold grow-more" }, name),
            h("span", { class: bad ? "bold" : "muted" }, text),
          )
        ),
      ),
    ),
    h(
      "section",
      { class: "stack-s" },
      h("h2", {}, "Changes"),
      h(
        "div",
        { class: "card" },
        history.length === 0
          ? h("p", { class: "row muted" }, "No changes yet.")
          : history.map((entry) =>
            h(
              "div",
              { class: "row" },
              h("span", { class: "bold grow-more" }, change(entry, providers)),
              h(
                "span",
                { class: "muted" },
                `${when(entry.at)}${entry.admin ? ` · ${entry.admin}` : ""}`,
              ),
            )
          ),
      ),
    ),
  );
}

// --- Dialogs ---

/**
 * A modal with Cancel and one action. `submit` returns a sentence when it
 * failed, and the dialog stays open; otherwise it closes.
 */
function dialog({ title, body, action, working, submit }) {
  const error = h("p", { class: "error", role: "alert" });
  const cancel = button("Cancel", () => element.close());
  const ok = button(action, null, { class: "button primary", type: "submit" });
  const form = h(
    "form",
    {
      class: "stack-s",
      onsubmit: async (event) => {
        event.preventDefault();
        ok.disabled = cancel.disabled = true;
        ok.textContent = working ?? action;
        error.textContent = "";
        const problem = await submit();
        ok.disabled = cancel.disabled = false;
        ok.textContent = action;
        if (problem) error.textContent = problem;
        else element.close();
      },
    },
    h("h2", { id: "dialog-title" }, title),
    body,
    error,
    h("div", { class: "actions" }, cancel, ok),
  );
  const opener = document.activeElement?.id;
  const element = h("dialog", {
    "aria-labelledby": "dialog-title",
    oncancel: (event) => cancel.disabled && event.preventDefault(),
    onclose: () => {
      element.remove();
      document.getElementById(opener)?.focus();
    },
  }, form);
  document.body.append(element);
  element.showModal();
}

function keyDialog(p) {
  const replacing = p.key?.source === "saved";
  const input = h("input", {
    class: "field",
    type: "password",
    autocomplete: "off",
    spellcheck: "false",
    required: true,
    autofocus: true,
  });
  dialog({
    title: replacing
      ? `Replace the ${p.label} key`
      : `Add a key for ${p.label}`,
    body: [
      p.id === "gemini" && h(
        "p",
        { class: "box warn" },
        "Gemini's terms exclude apps likely to be used by under-18s. You can save its key, but Gemini stays off until you settle this.",
      ),
      h(
        "label",
        { class: "label" },
        h("span", { class: "bold" }, "API key"),
        input,
      ),
      h(
        "p",
        { class: "muted" },
        "We test the key with one very small call, then store it encrypted. Nobody can read it again, not even you: only its last 4 characters are shown.",
      ),
    ],
    action: "Test and save",
    working: "Testing…",
    submit: async () => {
      const { order } = ui.state;
      const savedAt = provider(p.id).key?.saved_at;
      const problem = await call({
        action: "save_key",
        provider: p.id,
        key: input.value,
      });
      if (problem?.error === "unauthorized") return;
      // The answer can get lost after the key was saved: go by the settings.
      const now = provider(p.id).key?.saved_at;
      const saved = !problem ||
        (problem.error === "unsure" && now && now !== savedAt);
      if (!saved) {
        drawPage();
        const text = errorText(problem, p.label);
        return ["unsure", "unsure_stale", "saved_not_read"].includes(
            problem.error,
          )
          ? text
          : `${text} The key wasn't saved.`;
      }
      input.value = "";
      const { last4 } = provider(p.id).key;
      const what = replacing
        ? `${p.label} key replaced, now ending ${last4}.`
        : `${p.label} key added, ending ${last4}.`;
      const turnedOn = !order.includes(p.id) && ui.state.order.includes(p.id);
      const role = order.length === 0 ? "now the primary" : "on as a backup";
      ui.notice = { text: turnedOn ? `${what} It's ${role}.` : what };
      drawPage();
    },
  });
}

function removeDialog(p) {
  dialog({
    title: `Remove the ${p.label} key?`,
    body: h(
      "p",
      {},
      `The key ending ${p.key.last4} is deleted for good. To use ${p.label} again you'll need to paste a key again.`,
    ),
    action: "Remove key",
    submit: () =>
      save(
        { action: "remove_key", provider: p.id },
        `${p.label} key removed.`,
        { name: p.label },
      ),
  });
}

function geminiDialog(p) {
  dialog({
    title: "Turn on Gemini?",
    body: [
      h(
        "p",
        { class: "box warn" },
        "Gemini's terms exclude apps likely to be used by under-18s, and Merinde is for families.",
      ),
      h(
        "label",
        { class: "check" },
        h("input", { type: "checkbox", required: true }),
        h("span", {}, "I've settled this rule for Merinde."),
      ),
    ],
    action: "Turn on",
    working: "Testing…",
    submit: () =>
      setOrder(
        [...ui.state.order, p.id],
        `${p.label} turned on.`,
        { age_rule_settled: true },
      ),
  });
}

function primaryDialog(p) {
  const old = provider(ui.state.order[0]);
  const results = h("div", { class: "box stack-s" });
  const run = button("Test on sample data", async () => {
    run.disabled = true;
    run.textContent = "Testing, this can take over a minute…";
    const problem = await call({ action: "test_samples", provider: p.id });
    if (problem?.error === "unauthorized") return;
    run.disabled = false;
    run.textContent = "Test again";
    fill(problem && errorText(problem, p.label));
  });
  function fill(problem) {
    const test = provider(p.id).sample_test;
    results.replaceChildren(
      h(
        "div",
        { class: "bold" },
        test
          ? `Test on sample data, ${when(test.at)}`
          : "Not tested on sample data yet",
      ),
      ...(test?.results ?? []).map((r) =>
        h(
          "div",
          { class: "pair" },
          h("span", {}, r.name),
          h(
            "span",
            { class: r.ok ? "muted num" : "error num" },
            `${r.note ?? (r.ok ? "passed" : "failed")} · ${seconds(r.ms)}`,
          ),
        )
      ),
      h(
        "p",
        { class: "muted small" },
        "Made-up data: a recipe, a 3-day plan, a dinner with a separate dish, a pantry list, a receipt and a food label. These are real calls, billed to this key.",
      ),
      h("p", { class: "error", role: "alert" }, problem),
      h("div", {}, run),
    );
  }
  fill();
  dialog({
    title: `Make ${p.label} the primary?`,
    body: [
      h(
        "p",
        {},
        `All users move to ${p.label} at once. ${old.label} stays on as the first backup.`,
      ),
      results,
    ],
    action: "Make primary",
    working: "Switching…",
    submit: () =>
      setOrder(
        [p.id, ...ui.state.order.filter((id) => id !== p.id)],
        `Primary: ${old.label} → ${p.label}.`,
      ),
  });
}

// --- Sign-in ---

const SIGN_IN_ERRORS = {
  wrong_credentials: "Wrong email or password.",
  email_not_confirmed: "Confirm this email address first.",
  not_admin: "This account isn't an admin's.",
  code_missing: "Enter the code from your authenticator app.",
  wrong_code:
    "Wrong code, or one that was used already. A new one comes every 30 seconds.",
  setup_closed:
    "The time for setting up an authenticator is over. Run `merinde admin reset-code` on the server.",
  unauthorized: "That took too long. Reload the page and sign in again.",
  too_many_attempts: "Too many tries. Wait a few minutes.",
  offline: "Can't reach the backend. Check your connection and try again.",
};
const signInError = (err) =>
  SIGN_IN_ERRORS[err.code] ?? "Sign-in failed. Try again.";

/** A small page with one form: sign-in, set-up, or what went wrong. */
function gate(title, children, onsubmit) {
  document.querySelectorAll("dialog").forEach((d) => d.close());
  const error = h("p", { class: "error", role: "alert" });
  const form = h(
    "form",
    {
      class: "stack",
      onsubmit: async (event) => {
        event.preventDefault();
        const submit = form.querySelector("[type=submit]");
        submit.disabled = true;
        error.textContent = "";
        try {
          await onsubmit();
        } catch (err) {
          error.textContent = signInError(err);
        }
        submit.disabled = false;
      },
    },
    h(
      "div",
      {},
      h("div", { class: "brand" }, "Merinde"),
      h("h1", {}, title),
    ),
    children(error),
  );
  draw(h("div", { class: "gate" }, h("main", { class: "card" }, form)));
}

const labelled = (text, input, hint) =>
  h(
    "label",
    { class: "label" },
    h("span", { class: "bold" }, text),
    input,
    hint && h("span", { class: "muted small" }, hint),
  );

const codeInput = (props = {}) =>
  h("input", {
    class: "field num code",
    inputmode: "numeric",
    autocomplete: "one-time-code",
    maxlength: "7",
    ...props,
  });

function signedOut(message = "Only for the person who runs Merinde.") {
  Object.assign(ui, {
    signOuts: ui.signOuts + 1,
    state: null,
    busy: false,
    notice: null,
    view: "providers",
  });
  lastFocus = null;
  const email = h("input", {
    class: "field",
    type: "email",
    autocomplete: "username",
    required: true,
  });
  const password = h("input", {
    class: "field",
    type: "password",
    autocomplete: "current-password",
    required: true,
  });
  const code = codeInput();
  gate("Admin sign-in", (error) => [
    h("p", { class: "muted" }, message),
    labelled("Email", email),
    labelled("Password", password),
    labelled(
      "Code from your authenticator app",
      code,
      "First time here? Leave it empty and you'll set it up next.",
    ),
    error,
    h("button", { type: "submit", class: "button primary" }, "Sign in"),
    h(
      "p",
      { class: "muted small" },
      "Signs you out after 30 minutes without activity.",
    ),
  ], async () => {
    const setup = await session.signIn(
      email.value,
      password.value,
      code.value.trim(),
    );
    if (setup) setUpCode(setup);
    else await open();
  });
}

function setUpCode(setup) {
  const code = codeInput({ required: true });
  gate("Set up your second step", (error) => [
    h(
      "p",
      { class: "muted" },
      "Scan this with an authenticator app, then enter the code it shows. You'll need a code at every sign-in.",
    ),
    h("img", {
      class: "qr",
      alt: "QR code for your authenticator app",
      src: setup.qr,
    }),
    h(
      "p",
      { class: "small" },
      "Can't scan it? Type this in the app: ",
      h("span", { class: "secret" }, setup.secret),
    ),
    labelled("Code", code),
    error,
    h("button", { type: "submit", class: "button primary" }, "Finish"),
  ], async () => {
    await setup.finish(code.value);
    await open();
  });
}

/** Loads the settings after sign-in, or says what's wrong. */
async function open() {
  const problem = await call({ action: "state" });
  if (!problem) {
    session.begin();
    return drawPage();
  }
  if (problem.error === "unauthorized") return;
  gate("Something's wrong", () => [
    h("p", { class: "muted" }, errorText(problem)),
    h("button", { type: "submit", class: "button primary" }, "Try again"),
    link("Sign out", async () => {
      await session.signOut();
      signedOut();
    }, { disabled: false }),
  ], open);
}

// --- Idle ---

function checkIdle() {
  if (ui.state && !session.active()) {
    session.end();
    signedOut("Signed out after 30 minutes without activity.");
  }
}
for (const name of ["pointerdown", "keydown"]) {
  addEventListener(name, () => {
    if (session.active()) session.touch();
    else checkIdle();
  }, { capture: true });
}
document.addEventListener("visibilitychange", checkIdle);
setInterval(checkIdle, 15_000);

// The cookie can't be seen from here, so ask.
call({ action: "state" }).then((problem) => {
  if (!problem) {
    session.begin();
    drawPage();
  } else if (problem.error === "unauthorized") signedOut();
  else open();
});
