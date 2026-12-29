// Signing in and out. The session itself is a cookie that this page can't read; here is only when the person last
// did something.

export const IDLE_LIMIT_MS = 30 * 60_000;
const TOUCH_EVERY_MS = 60_000;

/** An error answer at sign-in; `code` is the backend's, or "offline". */
export class SignInError extends Error {
  constructor(code) {
    super(code);
    this.code = code;
  }
}

/** Sends one request to this page's own backend. */
export function postJson(path, body, fetchFn = (...args) => fetch(...args)) {
  return fetchFn(path, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
}

export function createSession(options = {}) {
  const now = options.now ?? Date.now;
  let activeAt = null;
  let toldAt = 0;

  async function post(path, body = {}) {
    let res;
    try {
      res = await postJson(path, body, options.fetch);
    } catch {
      throw new SignInError("offline");
    }
    const answer = await res.json().catch(() => ({}));
    if (!res.ok) throw new SignInError(answer.error ?? "internal");
    return answer;
  }

  const session = {
    /** Call when the backend has accepted this browser's cookie. */
    begin() {
      activeAt = toldAt = now();
    },

    /** True while signed in with both steps and used in the last 30 minutes. */
    active() {
      return activeAt !== null && now() - activeAt < IDLE_LIMIT_MS;
    },

    /** Call when the person does something. The backend hears of it at most once a minute. */
    touch() {
      if (!session.active()) return;
      activeAt = now();
      if (activeAt - toldAt < TOUCH_EVERY_MS) return;
      toldAt = activeAt;
      post("/api/touch").catch(() => {}); // the next change finds out
    },

    /**
     * Returns null when signed in, or the authenticator set-up (QR code, secret and `finish(code)`) for an admin
     * who has none yet.
     */
    async signIn(email, password, code) {
      const { setup } = await post("/api/sign-in", { email, password, code });
      if (!setup) {
        session.begin();
        return null;
      }
      return {
        ...setup,
        async finish(newCode) {
          await post("/api/code", { code: newCode });
          session.begin();
        },
      };
    },

    /** Forgets the session here. The backend ends one that isn't used by itself, and another tab may still use it. */
    end() {
      activeAt = null;
    },

    async signOut() {
      session.end();
      await post("/api/sign-out").catch(() => {});
    },
  };
  return session;
}
