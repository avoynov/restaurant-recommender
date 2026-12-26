-- Places and the evidence about them (technical spec, "Places and evidence").
-- Columns beyond the spec are marked "added": each one is needed by a phase 1 step.

-- ---- places ----------------------------------------------------------------------------------
-- One row per real place, keyed on its Foursquare ID. Provisional places come from posts that
-- matched nothing in Foursquare, and have no fsq_id until they are confirmed.
create table public.places (
  id                  uuid primary key default gen_random_uuid(),
  fsq_id              text unique,
  name                text not null check (btrim(name) <> ''),
  location            extensions.geography(point, 4326) not null,
  address             text,
  postcode            text,                                   -- added: area spread in the eval draw
  category            text,
  fsq_category_ids    text[] not null default '{}',           -- added: step 5 keeps food and drink categories
  price_band          smallint check (price_band between 1 and 4),
  website             text,
  phone               text,
  instagram_handle    text check (instagram_handle = lower(instagram_handle) and instagram_handle !~ '^@'),
  hours               jsonb,                                  -- null when unknown
  dietary             text[],                                 -- null when unknown
  is_chain            boolean,                                -- added: chains are flagged, not dropped
  chain_name          text,                                   -- added
  closed_at           date,
  provisional         boolean not null default false,
  evidence_changed_at timestamptz,                            -- set when new evidence links to the place
  created_at          timestamptz not null default now(),     -- added
  updated_at          timestamptz not null default now(),
  constraint places_fsq_or_provisional check (provisional or fsq_id is not null)
);
comment on table public.places is 'Every food and drink place we know. Facts only; judgements live in dossiers.';

create index places_location_idx on public.places using gist (location);
create index places_name_trgm_idx on public.places using gin (name extensions.gin_trgm_ops);
create index places_instagram_handle_idx on public.places (instagram_handle) where instagram_handle is not null;
create trigger places_updated_at before update on public.places
  for each row execute function private.set_updated_at();

-- ---- place_aliases ---------------------------------------------------------------------------
-- Remembered matches, so a later post with the same location ID links instantly.
create table public.place_aliases (
  platform     text not null,
  external_id  text not null,                                 -- e.g. an Instagram location id
  place_id     uuid not null references public.places on delete cascade,
  method       text,                                          -- added: how the first match was made
  created_at   timestamptz not null default now(),            -- added
  primary key (platform, external_id)
);
create index place_aliases_place_idx on public.place_aliases (place_id);

-- ---- sources ---------------------------------------------------------------------------------
-- One scraped item: a post, reel, review, menu page or web page. Commenter handles are never
-- stored; author_handle is the account that published the item itself.
create table public.sources (
  id              uuid primary key default gen_random_uuid(),
  platform        text not null check (platform in ('instagram', 'tiktok', 'facebook', 'google_maps', 'website', 'foursquare')),
  platform_id     text not null,                              -- e.g. an Instagram shortcode
  kind            text not null default 'post' check (kind in ('post', 'video', 'review', 'menu', 'webpage', 'listing')),  -- added
  url             text,
  author_handle   text,                                       -- added: needed to match by handle
  voice           text check (voice in ('owner', 'diner', 'listing')),
  posted_at       timestamptz,
  fetched_at      timestamptz not null default now(),
  caption         text,
  comments        jsonb check (comments is null or jsonb_typeof(comments) = 'array'),  -- top 50, no handles
  location_name   text,                                       -- added: the post's location tag
  location_point  extensions.geography(point, 4326),          -- added: for the 150 m location match
  location_ext_id text,                                       -- e.g. Instagram location id, remembered in place_aliases
  place_id        uuid references public.places on delete set null,
  match_method    text check (match_method in ('alias', 'handle', 'website', 'location', 'caption', 'claude', 'user')),
  match_score     real check (match_score between 0 and 1),
  matched_at      timestamptz,                                -- added
  duplicate_of    uuid references public.sources on delete set null,  -- a near-duplicate repost, found by phash
  schema_version  text,                                       -- added: the ingest record schema, e.g. 1.1
  created_at      timestamptz not null default now(),         -- added
  updated_at      timestamptz not null default now(),         -- added
  unique (platform, platform_id),
  constraint sources_not_own_duplicate check (duplicate_of is null or duplicate_of <> id),
  constraint sources_match_has_method check (place_id is null or match_method is not null)
);
comment on table public.sources is 'Scraped evidence. Private: read by jobs and Edge Functions only.';
create index sources_place_idx on public.sources (place_id) where place_id is not null;
create index sources_author_idx on public.sources (platform, author_handle) where author_handle is not null;
create index sources_location_ext_idx on public.sources (platform, location_ext_id) where location_ext_id is not null;
create trigger sources_updated_at before update on public.sources
  for each row execute function private.set_updated_at();

-- ---- media -----------------------------------------------------------------------------------
-- Photos, videos and frames, stored in a private Storage bucket. Frames point at their video.
create table public.media (
  id               uuid primary key default gen_random_uuid(),
  source_id        uuid not null references public.sources on delete cascade,
  place_id         uuid references public.places on delete set null,
  kind             text not null check (kind in ('photo', 'video', 'frame')),  -- video added: ingest keeps the MP4
  parent_media_id  uuid references public.media on delete cascade,             -- added: a frame's video
  position         smallint check (position >= 0),                            -- added: order in a carousel
  storage_path     text not null unique,                                       -- private Storage bucket
  content_type     text,                                                       -- added
  bytes            bigint check (bytes >= 0),                                  -- added: step 4 compares bytes
  sha256           text check (sha256 ~ '^[0-9a-f]{64}$'),                     -- added
  width            integer check (width > 0),                                  -- added
  height           integer check (height > 0),                                 -- added
  duration_ms      integer check (duration_ms >= 0),                           -- added: videos
  phash            bit(64),
  label            text check (label in ('interior', 'food', 'exterior', 'people', 'kitchen', 'text', 'junk')),
  production       text check (production in ('styled', 'casual')),            -- from the photo and frame pass
  frame_ms         integer check (frame_ms >= 0),                              -- frames only
  ocr_text         text,
  selected         boolean not null default false,
  created_at       timestamptz not null default now(),                         -- added
  constraint media_frame_fields check (kind = 'frame' or (frame_ms is null and parent_media_id is null))
);
comment on table public.media is 'Media files in private Storage. Shown only through signed links from an Edge Function.';
create index media_source_idx on public.media (source_id);
create index media_place_idx on public.media (place_id) where place_id is not null;
create index media_parent_idx on public.media (parent_media_id) where parent_media_id is not null;

-- ---- media_vectors ---------------------------------------------------------------------------
-- The HNSW index is built in step 9, after the bulk load, not here.
create table public.media_vectors (
  media_id     uuid primary key references public.media on delete cascade,
  place_id     uuid not null references public.places on delete cascade,
  embedding    extensions.halfvec(1024) not null,
  embed_model  text not null,
  created_at   timestamptz not null default now()             -- added
);
create index media_vectors_place_idx on public.media_vectors (place_id);

-- ---- access ----------------------------------------------------------------------------------
-- places: any signed-in user reads; only jobs write. Everything else here: jobs and Edge Functions
-- only (service_role). Row-level security is on everywhere, with no policy where no API role reads.
alter table public.places        enable row level security;
alter table public.place_aliases enable row level security;
alter table public.sources       enable row level security;
alter table public.media         enable row level security;
alter table public.media_vectors enable row level security;

grant select on public.places to authenticated;
create policy "Signed-in users read places" on public.places
  for select to authenticated using (true);
