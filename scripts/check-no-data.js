#!/usr/bin/env node
// Blocks personal data, scraped data and secrets from entering this public repository.
//
// The repo, its Pages site, Actions logs and Actions artifacts are all public. Testers' saves,
// scraped captions and media, dossiers, eval sets, labels and grades live only in Supabase.
// This check runs in CI on every pull request and push, over every tracked file.
//
//   node scripts/check-no-data.js          check the files git tracks (and staged ones)
//
// A false alarm is fixed by narrowing a rule or adding a reasoned entry to ALLOW, never by
// deleting the check.

import { execFileSync } from "node:child_process";
import { readFileSync, statSync } from "node:fs";
import { fileURLToPath } from "node:url";

const MAX_BYTES = 512 * 1024;

// Files that look like data but are not personal: each entry says why.
export const ALLOW = [
  { pattern: /^site\/icons\/[a-z0-9-]+\.png$/, why: "app icons" },
  { pattern: /^jobs\/ingest\/test\/fixtures\/[a-z0-9_.-]+\.json$/i, why: "scraper fixtures from public test accounts, no commenter handles" },
  // Until phase 1 step 3 the Pages app commits share requests here (links only). Step 3 moves
  // sharing to POST /share in Supabase and deletes this folder and this entry.
  { pattern: /^requests\/[A-Za-z0-9_.-]+\.(json|md)$/, why: "share requests until step 3", maxBytes: 16 * 1024 },
];

const DATA_EXTENSIONS = new Set([
  "db", "sqlite", "sqlite3", "duckdb", "parquet", "arrow", "feather", "csv", "tsv", "jsonl", "ndjson",
  "zip", "gz", "tgz", "tar", "7z", "har", "pdf",
  "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "tiff",
  "mp4", "mov", "webm", "mkv", "m4v", "m4a", "mp3", "wav", "ogg",
]);

// Folders that only ever hold data.
const DATA_DIRS = [/^data\//, /(^|\/)store\//, /^eval\/(sets|cases|labels|grades|results|runs)\//, /^supabase\/\.(temp|branches)\//];

// File names used by the platforms' own data exports.
const EXPORT_NAMES = [
  /(^|\/)saved_(posts|collections)\.(json|html)$/i, /(^|\/)liked_posts\.(json|html)$/i,
  /(^|\/)personal_information\.(json|html)$/i, /(^|\/)user_data(_tiktok)?\.json$/i,
  /(^|\/)saved places\.json$/i, /(^|\/)your_instagram_activity\//i, /(^|\/)your_facebook_activity\//i,
];

// Secrets by their published prefixes.
const SECRET_PATTERNS = [
  [/sk-ant-[A-Za-z0-9_-]{20,}/, "an Anthropic API key"],
  [/apify_api_[A-Za-z0-9]{20,}/, "an Apify token"],
  [/sb_secret_[A-Za-z0-9_-]{16,}/, "a Supabase secret key"],
  [/\b(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{30,}/, "a GitHub token"],
  [/github_pat_[A-Za-z0-9_]{40,}/, "a GitHub token"],
  [/-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----/, "a private key"],
];

// Markers inside files that only a data export or a scrape would contain.
const DATA_MARKERS = [
  [/"string_map_data"\s*:/, "an Instagram data export"],
  [/"string_list_data"\s*:/, "an Instagram data export"],
];

const JWT = /eyJ[A-Za-z0-9_-]{8,}\.(eyJ[A-Za-z0-9_-]{8,})\.[A-Za-z0-9_-]{8,}/g;

function base64urlJson(s) {
  try {
    const b64 = s.replace(/-/g, "+").replace(/_/g, "/").padEnd(Math.ceil(s.length / 4) * 4, "=");
    return JSON.parse(atob(b64));
  } catch {
    return null;
  }
}

const extOf = (path) => (/\.([A-Za-z0-9]+)$/.exec(path)?.[1] ?? "").toLowerCase();
const baseOf = (path) => path.split("/").at(-1);

/**
 * Find problems in a list of files.
 * @param {{path: string, size: number, text: () => string | null}[]} files
 * @returns {{path: string, problem: string}[]}
 */
export function findProblems(files) {
  const problems = [];
  const flag = (path, problem) => problems.push({ path, problem });
  for (const f of files) {
    const path = f.path.replace(/\\/g, "/");
    const allow = ALLOW.find((a) => a.pattern.test(path));
    const base = baseOf(path);

    if (/^\.env(\..+)?$/.test(base) && base !== ".env.example") flag(path, "an environment file, which holds secrets");
    if (!allow) {
      if (DATA_EXTENSIONS.has(extOf(path))) flag(path, `a .${extOf(path)} file, which usually holds data or media`);
      if (DATA_DIRS.some((r) => r.test(path))) flag(path, "a file in a data folder");
      if (EXPORT_NAMES.some((r) => r.test(path))) flag(path, "a file named like a platform data export");
    }
    const limit = allow?.maxBytes ?? (allow ? Infinity : MAX_BYTES);
    if (f.size > limit) flag(path, `${Math.round(f.size / 1024)} KB, over the ${Math.round(limit / 1024)} KB limit for this path`);

    if (f.size > 4 * 1024 * 1024) continue; // too big to scan; already flagged above unless allowed
    const text = f.text();
    if (text == null) continue;
    for (const [re, what] of SECRET_PATTERNS) if (re.test(text)) flag(path, `contains what looks like ${what}`);
    for (const [re, what] of DATA_MARKERS) if (re.test(text)) flag(path, `contains what looks like ${what}`);
    for (const m of text.matchAll(JWT)) {
      const payload = base64urlJson(m[1]);
      if (payload && payload.role && payload.role !== "anon") flag(path, `contains a ${payload.role} JWT; only the public anon key may be committed`);
    }
  }
  return problems;
}

function trackedFiles() {
  const out = execFileSync("git", ["ls-files", "-z", "--cached"], { encoding: "utf8" });
  return out.split("\0").filter(Boolean).flatMap((path) => {
    let size;
    try {
      size = statSync(path).size; // a file deleted in the working tree but still tracked is skipped
    } catch {
      return [];
    }
    return [{
      path,
      size,
      text: () => {
        const buf = readFileSync(path);
        return buf.subarray(0, 8000).includes(0) ? null : buf.toString("utf8"); // skip binaries
      },
    }];
  });
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const files = trackedFiles();
  const problems = findProblems(files);
  if (problems.length) {
    console.error(`Found ${problems.length} problem(s). This repo is public: data and secrets live in Supabase and GitHub secrets only.`);
    for (const p of problems) console.error(`  ${p.path}: ${p.problem}`);
    process.exit(1);
  }
  console.log(`No data or secrets found in ${files.length} tracked files.`);
}
