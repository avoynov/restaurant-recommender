-- Rules the data must keep, whoever writes it.
begin;
create extension if not exists pgtap with schema extensions;
select plan(22);

insert into auth.users (id, email, aud, role) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'a@example.test', 'authenticated', 'authenticated');
insert into public.places (id, fsq_id, name, location) values
  ('11111111-0000-4000-8000-000000000001', 'test-fsq-1', 'Test Place', extensions.st_point(-0.1, 51.5, 4326)::extensions.geography);
insert into public.sources (id, platform, platform_id) values
  ('22222222-0000-4000-8000-000000000001', 'instagram', 'SHORTCODE1');

-- Events: append-only, deduplicated, dated.
insert into public.events (user_id, kind, source_id, occurred_at, date_source, dedupe_key) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'save', '22222222-0000-4000-8000-000000000001', '2025-06-01', 'export', 'export:instagram:SHORTCODE1');
select throws_ok($$ update public.events set kind = 'dismiss' $$, '23001', null, 'events cannot be changed, even by the owner role');
select throws_ok($$ insert into public.events (user_id, kind, source_id, occurred_at, date_source, dedupe_key) values
  ('aaaaaaaa-0000-4000-8000-000000000001', 'save', '22222222-0000-4000-8000-000000000001', '2025-06-01', 'export', 'export:instagram:SHORTCODE1') $$,
  '23505', null, 'uploading the same export twice adds nothing');
select throws_ok($$ insert into public.events (user_id, kind, occurred_at) values ('aaaaaaaa-0000-4000-8000-000000000001', 'save', now()) $$,
  '23514', null, 'a save must point at a post or a place');
select throws_ok($$ insert into public.events (user_id, kind) values ('aaaaaaaa-0000-4000-8000-000000000001', 'open') $$,
  '23502', null, 'every event says when it happened');
select throws_ok($$ insert into public.events (user_id, kind, occurred_at, date_source) values ('aaaaaaaa-0000-4000-8000-000000000001', 'open', now(), 'guess') $$,
  '23514', null, 'date_source is one of app, export, post_date, first_seen');
select is((select occurred_at::date::text from public.events), '2025-06-01', 'an imported save keeps its saved-on date');

-- Deleting an account deletes everything tied to it.
delete from auth.users where id = 'aaaaaaaa-0000-4000-8000-000000000001';
select is((select count(*) from public.users), 0::bigint, 'deleting the account deletes the users row');
select is((select count(*) from public.events), 0::bigint, 'and every event');

-- Places.
select throws_ok($$ insert into public.places (name, location) values ('No id', extensions.st_point(0, 51, 4326)::extensions.geography) $$,
  '23514', null, 'a place needs a Foursquare ID unless it is provisional');
select lives_ok($$ insert into public.places (name, location, provisional) values ('Pop-up', extensions.st_point(0, 51, 4326)::extensions.geography, true) $$,
  'a provisional place may have no Foursquare ID');
select throws_ok($$ insert into public.places (fsq_id, name, location, instagram_handle) values ('x', 'X', extensions.st_point(0, 51, 4326)::extensions.geography, '@Some.Place') $$,
  '23514', null, 'Instagram handles are stored lower case without @');

-- Dossiers: one current per place, and only a valid real build can be current.
insert into public.dossiers (id, place_id, taxonomy_version, prompt_version, model, evidence_pack, status, is_current) values
  ('44444444-0000-4000-8000-000000000001', '11111111-0000-4000-8000-000000000001', '1.0', 'p1', 'm', '{}', 'valid', true);
select throws_ok($$ insert into public.dossiers (place_id, taxonomy_version, prompt_version, model, evidence_pack, status, is_current)
  values ('11111111-0000-4000-8000-000000000001', '1.0', 'p1', 'm', '{}', 'valid', true) $$, '23505', null, 'only one current dossier per place');
select throws_ok($$ insert into public.dossiers (place_id, taxonomy_version, prompt_version, model, evidence_pack, is_current)
  values ('11111111-0000-4000-8000-000000000001', '1.0', 'p1', 'm', '{}', true) $$, '23514', null, 'a pending dossier cannot be current');
select throws_ok($$ insert into public.dossiers (place_id, taxonomy_version, prompt_version, model, evidence_pack, status, variant, is_current)
  values ('11111111-0000-4000-8000-000000000001', '1.0', 'p1', 'm', '{}', 'valid', 'R20', true) $$, '23514', null, 'an eval rebuild cannot become current');

-- Facet values and aspects.
select throws_ok($$ insert into public.facet_values (place_id, tag, value, confidence, dossier_id)
  values ('11111111-0000-4000-8000-000000000001', 'atmos.cosy', 1.5, 0.6, '44444444-0000-4000-8000-000000000001') $$, '23514', null, 'facet values stay between 0 and 1');
select throws_ok($$ insert into public.facet_values (place_id, tag, value, confidence, dossier_id)
  values ('11111111-0000-4000-8000-000000000001', 'vibes.cosy', 1, 0.6, '44444444-0000-4000-8000-000000000001') $$, '23514', null, 'facet tags belong to one of the six groups');
select throws_ok($$ insert into public.facet_values (place_id, tag, value, dossier_id)
  values ('11111111-0000-4000-8000-000000000001', 'atmos.cosy', 1, '44444444-0000-4000-8000-000000000001') $$, '23514', null, 'a known value carries a confidence');
select lives_ok($$ insert into public.facet_values (place_id, tag, value, dossier_id)
  values ('11111111-0000-4000-8000-000000000001', 'format.byob', null, '44444444-0000-4000-8000-000000000001') $$, 'unknown is stored as null');
select throws_ok($$ insert into public.aspects (place_id, dossier_id, text, strength)
  values ('11111111-0000-4000-8000-000000000001', '44444444-0000-4000-8000-000000000001', 'Tiny', 0.1) $$, '23514', null, 'aspect strength is 0.25 to 1');

-- Media and sources.
select throws_ok($$ insert into public.media (source_id, kind, storage_path, frame_ms)
  values ('22222222-0000-4000-8000-000000000001', 'photo', 'a.jpg', 1000) $$, '23514', null, 'only frames carry a frame time');
select throws_ok($$ insert into public.sources (platform, platform_id) values ('myspace', 'x') $$, '23514', null, 'sources come from known platforms');
select throws_ok($$ update public.sources set place_id = '11111111-0000-4000-8000-000000000001' $$, '23514', null, 'a matched source records how it was matched');

select * from finish();
rollback;
