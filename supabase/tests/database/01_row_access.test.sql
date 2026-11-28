-- What each API role can actually read and write, with real rows in every table.
-- anon is the public key with nobody signed in; authenticated is a signed-in tester.
begin;
create extension if not exists pgtap with schema extensions;
select plan(59);

-- ---- fixtures (as the table owner) -----------------------------------------------------------
insert into auth.users (id, email, aud, role, raw_user_meta_data) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'a@example.test', 'authenticated', 'authenticated', '{"full_name": "Tester A"}'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'b@example.test', 'authenticated', 'authenticated', '{"full_name": "Tester B"}');

insert into public.places (id, fsq_id, name, location) values
  ('11111111-0000-4000-8000-000000000001', 'test-fsq-1', 'Test Place', extensions.st_point(-0.1, 51.5, 4326)::extensions.geography);
insert into public.place_aliases (platform, external_id, place_id) values
  ('instagram', 'loc-1', '11111111-0000-4000-8000-000000000001');
insert into public.sources (id, platform, platform_id, caption, place_id, match_method) values
  ('22222222-0000-4000-8000-000000000001', 'instagram', 'SHORTCODE1', 'a private caption', '11111111-0000-4000-8000-000000000001', 'handle');
insert into public.media (id, source_id, place_id, kind, storage_path) values
  ('33333333-0000-4000-8000-000000000001', '22222222-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000001', 'photo', 'media/test/1.jpg');
insert into public.media_vectors (media_id, place_id, embedding, embed_model) values
  ('33333333-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000001',
   array_fill(0.01::real, array[1024])::extensions.halfvec(1024), 'test-model');
insert into public.dossiers (id, place_id, taxonomy_version, prompt_version, model, evidence_pack, status, is_current) values
  ('44444444-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000001', '1.0', 'p1', 'claude-opus-5-5', '{"P1": "media"}', 'valid', true);
insert into public.facet_values (place_id, tag, value, confidence, evidence, dossier_id) values
  ('11111111-0000-4000-8000-000000000001', 'atmos.candlelit', 0.75, 0.6, '{P1}', '44444444-0000-4000-8000-000000000001');
insert into public.aspects (place_id, dossier_id, text, strength, confidence, evidence) values
  ('11111111-0000-4000-8000-000000000001', '44444444-0000-4000-8000-000000000001', 'Candles in wine bottles on every table', 0.75, 0.6, '{P1}');
insert into public.events (user_id, kind, source_id, occurred_at, date_source) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'save', '22222222-0000-4000-8000-000000000001', '2026-01-01', 'export'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'save', '22222222-0000-4000-8000-000000000001', '2026-02-01', 'export'),
  ('bbbbbbbb-0000-4000-8000-000000000002', 'open', null, '2026-02-02', 'app');
select public.enqueue_job('ingest', 'https://www.instagram.com/p/SHORTCODE1/');
insert into public.spend (service, usd) values ('apify', 0.01);
insert into eval.sets (id, kind) values ('D50-test', 'D50');
insert into eval.cases (id, set_id, place_id, user_id) values
  ('55555555-0000-4000-8000-000000000001', 'D50-test', '11111111-0000-4000-8000-000000000001', 'aaaaaaaa-0000-4000-8000-000000000001');
insert into eval.labels (case_id, item, labeller, verdict) values
  ('55555555-0000-4000-8000-000000000001', 'atmos.candlelit', 'aaaaaaaa-0000-4000-8000-000000000001', 'right');
insert into eval.grades (case_id, place_id, grader, grade) values
  ('55555555-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000001', 'tester-a', 3);
insert into eval.runs (id) values ('66666666-0000-4000-8000-000000000001');
insert into eval.run_cases (run_id, case_id, status) values
  ('66666666-0000-4000-8000-000000000001', '55555555-0000-4000-8000-000000000001', 'ok');
insert into eval.looks (set_id, purpose) values ('D50-test', 'gate');

select ok(exists (select 1 from public.users where id = 'aaaaaaaa-0000-4000-8000-000000000001' and display_name = 'Tester A'),
  'signing up creates a users row with the display name');

-- ---- anon: nothing at all --------------------------------------------------------------------
set local role anon;
select set_config('request.jwt.claims', '{"role": "anon"}', true);

select throws_ok(format('select * from %s', t), '42501', null, format('anon cannot read %s', t))
from unnest(array['public.places', 'public.place_aliases', 'public.sources', 'public.media', 'public.media_vectors',
  'public.dossiers', 'public.facet_values', 'public.aspects', 'public.users', 'public.events', 'public.jobs',
  'public.spend', 'public.spend_limits', 'eval.sets', 'eval.cases', 'eval.labels', 'eval.grades', 'eval.runs',
  'eval.run_cases', 'eval.looks']) t;

