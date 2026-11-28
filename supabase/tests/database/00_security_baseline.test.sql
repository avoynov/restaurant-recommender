-- Rules that must hold for every object, including ones added by later migrations.
-- If one of these fails after a new migration, fix the migration, not the test.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

-- Row-level security is on for every table in our schemas.
select is_empty($$
  select format('%s.%s', n.nspname, c.relname)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private', 'eval') and c.relkind in ('r', 'p') and not c.relrowsecurity
$$, 'row-level security is enabled on every table in public, private and eval');

-- anon (the public key without a signed-in user) can touch no table at all.
select is_empty($$
  select format('%s.%s', n.nspname, c.relname)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private', 'eval') and c.relkind in ('r', 'p', 'v', 'm')
    and has_table_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
$$, 'anon has no privilege on any table');

select is_empty($$
  select format('%s.%s', n.nspname, c.relname)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname in ('public', 'private', 'eval') and c.relkind in ('r', 'p', 'v', 'm')
    and has_any_column_privilege('anon', c.oid, 'SELECT, INSERT, UPDATE, REFERENCES')
$$, 'anon has no column privilege on any table');

-- authenticated gets exactly what the technical spec's access table allows, and nothing else.
select is(array(
  select format('%s.%s %s', n.nspname, c.relname, p.priv)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) p(priv)
  where n.nspname in ('public', 'private', 'eval') and c.relkind in ('r', 'p', 'v', 'm')
    and has_table_privilege('authenticated', c.oid, p.priv)
  order by 1
), array[
  'public.aspects SELECT', 'public.events SELECT', 'public.facet_values SELECT', 'public.places SELECT', 'public.users SELECT'
]::text[], 'authenticated reads only places, facet values, aspects, and its own user row and events');

select is(array(
  select format('%s.%s %s', c.relname, a.attname, p.priv)
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
  cross join unnest(array['INSERT', 'UPDATE']) p(priv)
  where n.nspname in ('public', 'private', 'eval') and c.relkind = 'r'
    and has_column_privilege('authenticated', c.oid, a.attnum, p.priv)
  order by 1
), array[
  'events.date_source INSERT', 'events.dedupe_key INSERT', 'events.kind INSERT', 'events.occurred_at INSERT', 'events.payload INSERT', 'events.place_id INSERT', 'events.recommendation_id INSERT', 'events.source_id INSERT', 'events.user_id INSERT', 'users.budget_max UPDATE', 'users.dietary UPDATE', 'users.display_name UPDATE', 'users.home_area UPDATE', 'users.safer_bolder UPDATE', 'users.work_area UPDATE'
]::text[], 'authenticated writes only its own events and its own profile settings, column by column');

-- No function of ours is callable by anon or authenticated (schema usage and execute both needed).
select is_empty($$
  select format('%s.%s by %s', n.nspname, p.proname, r.role)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  cross join unnest(array['anon', 'authenticated']) r(role)
  where n.nspname in ('public', 'private', 'eval')
    and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
    and has_schema_privilege(r.role, n.oid, 'USAGE')
    and has_function_privilege(r.role, p.oid, 'EXECUTE')
$$, 'no function in public, private or eval is callable by anon or authenticated');

-- The private schemas are closed to API roles.
select ok(not has_schema_privilege('anon', 'eval', 'USAGE'), 'anon cannot use the eval schema');
select ok(not has_schema_privilege('authenticated', 'eval', 'USAGE'), 'authenticated cannot use the eval schema');
select ok(not has_schema_privilege('anon', 'private', 'USAGE'), 'anon cannot use the private schema');
select ok(not has_schema_privilege('authenticated', 'private', 'USAGE'), 'authenticated cannot use the private schema');

-- Security definer functions are the classic hole: only the sign-up trigger may be one.
select is(array(
  select format('%s.%s', n.nspname, p.proname)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private', 'eval') and p.prosecdef
  order by 1
), array[
  'private.handle_new_user'
]::text[], 'the only security definer function is the sign-up trigger');

-- Every function of ours pins its search_path, so a caller can't swap in their own objects.
select is_empty($$
  select format('%s.%s', n.nspname, p.proname)
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public', 'private', 'eval')
    and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
    and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')
$$, 'every function sets its search_path');

select * from finish();
rollback;
