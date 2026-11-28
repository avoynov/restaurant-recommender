-- The job queue and the spend ledger (technical spec, "Background jobs"; build plan, "Costs").
-- Jobs and Edge Functions only: no API role but service_role can touch anything here.

-- ---- jobs ------------------------------------------------------------------------------------
-- A plain table, no extra service. Workers claim work with for update skip locked, so two runs
-- never take the same job, and a partial unique index stops the same work being queued twice.
create table public.jobs (
  id            bigint generated always as identity primary key,
  kind          text not null check (kind ~ '^[a-z][a-z0-9_]*$'),   -- ingest, match, frames, dossier, embed, ...
  key           text not null check (key <> ''),                    -- e.g. a URL or place id
  payload       jsonb,
  status        text not null default 'queued' check (status in ('queued', 'running', 'done', 'failed')),
  attempts      integer not null default 0 check (attempts >= 0),
  max_attempts  integer not null default 5 check (max_attempts > 0),  -- added: 5 tries, then failed
  run_after     timestamptz not null default now(),
  locked_by     text,                                                 -- added: which worker holds it
  locked_at     timestamptz,                                          -- added: a lease, so a dead worker's job is retried
  last_error    text,
  cost_usd      numeric(10, 4) not null default 0 check (cost_usd >= 0),  -- added
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),                   -- added
  finished_at   timestamptz,                                          -- added
  constraint jobs_running_is_locked check ((status = 'running') = (locked_by is not null and locked_at is not null))
);
create unique index jobs_one_active_idx on public.jobs (kind, key) where status in ('queued', 'running');
create index jobs_ready_idx on public.jobs (kind, run_after) where status = 'queued';
create index jobs_running_idx on public.jobs (kind, locked_at) where status = 'running';
create trigger jobs_updated_at before update on public.jobs
  for each row execute function private.set_updated_at();

-- Queue a job unless the same (kind, key) is already queued or running. Returns the job's id.
create function public.enqueue_job(p_kind text, p_key text, p_payload jsonb default null, p_run_after timestamptz default now())
returns bigint language plpgsql set search_path = '' as $$
declare
  v_id bigint;
begin
  insert into public.jobs (kind, key, payload, run_after)
  values (p_kind, p_key, p_payload, coalesce(p_run_after, now()))
  on conflict (kind, key) where status in ('queued', 'running') do nothing
  returning id into v_id;
  if v_id is null then
    select id into v_id from public.jobs
    where kind = p_kind and key = p_key and status in ('queued', 'running');
  end if;
  return v_id;
end;
$$;

-- Claim up to p_limit ready jobs of one kind for one worker. A running job whose lease ran out
-- (its worker died) is claimed again, or failed if it has used all its attempts.
create function public.claim_jobs(p_kind text, p_worker text, p_limit integer default 1, p_lease interval default interval '15 minutes')
returns setof public.jobs language plpgsql set search_path = '' as $$
begin
  if coalesce(btrim(p_worker), '') = '' then
    raise exception 'claim_jobs needs a worker name' using errcode = 'invalid_parameter_value';
  end if;

  update public.jobs
  set status = 'failed', locked_by = null, locked_at = null, finished_at = now(),
      last_error = coalesce(last_error || E'\n', '') || 'lease expired on the final attempt'
  where kind = p_kind and status = 'running' and locked_at < now() - p_lease and attempts >= max_attempts;

  return query
  with picked as (
    select j.id from public.jobs j
    where j.kind = p_kind
      and ((j.status = 'queued' and j.run_after <= now())
        or (j.status = 'running' and j.locked_at < now() - p_lease))
    order by j.run_after, j.id
    limit greatest(p_limit, 0)
    for update skip locked
  )
  update public.jobs j
  set status = 'running', attempts = j.attempts + 1, locked_by = p_worker, locked_at = now()
  from picked
  where j.id = picked.id
  returning j.*;
end;
$$;

