-- Dossiers, facet values and open aspects (technical spec, "Dossiers, facets and aspects";
-- taxonomy spec, "Output schema and validation").

-- ---- dossiers --------------------------------------------------------------------------------
-- A new dossier is written beside the old one and is_current switches in one transaction.
-- Differs from the spec: is_current defaults to false, because a partial unique index allows only
-- one current dossier per place and a new row must not take that slot before it is validated.
create table public.dossiers (
  id                uuid primary key default gen_random_uuid(),
  place_id          uuid not null references public.places on delete cascade,
  taxonomy_version  text not null check (taxonomy_version ~ '^\d+\.\d+$'),
  prompt_version    text not null,
  model             text not null,
  effort            text check (effort in ('low', 'medium', 'high', 'xhigh', 'max')),  -- added: the effort check
  variant           text,             -- added: null for a real build; eval rebuilds name theirs, e.g. 'R20', 'T30-thin'
  evidence_pack     jsonb not null,   -- P1, T3 ... mapped to media and source ids
  evidence_hash     text,             -- skips a rebuild when the pack hasn't changed
  batch_id          text,             -- added: the Message Batch it was sent in
  image_notes       jsonb,
  text_claims       jsonb,
  distinctive       text[],
  origin            jsonb,
  status            text not null default 'pending' check (status in ('pending', 'valid', 'flagged', 'failed')),
  flags             text[] not null default '{}',
  unexplained       text[] not null default '{}',  -- facets that moved with no new evidence behind them
  error             text,             -- added: why it failed
  cost_usd          numeric(8, 4) check (cost_usd >= 0),
  is_current        boolean not null default false,
  built_at          timestamptz not null default now(),
  constraint dossiers_current_is_valid check (not is_current or (status = 'valid' and variant is null))
);
comment on table public.dossiers is 'One Claude build of a place. Private: holds the evidence trail.';
create unique index dossiers_one_current_idx on public.dossiers (place_id) where is_current;
create index dossiers_place_idx on public.dossiers (place_id, built_at desc);
create index dossiers_pending_idx on public.dossiers (batch_id) where status = 'pending';

-- ---- facet_values ----------------------------------------------------------------------------
-- The current dossier's values, one row per tag. Scale 0..1 in steps of 0.25, flag 0 or 1,
-- null = unknown. Tag IDs come from taxonomy/vX.Y.json; the validator in shared/ checks them.
create table public.facet_values (
  place_id    uuid not null references public.places on delete cascade,
  tag         text not null check (tag ~ '^(food|origin|atmos|design|format|occasion)\.[a-z][a-z0-9_]*$'),
  value       real check (value between 0 and 1),
  confidence  real check (confidence between 0 and 1),
  evidence    text[] not null default '{}',
  dossier_id  uuid not null references public.dossiers on delete cascade,
  primary key (place_id, tag),
  constraint facet_values_known_has_confidence check (value is null or confidence is not null)
);
create index facet_values_tag_value_idx on public.facet_values (tag, value);
create index facet_values_dossier_idx on public.facet_values (dossier_id);

-- ---- aspects ---------------------------------------------------------------------------------
-- 20-60 open aspects per dossier. The HNSW index on embedding is built in step 9, after the load.
create table public.aspects (
  id            uuid primary key default gen_random_uuid(),
  place_id      uuid not null references public.places on delete cascade,
  dossier_id    uuid not null references public.dossiers on delete cascade,
  text          text not null check (btrim(text) <> '' and length(text) <= 400),
  kind          text check (kind in ('object', 'sensory', 'feeling', 'practice', 'people', 'moment')),
  facet_group   text check (facet_group in ('food', 'origin', 'atmos', 'design', 'format', 'occasion')),
  strength      real check (strength between 0.25 and 1),
  confidence    real check (confidence between 0 and 1),
  evidence      text[] not null default '{}',
  seen_or_read  text check (seen_or_read in ('seen', 'read', 'inferred')),
  embedding     extensions.halfvec(512),
  embed_model   text,
  created_at    timestamptz not null default now(),          -- added
  constraint aspects_embedding_has_model check (embedding is null or embed_model is not null)
);
create index aspects_place_idx on public.aspects (place_id);
create index aspects_dossier_idx on public.aspects (dossier_id);

-- ---- access ----------------------------------------------------------------------------------
-- facet_values and aspects: any signed-in user reads. dossiers: jobs and Edge Functions only.
alter table public.dossiers     enable row level security;
alter table public.facet_values enable row level security;
alter table public.aspects      enable row level security;

grant select on public.facet_values to authenticated;
create policy "Signed-in users read facet values" on public.facet_values
  for select to authenticated using (true);

grant select on public.aspects to authenticated;
create policy "Signed-in users read aspects" on public.aspects
  for select to authenticated using (true);
