// Reading and changing the settings: no DOM, so it's easy to test.
import { postJson } from "./session.js";

/** These change no settings, so a lost answer leaves nothing in doubt. */
const HARMLESS = ["state", "test_samples"];

/**
 * Makes `call(body)`. It answers `{ state }` when it worked. Otherwise
 * `{ error, reason?, state? }`, where `state` is what's true now, if it could
 * be read. Only these errors leave open whether a change was saved, or say it was:
 *
 * - `unsure`: no clear answer; `state` shows the settings after it
 * - `unsure_stale`: no clear answer, and the settings can't be read either
 * - `saved_not_read`: it was saved, but the settings can't be read
 */
export function createApi(fetchFn) {
  async function send(body) {
    const unclear = HARMLESS.includes(body.action) ? "internal" : "unsure";
    let res;
    try {
      res = await postJson("/api/settings", body, fetchFn);
    } catch {
      return { error: unclear === "unsure" ? "unsure" : "offline" };
    }
    const answer = await res.json().catch(() => ({}));
    if (res.ok && answer.state) return { state: answer.state };
    if (res.status === 401) return { error: "unauthorized" };
    if (answer.error === "saved_not_read") return { error: answer.error };
    if (res.ok || res.status >= 500) return { error: unclear };
    return { ...answer, error: answer.error ?? "internal" };
  }

  return async function call(body) {
    const answer = await send(body);
    if (
      !answer.error || answer.error === "unauthorized" ||
      body.action === "state"
    ) return answer;
    // A failed test, someone else's change, or a lost answer: get what's true now.
    const now = await send({ action: "state" });
    if (now.error === "unauthorized") return now;
    if (answer.error === "saved_not_read" && now.state) return now;
    if (answer.error === "unsure" && !now.state) {
      return { error: "unsure_stale" };
    }
    return { ...answer, state: now.state };
  };
}