-- Mark a claimed job done. Only the worker holding it can, so a worker whose lease expired
-- can't overwrite the run that took over. Returns whether it did.
create function public.finish_job(p_id bigint, p_worker text, p_cost_usd numeric default 0)
returns boolean language plpgsql set search_path = '' as $$
begin
  update public.jobs
  set status = 'done', locked_by = null, locked_at = null, finished_at = now(),
      cost_usd = cost_usd + coalesce(p_cost_usd, 0)
  where id = p_id and status = 'running' and locked_by = p_worker;
  return found;
end;
$$;

-- Record a failed attempt. Retries wait 1, 4, 16, 64 minutes (capped at 6 hours); after
-- max_attempts the job stops as failed with the error kept. Returns the new status, or null if
-- the worker no longer holds the job.
create function public.fail_job(p_id bigint, p_worker text, p_error text, p_cost_usd numeric default 0)
returns text language plpgsql set search_path = '' as $$
declare
  v_status text;
begin
  update public.jobs
  set status     = case when attempts >= max_attempts then 'failed' else 'queued' end,
      run_after  = case when attempts >= max_attempts then run_after
                        else now() + least(interval '1 minute' * power(4, greatest(attempts - 1, 0)), interval '6 hours') end,
      finished_at = case when attempts >= max_attempts then now() end,
      locked_by  = null,
      locked_at  = null,
      last_error = left(coalesce(p_error, 'unknown error'), 4000),
      cost_usd   = cost_usd + coalesce(p_cost_usd, 0)
  where id = p_id and status = 'running' and locked_by = p_worker
  returning status into v_status;
  return v_status;
end;
$$;

-- ---- spend -----------------------------------------------------------------------------------
-- One ledger for every paid service, so jobs can stop before the phase limit is passed.
create table public.spend (
  id        bigint generated always as identity primary key,
  at        timestamptz not null default now(),
  service   text not null check (service in ('apify', 'anthropic', 'voyage', 'supabase', 'other')),
  usd       numeric(10, 4) not null check (usd >= 0),
  job_id    bigint references public.jobs on delete set null,
  job_kind  text,
  units     jsonb check (units is null or jsonb_typeof(units) = 'object'),  -- e.g. {"input_tokens": 41000}
  note      text
);
create index spend_at_idx on public.spend (at);

-- Spending limits. Raising one is Voynov's decision: change the row, never the jobs.
create table public.spend_limits (
  name        text primary key,
  usd         numeric(10, 2) not null check (usd > 0),
  since       timestamptz not null,
  note        text,
  updated_at  timestamptz not null default now()
);
create trigger spend_limits_updated_at before update on public.spend_limits
  for each row execute function private.set_updated_at();
insert into public.spend_limits (name, usd, since, note) values
  ('phase1', 550, '2026-11-28T00:00:00Z', 'Phase 1 estimate of about $460 plus about 20%, from the build plan');

-- Where a limit stands. Jobs call this before spending and stop when remaining_usd <= 0.
create function public.spend_status(p_limit text default 'phase1')
returns table (limit_usd numeric, spent_usd numeric, remaining_usd numeric)
language sql stable set search_path = '' as $$
  select l.usd, coalesce(s.total, 0), l.usd - coalesce(s.total, 0)
  from public.spend_limits l
  left join lateral (select sum(usd) as total from public.spend where at >= l.since) s on true
  where l.name = p_limit;
$$;

-- ---- access ----------------------------------------------------------------------------------
alter table public.jobs         enable row level security;
alter table public.spend        enable row level security;
alter table public.spend_limits enable row level security;

revoke all on function public.enqueue_job(text, text, jsonb, timestamptz) from public, anon, authenticated;
revoke all on function public.claim_jobs(text, text, integer, interval) from public, anon, authenticated;
revoke all on function public.finish_job(bigint, text, numeric) from public, anon, authenticated;
revoke all on function public.fail_job(bigint, text, text, numeric) from public, anon, authenticated;
revoke all on function public.spend_status(text) from public, anon, authenticated;
grant execute on function public.enqueue_job(text, text, jsonb, timestamptz) to service_role;
grant execute on function public.claim_jobs(text, text, integer, interval) to service_role;
grant execute on function public.finish_job(bigint, text, numeric) to service_role;
grant execute on function public.fail_job(bigint, text, text, numeric) to service_role;
grant execute on function public.spend_status(text) to service_role;