select throws_ok($$ insert into public.events (user_id, kind, occurred_at) values ('aaaaaaaa-0000-4000-8000-000000000001', 'open', now()) $$,
  '42501', null, 'anon cannot add events');
select throws_ok($$ select * from public.claim_jobs('ingest', 'anon') $$, '42501', null, 'anon cannot claim jobs');
select throws_ok($$ select * from public.spend_status() $$, '42501', null, 'anon cannot read spend');

-- ---- tester A --------------------------------------------------------------------------------
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub": "aaaaaaaa-0000-4000-8000-000000000001", "role": "authenticated"}', true);

select ok((select count(*) from public.places) >= 1, 'a signed-in user reads places');
select is((select count(*) from public.facet_values where place_id = '11111111-0000-4000-8000-000000000001'), 1::bigint,
  'a signed-in user reads facet values');
select is((select count(*) from public.aspects where place_id = '11111111-0000-4000-8000-000000000001'), 1::bigint,
  'a signed-in user reads aspects');

select throws_ok(format('select * from %s', t), '42501', null, format('a signed-in user cannot read %s', t))
from unnest(array['public.place_aliases', 'public.sources', 'public.media', 'public.media_vectors', 'public.dossiers',
  'public.jobs', 'public.spend', 'public.spend_limits', 'eval.sets', 'eval.cases', 'eval.labels', 'eval.grades',
  'eval.runs', 'eval.run_cases', 'eval.looks']) t;

select is(array(select id from public.users), array['aaaaaaaa-0000-4000-8000-000000000001'::uuid],
  'a user sees only their own users row');
select is(array(select occurred_at::date::text from public.events order by occurred_at), array['2026-01-01'],
  'a user sees only their own events');

select lives_ok($$ insert into public.events (user_id, kind, occurred_at) values ('aaaaaaaa-0000-4000-8000-000000000001', 'open', now()) $$,
  'a user adds an event of their own');
select throws_ok($$ insert into public.events (user_id, kind, occurred_at) values ('bbbbbbbb-0000-4000-8000-000000000002', 'open', now()) $$,
  '42501', null, 'a user cannot add an event for someone else');
select throws_ok($$ insert into public.events (user_id, kind, occurred_at, created_at) values ('aaaaaaaa-0000-4000-8000-000000000001', 'open', now(), '2020-01-01') $$,
  '42501', null, 'a user cannot set when an event was recorded');
select throws_ok($$ update public.events set kind = 'dismiss' $$, '42501', null, 'a user cannot change events');
select throws_ok($$ delete from public.events $$, '42501', null, 'a user cannot delete events');

select lives_ok($$ update public.users set display_name = 'A again', safer_bolder = 0.8 $$, 'a user updates their own settings');
select is((select display_name from public.users), 'A again', 'the update landed on their own row');
select throws_ok($$ update public.users set id = gen_random_uuid() $$, '42501', null, 'a user cannot change their id');
select throws_ok($$ insert into public.users (id) values (gen_random_uuid()) $$, '42501', null, 'a user cannot create users rows');
select throws_ok($$ update public.places set name = 'x' $$, '42501', null, 'a user cannot change places');
select throws_ok($$ insert into public.facet_values (place_id, tag, value, confidence, dossier_id)
  values ('11111111-0000-4000-8000-000000000001', 'atmos.cosy', 1, 0.9, '44444444-0000-4000-8000-000000000001') $$,
  '42501', null, 'a user cannot write facet values');
select throws_ok($$ select * from public.claim_jobs('ingest', 'user') $$, '42501', null, 'a user cannot claim jobs');
select throws_ok($$ select public.enqueue_job('ingest', 'x') $$, '42501', null, 'a user cannot queue jobs');

-- ---- tester B --------------------------------------------------------------------------------
select set_config('request.jwt.claims', '{"sub": "bbbbbbbb-0000-4000-8000-000000000002", "role": "authenticated"}', true);
select is((select count(*) from public.events), 2::bigint, 'tester B sees their own two events and none of A''s');
update public.users set display_name = 'B tried' where id = 'aaaaaaaa-0000-4000-8000-000000000001';

reset role;
select is((select display_name from public.users where id = 'aaaaaaaa-0000-4000-8000-000000000001'), 'A again',
  'tester B cannot change tester A''s row');

select * from finish();
rollback;
