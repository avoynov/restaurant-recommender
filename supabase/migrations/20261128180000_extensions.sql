-- Extensions used across the schema (technical spec, "Database schema").
-- Supabase keeps extensions in their own schema so they stay out of the public API.
--   vector   pgvector: halfvec columns and HNSW indexes for aspects, photos and frames
--   postgis  geography points and distances for places, home and work areas
--   pg_trgm  fuzzy name matching when linking posts to places
create extension if not exists vector with schema extensions;
create extension if not exists postgis with schema extensions;
create extension if not exists pg_trgm with schema extensions;

-- GraphQL is on by default in hosted Supabase projects but not in the local stack. Turning it on
-- here keeps local and CI the same as Test and Production, so the API access tests cover it too.
create extension if not exists pg_graphql;
