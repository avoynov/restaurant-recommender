# CLAUDE.md

Read this first in any coding session on this repo, inside the project or not.

## What this is

A restaurant recommender for London. It builds a taste profile from what each person saves on
Instagram, TikTok, Facebook and Google Maps, describes every place with a dossier (180 facets, open
aspects, photo and frame vectors), and recommends a slate of three picks: two safe, one discovery.
Phase 1 builds the foundations: Supabase, every London food and drink place from Foursquare, testers'
saves linked to places, and dossiers with vectors, ending at the gate in the eval plan.

## Read before building, in this order

1. [Phase 1 build plan](https://claude.ai/artifact/3oxgQk2V89gr4164SqV7BC): the entry point, steps and "done when" checks
2. [Eval plan](https://claude.ai/artifact/BaiPny9U2FEeMsDe5jyEk7): test sets, metrics, gates
3. [Technical spec](https://claude.ai/artifact/LpMq5cDfxH6KLvmS9BhW6m): schema, jobs, API, access rules, Claude settings
4. [Facet taxonomy and dossier spec](https://claude.ai/artifact/NSju2uKzvWzo6N83JHwmvV): facets, aspects, extraction, validation
5. [Architecture](https://claude.ai/artifact/XsXgSAqjSVg15FXYoWBWGR): the reasons behind it all
6. [Embeddings research](https://claude.ai/artifact/C3XnfFoss9ziZLmRy6sm43): before touching vectors

The comments in each doc hold the questions and answers that shaped it.

**When docs disagree**, the more specific and more recent one wins: build plan, then eval plan,
technical spec, taxonomy spec, architecture. Flag the contradiction in a comment on the older doc and
fix it there, rather than guessing. Where the code deliberately differs from a doc, say so in a
comment next to the code and in the pull request.

## Standing rules

- **JavaScript only.** Node 22 for jobs and scripts, plain client-side JS in `site/`, TypeScript on Deno
  for Edge Functions. No Python. Prefer no dependencies; add one only when it clearly earns its place.
- **The repo is public.** No personal data, scraped data, dossiers, eval sets, labels, grades or keys in
  commits, Actions logs or Actions artifacts. Data lives in Supabase; keys live in GitHub and Supabase
  secrets. Logs print counts only. `scripts/check-no-data.js` enforces this in CI. Never weaken it to
  get a build green.
- **Claude models and effort** follow the technical spec's "Claude settings per call" table (Opus 5.5 by
  default). A cheaper model or lower effort comes in only if the eval shows no loss, and only with
  Voynov's OK.
- **Nothing irreversible without Voynov's OK**: deleting the `data` branch, changing production, bulk
  deletes, messages to testers, raising spend limits.
- **Every change is a pull request with tests.** Voynov reviews and merges.
- **Gates pass or fail on the eval plan's thresholds.** Only Voynov changes a threshold.
- **Spend**: every job records what it spends (Apify, Claude, Voyage) in the `spend` ledger and stops if
  phase 1 spend passes $550, until Voynov raises the limit.

## Layout

| Path | What it is |
|---|---|
| `site/` | The PWA on GitHub Pages (public). Gains Supabase sign-in in step 3 |
| `supabase/migrations/` | SQL, one file per change, applied in order. Never edit a merged migration; add a new one |
| `supabase/tests/database/` | pgTAP tests: schema, row-level security, grants, queue functions |
| `supabase/functions/` | Edge Functions (from step 3) |
| `supabase/seed.sql` | Made-up places for local work only |
| `jobs/ingest/` | Scrapers (Apify) for Instagram, TikTok, Facebook, Google Maps. Moves to Postgres in step 4 |
| `jobs/…` | Later steps: `places/`, `frames/`, `dossiers/`, `embed/`, `profiles/`, `concepts/`, `questions/` |
| `shared/` | Plain ES modules used by both Node jobs and Deno functions. No Node-only APIs |
| `taxonomy/v1.0.json` | The facet taxonomy, single source of truth. Prompt text and output-schema enums are generated from it |
| `eval/` | Eval code and labelling guides only, never eval data |
| `scripts/` | Repo checks run in CI |

## Database rules

- Row-level security is on for **every** table in `public`, `private` and `eval`. A test fails if one isn't.
- Grants are explicit. `anon` gets nothing. `authenticated` gets only what the technical spec's access
  table allows, and RLS narrows it to the user's own rows (`user_id = (select auth.uid())`). Everything
  else is `service_role` only, which jobs and Edge Functions use.
- The `eval` schema is never added to the API's exposed schemas.
- Functions in `public` are callable over the API, so each one revokes `execute` from `public`, `anon`
  and `authenticated` unless users are meant to call it. Trigger and helper functions live in `private`.
- `events` is append-only and is the source of truth for people. `occurred_at` is when it happened (an
  imported save keeps the platform's saved-on date); `created_at` is when we recorded it. Profiles and
  the hold-out test use `occurred_at`.
- Derived tables can be dropped and rebuilt. Bulk-load first, build HNSW indexes after.

## Running things

```bash
npm test                    # every unit test (shared/, jobs/ingest/, scripts/)
npm run check:data          # the public-repo data guard
npx supabase@2 --version    # the Supabase CLI (CI pins 2.122.1); needs Docker
npm run db:start            # local Postgres, auth and API
npm run db:reset            # apply every migration and seed.sql to an empty database
npm run db:test             # pgTAP tests
npm run db:lint             # plpgsql lint on our schemas
```

In a Claude cloud sandbox: start Docker with `dockerd &`; Node's `fetch` needs `NODE_USE_ENV_PROXY=1`
behind the proxy; ghcr.io image downloads may be blocked, in which case pull `supabase/<image>:<tag>`
from Docker Hub and tag it as `ghcr.io/supabase/<image>:<tag>`.

## Secrets (names only)

| Name | Where | Used by |
|---|---|---|
| `APIFY_TOKEN` | GitHub Actions | Ingest |
| `ANTHROPIC_API_KEY`, `VOYAGE_API_KEY` | GitHub Actions and Supabase function secrets | Jobs, Edge Functions |
| `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` | GitHub Actions | Jobs |
| `SUPABASE_DB_PASSWORD`, `SUPABASE_ACCESS_TOKEN` | GitHub Actions | `migrate.yml` (applies migrations to Test on merge) |
| `FSQ_TOKEN` | GitHub Actions | Foursquare import |

Repository variable `IG_MONTHLY_CAP_USD` caps Apify spend per month.

## Workflows

- `ci.yml`: unit tests, the data guard, and a local Supabase that applies every migration, lints, and runs the database tests.
- `migrate.yml`: on merge to `main`, applies migrations to the Supabase Test project (skips until its secrets exist).
- `ingest.yml`: the prototype's scrape-and-publish run. Replaced by the job runner in step 4.
