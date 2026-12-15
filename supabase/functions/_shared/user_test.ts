import { assertEquals, assertRejects } from "jsr:@std/assert@^1";
import { mockFetch } from "./ai/testing.ts";
import {
  authenticateUser,
  callRpc,
  isHouseholdMember,
  isUuid,
} from "./user.ts";

const USER = "11111111-1111-1111-1111-111111111111";
const HOUSEHOLD = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";

function request(headers: Record<string, string>) {
  return new Request("http://localhost/fn", { method: "POST", headers });
}

Deno.test("isUuid: only well-formed UUIDs", () => {
  assertEquals(isUuid(USER), true);
  assertEquals(isUuid(USER.toUpperCase()), true);
  for (const bad of ["", "abc", USER + "x", `${USER}&or=(a.eq.b)`, null, 5]) {
    assertEquals(isUuid(bad), false);
  }
});

Deno.test("authenticateUser: asks Supabase Auth about the token and keeps its headers", async () => {
  const mock = mockFetch([Response.json({ id: USER })]);
  const caller = await authenticateUser(
    request({ authorization: "Bearer user-jwt", apikey: "sb_publishable_1" }),
    { supabaseUrl: "https://x.supabase.co/", fetch: mock.fetch },
  );
  assertEquals(caller, {
    userId: USER,
    headers: { apikey: "sb_publishable_1", Authorization: "Bearer user-jwt" },
  });
  assertEquals(mock.requests[0].url, "https://x.supabase.co/auth/v1/user");
  assertEquals(
    mock.requests[0].headers.get("authorization"),
    "Bearer user-jwt",
  );
});

Deno.test("authenticateUser: falls back to the configured public key", async () => {
  const mock = mockFetch([Response.json({ id: USER })]);
  const caller = await authenticateUser(
    request({ authorization: "Bearer user-jwt" }),
    {
      supabaseUrl: "https://x.supabase.co",
      publicKey: "anon",
      fetch: mock.fetch,
    },
  );
  assertEquals(caller?.headers.apikey, "anon");
});

Deno.test("authenticateUser: no token, no key, a rejected token or a token with no user all give null", async () => {
  const none = mockFetch([]);
  const deps = { supabaseUrl: "https://x.supabase.co", fetch: none.fetch };
  assertEquals(await authenticateUser(request({ apikey: "k" }), deps), null);
  assertEquals(
    await authenticateUser(request({ authorization: "Bearer t" }), deps),
    null,
  );
  assertEquals(none.requests.length, 0);

  const headers = { authorization: "Bearer t", apikey: "k" };
  for (
    const reply of [
      new Response('{"msg":"invalid JWT"}', { status: 401 }),
      // A secret key is accepted by Auth's user endpoint only as an error, but never trust the shape.
      Response.json({ message: "no user" }),
      new Response("not json"),
    ]
  ) {
    const mock = mockFetch([reply]);
    assertEquals(
      await authenticateUser(request(headers), {
        supabaseUrl: "https://x.supabase.co",
        fetch: mock.fetch,
      }),
      null,
    );
  }
});

Deno.test("isHouseholdMember: asks the members table as the user", async () => {
  const caller = {
    userId: USER,
    headers: { apikey: "k", Authorization: "Bearer t" },
  };
  const yes = mockFetch([Response.json([{ household_id: HOUSEHOLD }])]);
  assertEquals(
    await isHouseholdMember(caller, HOUSEHOLD, {
      supabaseUrl: "https://x.supabase.co",
      fetch: yes.fetch,
    }),
    true,
  );
  assertEquals(
    yes.requests[0].url,
    `https://x.supabase.co/rest/v1/member?select=household_id&household_id=eq.${HOUSEHOLD}&user_id=eq.${USER}&limit=1`,
  );
  assertEquals(yes.requests[0].headers.get("authorization"), "Bearer t");

  const no = mockFetch([Response.json([])]);
  assertEquals(
    await isHouseholdMember(caller, HOUSEHOLD, {
      supabaseUrl: "https://x.supabase.co",
      fetch: no.fetch,
    }),
    false,
  );
});

Deno.test("isHouseholdMember: a household id that isn't a UUID never reaches the query", async () => {
  const mock = mockFetch([]);
  const caller = { userId: USER, headers: {} };
  assertEquals(
    await isHouseholdMember(caller, `${HOUSEHOLD}&or=(a.eq.b)`, {
      supabaseUrl: "https://x.supabase.co",
      fetch: mock.fetch,
    }),
    false,
  );
  assertEquals(mock.requests.length, 0);
});

Deno.test("isHouseholdMember: a database error is an error, not 'not a member'", async () => {
  const mock = mockFetch([new Response("boom", { status: 500 })]);
  await assertRejects(
    () =>
      isHouseholdMember({ userId: USER, headers: {} }, HOUSEHOLD, {
        supabaseUrl: "https://x.supabase.co",
        fetch: mock.fetch,
      }),
    Error,
    "HTTP 500",
  );
});

Deno.test("callRpc: posts the arguments as the user and returns the rows", async () => {
  const mock = mockFetch([Response.json([{ ordinal: 1 }])]);
  const rows = await callRpc(
    { userId: USER, headers: { apikey: "k", Authorization: "Bearer t" } },
    "match_products",
    { names: ["lapte"] },
    { supabaseUrl: "https://x.supabase.co", fetch: mock.fetch },
  );
  assertEquals(rows, [{ ordinal: 1 }]);
  assertEquals(
    mock.requests[0].url,
    "https://x.supabase.co/rest/v1/rpc/match_products",
  );
  assertEquals(mock.requests[0].body, { names: ["lapte"] });
  assertEquals(mock.requests[0].headers.get("authorization"), "Bearer t");
  assertEquals(
    mock.requests[0].headers.get("content-type"),
    "application/json",
  );
});

Deno.test("callRpc: an HTTP error throws", async () => {
  const mock = mockFetch([new Response("nope", { status: 404 })]);
  await assertRejects(
    () =>
      callRpc({ userId: USER, headers: {} }, "x", {}, {
        supabaseUrl: "https://x.supabase.co",
        fetch: mock.fetch,
      }),
    Error,
    "x failed: HTTP 404",
  );
});
