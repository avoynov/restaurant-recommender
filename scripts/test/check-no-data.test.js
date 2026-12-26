import { test } from "node:test";
import assert from "node:assert/strict";
import { findProblems } from "../check-no-data.js";

const file = (path, content = "", size = Buffer.byteLength(content)) => ({ path, size, text: () => content });
const problemsFor = (...files) => findProblems(files).map((p) => `${p.path}: ${p.problem}`);
const jwt = (payload) => `eyJhbGciOiJIUzI1NiJ9.${Buffer.from(JSON.stringify(payload)).toString("base64url")}.c2lnbmF0dXJlc2ln`;

test("ordinary code passes", () => {
  assert.deepEqual(problemsFor(file("shared/taxonomy.js", "export const x = 1;"), file("taxonomy/v1.0.json", "{}"),
    file("supabase/migrations/20261128000000_x.sql", "create table t ();"), file("jobs/ingest/.env.example", "APIFY_TOKEN=")), []);
});

test("app icons, scraper fixtures and share requests are allowed", () => {
  assert.deepEqual(problemsFor(file("site/icons/icon-192.png", "", 9000), file("jobs/ingest/test/fixtures/apify_comments.json", "[]"),
    file("requests/20261118182554-posts-bkjb.json", "{}")), []);
});

test("data files, media and data folders are blocked", () => {
  for (const path of ["data/posts/abc.json", "jobs/ingest/data/ig.db", "exports/saves.csv", "ledger.jsonl", "media/x.jpg",
    "site/photo.png", "eval/labels/d50.json", "eval/sets/D50.json", "store/status/x.json", "clip.mp4", "dump.parquet"]) {
    assert.ok(problemsFor(file(path, "x")).length > 0, path);
  }
});

test("platform export files are blocked by name and by content", () => {
  assert.ok(problemsFor(file("saved_posts.json", "[]")).length);
  assert.ok(problemsFor(file("whatever/Saved Places.json", "{}")).length);
  assert.ok(problemsFor(file("notes.json", '{"saved_saved_media":[{"string_' + 'map_data":{}}]}')).length);
});

test("environment files are blocked, the example is not", () => {
  assert.ok(problemsFor(file(".env", "A=1")).length);
  assert.ok(problemsFor(file("jobs/ingest/.env.local", "A=1")).length);
  assert.deepEqual(problemsFor(file(".env.example", "A=")), []);
});

test("big files are blocked unless allowed", () => {
  assert.ok(problemsFor(file("shared/big.js", "", 600 * 1024)).length);
  assert.ok(problemsFor(file("requests/huge.json", "", 20 * 1024)).length, "requests keep a tight limit");
});

test("secrets are caught by prefix", () => {
  for (const s of ["sk-ant-api03-" + "a".repeat(30), "apify_api_" + "B".repeat(30), "sb_secret_" + "c".repeat(20),
    "ghp_" + "d".repeat(36), "github_pat_" + "e".repeat(60), "-----BEGIN " + "PRIVATE KEY-----"]) {
    assert.ok(problemsFor(file("site/config.js", `const k = "${s}";`)).length, s.slice(0, 12));
  }
});

test("a service-role JWT is blocked, the public anon key is not", () => {
  assert.ok(problemsFor(file("site/config.js", `key = "${jwt({ role: "service_role", iss: "supabase" })}"`)).length);
  assert.deepEqual(problemsFor(file("site/config.js", `key = "${jwt({ role: "anon", iss: "supabase" })}"`)), []);
});
