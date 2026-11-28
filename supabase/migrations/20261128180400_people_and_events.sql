-- People and events (technical spec, "People and events").
-- The event log is the source of truth for people: profiles and the hold-out test are rebuilt
-- from it. Deleting an account deletes every row tied to it.

-- ---- users -----------------------------------------------------------------------------------
create table public.users (
  id            uuid primary key references auth.users on delete cascade,
  display_name  text check (length(display_name) <= 80),
  home_area     extensions.geography(point, 4326),
  work_area     extensions.geography(point, 4326),
  budget_max    smallint check (budget_max between 1 and 4),   -- a price band, as places.price_band
  dietary       text[],
  safer_bolder  real not null default 0.5 check (safer_bolder between 0 and 1),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()              -- added
);
comment on table public.users is 'One row per Supabase Auth user, created by a trigger on sign-up.';
create trigger users_updated_at before update on public.users
  for each row execute function private.set_updated_at();

-- A users row for every new sign-up. Security definer because the auth service inserts into
-- auth.users as its own role, which has no rights on public.users.
create function private.handle_new_user() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.users (id, display_name)
  values (new.id, left(coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name'), 80))
  on conflict (id) do nothing;
  return new;
end;
$$;
revoke all on function private.handle_new_user() from public, anon, authenticated;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_user();

-- ---- events ----------------------------------------------------------------------------------
create table public.events (
  id                 bigint generated always as identity primary key,
  user_id            uuid not null references public.users on delete cascade,
  kind               text not null check (kind in ('save', 'open', 'dismiss', 'shown', 'visit', 'answer', 'correction', 'setting')),
  place_id           uuid references public.places on delete set null,
  source_id          uuid references public.sources on delete set null,
  recommendation_id  uuid,
  payload            jsonb check (payload is null or jsonb_typeof(payload) = 'object'),  -- e.g. {"outcome":"loved"}
  occurred_at        timestamptz not null,   -- when it happened: for imported saves, the platform's saved-on date
  date_source        text not null default 'app' check (date_source in ('app', 'export', 'post_date', 'first_seen')),
                                             -- post_date and first_seen are stand-ins, flagged in the hold-out test
  dedupe_key         text,                   -- added: e.g. 'export:instagram:<shortcode>', so re-uploading an export adds nothing
  created_at         timestamptz not null default now(),  -- when we recorded it
  constraint events_save_has_target check (kind <> 'save' or source_id is not null or place_id is not null),
  constraint events_user_dedupe unique (user_id, dedupe_key)
);
comment on table public.events is 'Append-only log of what each person did. The source of truth for profiles.';
comment on column public.events.occurred_at is 'When it happened. Profiles, time scales and the hold-out split use this, never created_at.';
create index events_user_created_idx on public.events (user_id, created_at);
create index events_user_occurred_idx on public.events (user_id, occurred_at);
create index events_place_idx on public.events (place_id) where place_id is not null;
create index events_source_idx on public.events (source_id) where source_id is not null;
create trigger events_append_only before update on public.events
  for each row execute function private.forbid_update();

-- ---- access ----------------------------------------------------------------------------------
-- Each person reads and changes only their own row and events. Edge Functions write events with
-- the user's own token, so these rules still apply; the app never writes tables directly.
alter table public.users  enable row level security;
alter table public.events enable row level security;

grant select on public.users to authenticated;
grant update (display_name, home_area, work_area, budget_max, dietary, safer_bolder) on public.users to authenticated;
create policy "Users read their own row" on public.users
  for select to authenticated using (id = (select auth.uid()));
create policy "Users update their own row" on public.users
  for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

grant select on public.events to authenticated;
grant insert (user_id, kind, place_id, source_id, recommendation_id, payload, occurred_at, date_source, dedupe_key)
  on public.events to authenticated;
create policy "Users read their own events" on public.events
  for select to authenticated using (user_id = (select auth.uid()));
create policy "Users add their own events" on public.events
  for insert to authenticated with check (user_id = (select auth.uid()));
