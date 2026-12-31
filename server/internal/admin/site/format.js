// Words for the page: no DOM and no network, so it's easy to test.

export const TASKS = {
  recipes: "Recipes",
  "meal-plans": "Meal plans",
  "pantry-text": "Pantry text",
  receipts: "Receipts",
  labels: "Labels",
};

const KEY_PROBLEMS = {
  key_refused: (name) =>
    `${name} refused this key. Check that you copied all of it and that it's still active.`,
  no_access: (name) =>
    `${name} doesn't give this key access. Check the key's permissions, and that the ${name} account can use the chosen model.`,
  no_credit: (name) =>
    `${name} says the account is out of credit or over its limit.`,
  rate_limited: (name) =>
    `${name} is limiting requests on this key right now. Try again in a minute.`,
  model_unavailable: (name) =>
    `This key can't use the chosen model. Check what the ${name} account has access to.`,
  unreachable: (name) => `${name} didn't answer. Try again in a minute.`,
  rejected: (name) => `${name} turned the test down.`,
};

const ERRORS = {
  bad_key_format:
    "That doesn't look like an API key. Paste all of it, without spaces.",
  no_key: "Add a key for this provider first.",
  age_rule: "Confirm Gemini's age rule first.",
  conflict: "Someone changed this meanwhile. You now see the current settings.",
  not_admin: "This account isn't an admin.",
  key_unreadable:
    "The saved key can't be read with the server's master key. Save the key again.",
  unsure:
    "The backend didn't confirm this change. Check the settings before you try again.",
  unsure_stale:
    "The backend didn't confirm this change. Reload the page to see whether it was saved.",
  saved_not_read:
    "Your change was saved, but the new settings couldn't be loaded. Reload the page.",
  offline: "Can't reach the backend. Check your connection and try again.",
};

/** A sentence for an error answer from the backend: `{ error, reason? }`. */
export function errorText(answer, providerName) {
  if (answer.error === "key_test_failed") {
    return (KEY_PROBLEMS[answer.reason] ?? KEY_PROBLEMS.rejected)(providerName);
  }
  return ERRORS[answer.error] ?? "That didn't work. Nothing was changed.";
}

export function price({ input, output }) {
  const usd = (value) =>
    `$${Number.isInteger(value) ? value : value.toFixed(2)}`;
  return `${usd(input)} in / ${usd(output)} out per 1M tokens`;
}

export function seconds(ms) {
  return `${(ms / 1000).toFixed(ms < 9950 ? 1 : 0)} s`;
}

/**
 * @param {string} iso
 * @param {Date} [now]
 * @param {string} [timeZone] Defaults to the computer's.
 */
export function when(iso, now = new Date(), timeZone) {
  const at = new Date(iso);
  const day = (date) => date.toLocaleDateString("en-GB", { timeZone });
  const time = at.toLocaleTimeString("en-GB", {
    hour: "2-digit",
    minute: "2-digit",
    timeZone,
  });
  if (Math.abs(now.getTime() - at.getTime()) < 60_000) return "just now";
  if (day(at) === day(now)) return `today, ${time}`;
  const sameYear = at.getFullYear() === now.getFullYear();
  return `${
    at.toLocaleDateString("en-GB", {
      day: "numeric",
      month: "short",
      ...(sameYear ? {} : { year: "numeric" }),
      timeZone,
    })
  }, ${time}`;
}

/** One line of the change history. */
export function change(entry, providers) {
  const provider = (id) => providers.find((p) => p.id === id);
  const name = (id) => provider(id)?.label ?? id;
  const model = (id) =>
    provider(entry.subject)?.models.find((m) => m.id === id)?.label ?? id;
  const { action, subject, from_value: from, to_value: to } = entry;
  switch (action) {
    case "primary":
      return from
        ? `Primary: ${name(from)} → ${name(to)}`
        : `Primary: ${name(to)}`;
    case "order":
      return `Order: ${to.split(",").map(name).join(", ")}`;
    case "turned_on":
      return `${name(subject)} turned on as a backup`;
    case "turned_off":
      return `${name(subject)} turned off`;
    case "model":
      return from
        ? `${name(subject)}: ${model(from)} → ${model(to)}`
        : `${name(subject)} uses ${model(to)}`;
    case "task": {
      const who = (id) => id ? name(id) : "primary";
      return `${TASKS[subject] ?? subject}: ${who(from)} → ${who(to)}`;
    }
    case "key_added":
      return `${name(subject)} key added, ending ${to}`;
    case "key_replaced":
      return `${name(subject)} key replaced, now ending ${to}`;
    case "key_removed":
      return `${name(subject)} key removed`;
    default:
      return `${subject}: ${action}`;
  }
}

/** The usage table's rows with a total last; empty when there are no calls. */
export function usageRows(usage, providers) {
  if (usage.length === 0) return [];
  const row = (name, u) => ({
    name,
    calls: u.calls.toLocaleString("en-GB"),
    failed: u.failed.toLocaleString("en-GB"),
    average: u.timed_calls ? seconds(u.total_ms / u.timed_calls) : "–",
    cost: u.cost_usd > 0 && u.cost_usd < 0.01
      ? "under $0.01"
      : `$${u.cost_usd.toFixed(2)}`,
  });
  const total = (field) => usage.reduce((sum, u) => sum + u[field], 0);
  return [
    ...usage.map((u) =>
      row(providers.find((p) => p.id === u.provider)?.label ?? u.provider, u)
    ),
    row("Total", {
      calls: total("calls"),
      failed: total("failed"),
      total_ms: total("total_ms"),
      timed_calls: total("timed_calls"),
      cost_usd: total("cost_usd"),
    }),
  ];
}

const HOUR = 3_600_000;

/** How the server is doing: lines of `{ name, text, bad }`. Empty on a development computer. */
export function serverLines(server, now = new Date(), timeZone) {
  const lines = [];
  if (server?.backup) {
    const { at } = server.backup;
    // One is made every night, so after a day and a half one is missing.
    const late = !at || now - new Date(at) > 36 * HOUR;
    lines.push({
      name: "Last backup",
      text: !at
        ? "None yet. Run `sudo merinde backup` on the server."
        : when(at, now, timeZone) +
          (late ? ". The nightly one is missing: run `sudo merinde backup` on the server to see why." : ""),
      bad: late,
    });
  }
  for (const file of server?.backup?.aside ?? []) {
    lines.push({
      name: "Missing data",
      text: `An update went back after people had used it. What they entered isn't in the app, only in ${file}. ` +
        "Run `sudo merinde status` on the server.",
      bad: true,
    });
  }
  if (server?.disk) {
    const { free, no_photos } = server.disk;
    lines.push({
      name: "Disk",
      text: `${(free / 2 ** 30).toFixed(1)} GB free` +
        (no_photos ? ". New photos are refused below 3 GB. Run `sudo merinde status` on the server." : ""),
      bad: no_photos,
    });
  }
  for (const { name, until, problem } of server?.certificates ?? []) {
    lines.push({
      name,
      text: problem || `HTTPS certificate until ${when(until, now, timeZone)}`,
      bad: Boolean(problem),
    });
  }
  return lines;
}

// noneUsable: providers are chosen, but every AI request fails.
export function noneUsable({ order, providers }) {
  return order.length > 0 && order.every((id) => {
    const { key } = providers.find((p) => p.id === id);
    return !key || key.unreadable === true;
  });
}
