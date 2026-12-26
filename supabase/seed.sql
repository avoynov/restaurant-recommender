-- Local development only: three made-up places so the app and queries have something to show.
-- Never applied to the Test or Production projects. No real people, posts or places.
insert into public.places (id, fsq_id, name, location, address, category, price_band, provisional) values
  ('00000000-0000-4000-8000-000000000001', 'seed-kvevri-ember', 'Kvevri & Ember (made up)',
   extensions.st_point(-0.0553, 51.5450, 4326)::extensions.geography, '1 Example Street, London E8', 'Georgian restaurant', 2, false),
  ('00000000-0000-4000-8000-000000000002', 'seed-lantern-noodle', 'Lantern Noodle Bar (made up)',
   extensions.st_point(-0.1337, 51.5136, 4326)::extensions.geography, '2 Example Street, London W1', 'Noodle bar', 1, false),
  ('00000000-0000-4000-8000-000000000003', null, 'Provisional Supper Club (made up)',
   extensions.st_point(-0.1007, 51.4613, 4326)::extensions.geography, null, 'Supper club', 3, true)
on conflict (id) do nothing;
