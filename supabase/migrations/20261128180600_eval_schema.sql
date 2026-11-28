-- The private eval schema (technical spec, "Eval (private schema)"; eval plan, "Test sets").
-- Test sets, labels, grades and results live here and nowhere else, because the repo, its logs
-- and its artifacts are public. The schema is not exposed through the API, no API role but
-- service_role may use it, and the request pipeline never reads it.

create schema eval;
revoke all on schema eval from public, anon, authenticated;
grant usage on schema eval to service_role;
comment on schema eval is 'Eval sets, labels, grades and runs. Private: never exposed through the API.';

-- A set is built once and only grows. A changed case gets a new ID, so old results stay comparable.
create table eval.sets (
  id         text primary key,                 -- e.g. 'D50-v1'
  kind       text not null,                    -- e.g. M100, D15, D50, R20, T30, H, Q50, N, S300
  version    integer not null default 1 check (version > 0),
  frozen_at  timestamptz,                      -- set before any dossier is built, so no one picks easy places
  notes      text,
  created_at timestamptz not null default now(),
  unique (kind, version)
);

create table eval.cases (
  id         uuid primary key default gen_random_uuid(),
  set_id     text not null references eval.sets on delete cascade,
  place_id   uuid references public.places on delete cascade,
  source_id  uuid references public.sources on delete cascade,
  user_id    uuid references public.users on delete cascade,  -- a tester's account deletion removes their cases
  request    text,
  payload    jsonb,
  split      text check (split in ('tuning', 'test')),
  created_at timestamptz not null default now()
);
create index cases_set_idx on eval.cases (set_id);
create index cases_place_idx on eval.cases (place_id) where place_id is not null;

-- People's dossier and match labels (D15, D50, M100).
create table eval.labels (
  case_id         uuid not null references eval.cases on delete cascade,
  item            text not null,                -- a facet tag, an aspect id, or 'match'
  labeller        uuid not null references public.users on delete cascade,
  verdict         text not null check (verdict in ('right', 'wrong', 'should_be_unknown', 'cant_tell')),
  chosen_place_id uuid references public.places on delete set null,  -- added: M100's right place when the match was wrong
  note            text,
  created_at      timestamptz not null default now(),
  primary key (case_id, item, labeller)
);

-- Pick grades on the 0-3 scale, reused across runs. A null grade is "don't know enough to say".
create table eval.grades (
  case_id     uuid not null references eval.cases on delete cascade,
  place_id    uuid not null references public.places on delete cascade,
  grader      text not null,                    -- a user id, or the Claude grader with its prompt version
  grade       smallint check (grade between 0 and 3),
  reason_true boolean,
  stretch     text check (stretch in ('fair', 'too_safe', 'too_far')),
  created_at  timestamptz not null default now(),
  primary key (case_id, place_id, grader)
);

create table eval.runs (
  id          uuid primary key default gen_random_uuid(),
  kind        text,                             -- added: quick, full, ablation, dossier_check, audit
  started_at  timestamptz not null default now(),
  finished_at timestamptz,                      -- added
  commit      text,
  settings    jsonb,                            -- model and effort per call
  versions    jsonb,                            -- taxonomy, concepts, embeddings
  summary     jsonb,                            -- for display only: headline numbers are recomputed from run_cases
  cost_usd    numeric(10, 4) check (cost_usd >= 0)
);

create table eval.run_cases (
  run_id   uuid not null references eval.runs on delete cascade,
  case_id  uuid not null references eval.cases on delete cascade,
  rep      smallint not null default 1 check (rep > 0),
  status   text not null check (status in ('ok', 'error')),  -- timeouts, rate limits and refusals are errors, not bad scores
  output   jsonb,
  scores   jsonb,
  primary key (run_id, case_id, rep)
);
create index run_cases_case_idx on eval.run_cases (case_id);

-- Added: every look at a gate set is logged, so tuning on a gate set by mistake is visible and
-- the set can be retired (eval plan, "Guarding against fooling ourselves").
create table eval.looks (
  id       bigint generated always as identity primary key,
  set_id   text not null references eval.sets on delete cascade,
  run_id   uuid references eval.runs on delete set null,
  at       timestamptz not null default now(),
  purpose  text not null check (purpose in ('gate', 'tuning', 'debug')),
  note     text
);
create index looks_set_idx on eval.looks (set_id, at);

-- Row-level security on as well, with no policies: belt and braces if a grant ever slips.
alter table eval.sets      enable row level security;
alter table eval.cases     enable row level security;
alter table eval.labels    enable row level security;
alter table eval.grades    enable row level security;
alter table eval.runs      enable row level security;
alter table eval.run_cases enable row level security;
alter table eval.looks     enable row level security;

grant all on all tables in schema eval to service_role;
grant all on all sequences in schema eval to service_role;
alter default privileges for role postgres in schema eval grant all on tables to service_role;
alter default privileges for role postgres in schema eval grant all on sequences to service_role;
