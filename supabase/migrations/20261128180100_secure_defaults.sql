-- Safe defaults for everything that follows (technical spec, "Access rules").
--
-- Supabase grants anon and authenticated full rights on every new table, sequence and function in
-- public. Row-level security would still filter rows, but a forgotten policy would leave a table
-- open to the world. From here on nothing in public is reachable through the API unless a
-- migration grants it on purpose.
--
-- Postgres also lets PUBLIC execute every new function, and that default can only be changed for
-- all schemas at once, which would also strip rights from extensions installed later. So each
-- function in public revokes execute from public, anon and authenticated itself, and a database
-- test fails if any function there is callable by anon or authenticated.
-- service_role keeps its rights: jobs and Edge Functions use it, and it bypasses row-level security.
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated;

-- Helpers that must never be called over the API: trigger functions and security definer code.
-- This schema is not in the API's exposed schemas, and no API role may use it.
create schema private;
revoke all on schema private from public;
comment on schema private is 'Trigger and helper functions. Never exposed through the API.';

create function private.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- For append-only tables. Rows can still be deleted (account deletion cascades), never changed.
create function private.forbid_update() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception '% is append-only: add a new row instead of changing one', tg_table_name
    using errcode = 'restrict_violation';
end;
$$;

-- Trigger functions run whatever role fires the trigger; nobody needs to call them directly.
revoke all on function private.set_updated_at() from public, anon, authenticated;
revoke all on function private.forbid_update() from public, anon, authenticated;
