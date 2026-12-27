// Sign-in with Supabase Auth: email and password, then a code from an
// authenticator app. The session lives in this tab only (sessionStorage).

const STORE = "merinde-admin-session";
export const IDLE_LIMIT_MS = 30 * 60_000;
const REFRESH_BEFORE_MS = 60_000;

/** An Auth error; `code` is Auth's own, or "offline". */
export class AuthError extends Error {
  constructor(code, status) {
    super(code);
    this.code = code;
    this.status = status;
  }
}

export function createSession(config, options = {}) {
  const storage = options.storage ?? sessionStorage;
  const fetchFn = options.fetch ?? ((...args) => fetch(...args));
  const now = options.now ?? Date.now;
  let refreshing = null;

  async function auth(method, path, body, token) {
    let res;
    try {
      res = await fetchFn(`${config.supabaseUrl}/auth/v1${path}`, {
        method,
        headers: {
          apikey: config.publishableKey,
          "Content-Type": "application/json",
          ...(token ? { Authorization: `Bearer ${token}` } : {}),
        },
        ...(body ? { body: JSON.stringify(body) } : {}),
      });
    } catch {
      throw new AuthError("offline", 0);
    }
    const answer = await res.json().catch(() => ({}));
    if (!res.ok) {
      throw new AuthError(answer.error_code ?? "unknown", res.status);
    }
    return answer;
  }

  const read = () => JSON.parse(storage.getItem(STORE) ?? "null");
  const write = (value) => storage.setItem(STORE, JSON.stringify(value));
  const save = (tokens, activeAt) =>
    write({
      access: tokens.access_token,
      refresh: tokens.refresh_token,
      expiresAt: now() + tokens.expires_in * 1000,
      activeAt,
    });

  async function confirm(factorId, code, token) {
    const challenge = await auth(
      "POST",
      `/factors/${factorId}/challenge`,
      {},
      token,
    );
    const tokens = await auth("POST", `/factors/${factorId}/verify`, {
      challenge_id: challenge.id,
      code: code.replace(/\s/g, ""),
    }, token);
    save(tokens, now());
  }

  const session = {
    /** True while signed in with both steps and used in the last 30 minutes. */
    active() {
      const current = read();
      return current !== null && now() - current.activeAt < IDLE_LIMIT_MS;
    },

    /** Call when the person does something. */
    touch() {
      if (session.active()) write({ ...read(), activeAt: now() });
    },

    /**
     * Returns null when signed in, or the authenticator set-up (QR code,
     * secret and `finish(code)`) for an account that has none yet. Nothing is
     * stored until the second step passes.
     */
    async signIn(email, password, code) {
      const first = await auth("POST", "/token?grant_type=password", {
        email,
        password,
      });
      const token = first.access_token;
      try {
        const factors = first.user.factors ?? [];
        const ready = factors.find((f) =>
          f.factor_type === "totp" && f.status === "verified"
        );
        if (ready) {
          if (!code) throw new AuthError("code_missing", 400);
          await confirm(ready.id, code, token);
          return null;
        }
        // Left over from a set-up that wasn't finished.
        for (const factor of factors) {
          await auth("DELETE", `/factors/${factor.id}`, null, token);
        }
        const added = await auth("POST", "/factors", {
          factor_type: "totp",
          friendly_name: "Merinde admin",
        }, token);
        return {
          qrCode: added.totp.qr_code,
          secret: added.totp.secret,
          finish: (newCode) => confirm(added.id, newCode, token),
        };
      } catch (err) {
        await auth("POST", "/logout?scope=local", null, token).catch(() => {});
        throw err;
      }
    },

    /** A token good for at least a minute, or null when signed out. */
    async token() {
      if (!session.active()) return null;
      const current = read();
      if (current.expiresAt - now() > REFRESH_BEFORE_MS) return current.access;
      // One refresh at a time: each refresh token works once.
      refreshing ??= auth("POST", "/token?grant_type=refresh_token", {
        refresh_token: current.refresh,
      }).then((tokens) => {
        // Signed out meanwhile: don't bring the session back.
        const latest = read();
        if (latest) save(tokens, latest.activeAt);
      }).finally(() => {
        refreshing = null;
      });
      try {
        await refreshing;
      } catch (err) {
        if (err.code === "offline") throw err;
        storage.removeItem(STORE);
        return null;
      }
      return read()?.access ?? null;
    },

    async signOut() {
      const current = read();
      storage.removeItem(STORE);
      if (current) {
        await auth("POST", "/logout?scope=local", null, current.access)
          .catch(() => {});
      }
    },
  };
  return session;
}
