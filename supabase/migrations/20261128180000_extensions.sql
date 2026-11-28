-- Extensions used across the schema (technical spec, "Database schema").
-- Supabase keeps extensions in their own schema so they stay out of the public API.
--   vector   pgvector: halfvec columns and HNSW indexes for aspects, photos and frames
--   postgis  geography points and distances for places, home and work areas
--   pg_trgm  fuzzy name matching when linking posts to places
create extension if not exists vector with schema extensions;
create extension if not exists postgis with schema extensions;
create extension if not exists pg_trgm with schema extensions;
