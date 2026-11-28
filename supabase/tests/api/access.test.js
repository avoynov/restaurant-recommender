// Access over the real API, the way the app and the outside world reach it: through the API
// gateway, PostgREST, GraphQL and Supabase Auth, with the public key that ships in the app.
//
// Needs a running local Supabase (npm run db:start) and its keys in the environment:
//   set -a; eval "$(supabase status -o env)"; set +a; npm run db:test:api
// Creates two throwaway users and a few rows, and removes them at the end.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";

const API = process.env.API_URL;
const PUBLIC_KEYS = { "legacy anon key": process.env.ANON_KEY, "publishable key": process.env.PUBLISHABLE_KEY };
const SERVICE_KEY = process.env.SERVICE_ROLE_KEY;
if (!API || !SERVICE_KEY || !process.env.ANON_KEY) {
  throw new Error("Set API_URL, ANON_KEY, PUBLISHABLE_KEY and SERVICE_ROLE_KEY from `supabase status -o env`.");
}
const PUBLIC_KEY = process.env.PUBLISHABLE_KEY || process.env.ANON_KEY;

const run = Math.random().toString(36).slice(2, 10);
const ids = { place: crypto.randomUUID(), source: crypto.randomUUID(), dossier: crypto.randomUUID() };
const users = {};

async function call(path, { key = PUBLIC_KEY, token, method = "GET", body, headers = {} } = {}) {
  const res = await fetch(API + path, {
    method,
    headers: {
      apikey: key,
      ...(token ? { Authorization: `Bearer ${token}` } : key === SERVICE_KEY ? { Authorization: `Bearer ${key}` } : {}),
      ...(body ? { "Content-Type": "application/json" } : {}),
      ...headers,
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null;
  try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
  return { status: res.status, json, text };
}
const service = (path, opts = {}) => call(path, { ...opts, key: SERVICE_KEY });
const graphql = (query, opts = {}) => call("/graphql/v1", { ...opts, method: "POST", body: { query } });
const denied = (r) => [401, 403].includes(r.status) && !Array.isArray(r.json);

before(async () => {
  for (const name of ["a", "b"]) {
    const email = `api-test-${run}-${name}@example.test`;
    const password = `pw-${run}-${name}-Aa1!`;
    const created = await service("/auth/v1/admin/users", { method: "POST", body: { email, password, email_confirm: true } });
    assert.equal(created.status, 200, `create user ${name}: ${created.text}`);
    const signedIn = await call("/auth/v1/token?grant_type=password", { method: "POST", body: { email, password } });
    assert.equal(signedIn.status, 200, `sign in ${name}: ${signedIn.text}`);
    users[name] = { id: created.json.id, token: signedIn.json.access_token };
  }
  const rows = [
    ["places", { id: ids.place, fsq_id: `api-test-${run}`, name: "API Test Place", location: "SRID=4326;POINT(-0.1 51.5)" }],
    ["sources", { id: ids.source, platform: "instagram", platform_id: `API${run}`, caption: "private caption", place_id: ids.place, match_method: "handle" }],
    ["dossiers", { id: ids.dossier, place_id: ids.place, taxonomy_version: "1.0", prompt_version: "test", model: "test", evidence_pack: {}, status: "valid", is_current: true }],
    ["events", { user_id: users.a.id, kind: "save", source_id: ids.source, occurred_at: "2026-01-01T00:00:00Z", date_source: "export" }],
    ["events", { user_id: users.b.id, kind: "save", source_id: ids.source, occurred_at: "2026-02-01T00:00:00Z", date_source: "export" }],
  ];
  for (const [table, row] of rows) {
    const r = await service(`/rest/v1/${table}`, { method: "POST", body: row, headers: { Prefer: "return=minimal" } });
    assert.equal(r.status, 201, `seed ${table}: ${r.text}`);
  }
});

after(async () => {
  for (const u of Object.values(users)) await service(`/auth/v1/admin/users/${u.id}`, { method: "DELETE" });
  await service(`/rest/v1/places?id=eq.${ids.place}`, { method: "DELETE" }); // cascades to sources' links, dossiers
  await service(`/rest/v1/sources?id=eq.${ids.source}`, { method: "DELETE" });
});

const PRIVATE_TABLES = ["sources", "media", "media_vectors", "dossiers", "place_aliases", "jobs", "spend", "spend_limits"];

for (const [label, key] of Object.entries(PUBLIC_KEYS)) {
  if (!key) continue;
  test(`the ${label} alone reads nothing`, async () => {
    for (const table of ["places", "facet_values", "aspects", "users", "events", ...PRIVATE_TABLES]) {
      const r = await call(`/rest/v1/${table}?select=*`, { key });
      assert.ok(denied(r), `${table}: expected 401 or 403, got ${r.status} ${r.text.slice(0, 120)}`);
    }
  });

  test(`the ${label} alone cannot reach the eval schema`, async () => {
    for (const table of ["sets", "cases", "labels", "grades", "runs", "run_cases", "looks"]) {
      const r = await call(`/rest/v1/${table}?select=*`, { key, headers: { "Accept-Profile": "eval" } });
      assert.equal(r.status, 406, `eval.${table}: expected 406 (schema not exposed), got ${r.status}`);
      assert.equal(r.json?.code, "PGRST106");
    }
  });

  test(`the ${label} alone cannot call the job or spend functions`, async () => {
    for (const [fn, body] of [["claim_jobs", { p_kind: "ingest", p_worker: "x" }], ["enqueue_job", { p_kind: "ingest", p_key: "x" }],
      ["finish_job", { p_id: 1, p_worker: "x" }], ["fail_job", { p_id: 1, p_worker: "x", p_error: "x" }], ["spend_status", {}]]) {
      const r = await call(`/rest/v1/rpc/${fn}`, { key, method: "POST", body });
      assert.ok([401, 403, 404].includes(r.status), `${fn}: got ${r.status} ${r.text.slice(0, 120)}`);
    }
  });

  test(`the ${label} alone sees no tables over GraphQL`, async () => {
    for (const table of ["places", "aspects", "sources", "dossiers", "events", "users", "jobs"]) {
      const r = await graphql(`{ ${table}Collection(first: 1) { edges { node { __typename } } } }`, { key });
      assert.equal(r.json?.data ?? null, null, `${table}: ${r.text.slice(0, 120)}`);
      assert.match(r.json?.errors?.[0]?.message ?? "", /Unknown field/, `${table}Collection should not exist for the public key`);
    }
  });
}

test("a signed-in user reads places but none of the private tables", async () => {
  const places = await call(`/rest/v1/places?id=eq.${ids.place}&select=id,name`, { token: users.a.token });
  assert.equal(places.status, 200);
  assert.equal(places.json.length, 1);
  for (const table of PRIVATE_TABLES) {
    const r = await call(`/rest/v1/${table}?select=*`, { token: users.a.token });
    assert.ok(denied(r), `${table}: expected 401 or 403, got ${r.status} ${r.text.slice(0, 120)}`);
  }
  const ev = await call("/rest/v1/sets?select=*", { token: users.a.token, headers: { "Accept-Profile": "eval" } });
  assert.equal(ev.status, 406);
});

test("over GraphQL a signed-in user sees places but not private tables", async () => {
  const places = await graphql(`{ placesCollection(filter: { id: { eq: "${ids.place}" } }) { edges { node { name } } } }`, { token: users.a.token });
  assert.equal(places.json?.data?.placesCollection?.edges?.[0]?.node?.name, "API Test Place", places.text);
  for (const table of ["sources", "dossiers", "media", "jobs", "spend"]) {
    const r = await graphql(`{ ${table}Collection(first: 1) { edges { node { __typename } } } }`, { token: users.a.token });
    assert.match(r.json?.errors?.[0]?.message ?? "", /Unknown field/, `${table}: ${r.text.slice(0, 120)}`);
  }
});

test("each user sees only their own row and events", async () => {
  for (const [me, other] of [["a", "b"], ["b", "a"]]) {
    const row = await call("/rest/v1/users?select=id", { token: users[me].token });
    assert.deepEqual(row.json, [{ id: users[me].id }]);
    const events = await call("/rest/v1/events?select=user_id,occurred_at", { token: users[me].token });
    assert.equal(events.status, 200);
    assert.equal(events.json.length, 1);
    assert.ok(events.json.every((e) => e.user_id === users[me].id), `${me} saw ${other}'s events`);
  }
});

test("a user adds events for themselves only, and cannot change them", async () => {
  const own = await call("/rest/v1/events", { token: users.a.token, method: "POST", headers: { Prefer: "return=minimal" },
    body: { user_id: users.a.id, kind: "open", place_id: ids.place, occurred_at: new Date().toISOString() } });
  assert.equal(own.status, 201, own.text);
  const forged = await call("/rest/v1/events", { token: users.a.token, method: "POST", headers: { Prefer: "return=minimal" },
    body: { user_id: users.b.id, kind: "open", occurred_at: new Date().toISOString() } });
  assert.equal(forged.status, 403, forged.text);
  const changed = await call(`/rest/v1/events?user_id=eq.${users.a.id}`, { token: users.a.token, method: "PATCH", body: { kind: "dismiss" } });
  assert.ok(denied(changed), `PATCH events: ${changed.status}`);
  const deleted = await call(`/rest/v1/events?user_id=eq.${users.a.id}`, { token: users.a.token, method: "DELETE" });
  assert.ok(denied(deleted), `DELETE events: ${deleted.status}`);
});

test("a user cannot change someone else's settings", async () => {
  const r = await call(`/rest/v1/users?id=eq.${users.b.id}`, { token: users.a.token, method: "PATCH",
    headers: { Prefer: "return=representation" }, body: { display_name: "hijacked" } });
  assert.equal(r.status, 200);
  assert.deepEqual(r.json, [], "the update matched no rows");
  const b = await service(`/rest/v1/users?id=eq.${users.b.id}&select=display_name`);
  assert.notEqual(b.json[0].display_name, "hijacked");
});

test("the service key, used only by jobs, can run the queue", async () => {
  const key = `api-test-${run}`;
  const id = await service("/rest/v1/rpc/enqueue_job", { method: "POST", body: { p_kind: "apitest", p_key: key } });
  assert.equal(id.status, 200, id.text);
  const claimed = await service("/rest/v1/rpc/claim_jobs", { method: "POST", body: { p_kind: "apitest", p_worker: "api-test" } });
  assert.equal(claimed.json.length, 1);
  const done = await service("/rest/v1/rpc/finish_job", { method: "POST", body: { p_id: claimed.json[0].id, p_worker: "api-test" } });
  assert.equal(done.json, true);
  await service(`/rest/v1/jobs?kind=eq.apitest`, { method: "DELETE" });
});
