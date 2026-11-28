-- The job queue and spend ledger, called the way jobs call them: as service_role.
begin;
create extension if not exists pgtap with schema extensions;
select plan(28);

set local role service_role;

-- Queueing is idempotent while a job is active.
select ok(public.enqueue_job('ingest', 'k1') is not null, 'enqueue returns an id');
select is(public.enqueue_job('ingest', 'k1'), (select id from public.jobs where key = 'k1'), 'the same job queued twice keeps one row');
select is((select count(*) from public.jobs where key = 'k1'), 1::bigint, 'still one row');
select isnt(public.enqueue_job('match', 'k1'), (select id from public.jobs where kind = 'ingest' and key = 'k1'), 'another kind with the same key is separate work');

-- Claiming.
select is((select count(*) from public.claim_jobs('ingest', 'w1', 10)), 1::bigint, 'w1 claims the ready ingest job');
select is((select status || ' ' || attempts || ' ' || locked_by from public.jobs where kind = 'ingest' and key = 'k1'), 'running 1 w1',
  'the job is running, attempt 1, held by w1');
select is((select count(*) from public.claim_jobs('ingest', 'w2', 10)), 0::bigint, 'a running job with a fresh lease is not claimed again');
select is(public.enqueue_job('ingest', 'k1'), (select id from public.jobs where kind = 'ingest' and key = 'k1'), 'queueing it again while running is a no-op');
select throws_ok($$ select * from public.claim_jobs('ingest', '  ') $$, '22023', null, 'a claim needs a worker name');

-- Finishing.
select is(public.finish_job((select id from public.jobs where kind = 'ingest' and key = 'k1'), 'w2'), false, 'only the holder can finish a job');
select is(public.finish_job((select id from public.jobs where kind = 'ingest' and key = 'k1'), 'w1', 0.25), true, 'the holder finishes it');
select is((select status || ' ' || cost_usd from public.jobs where kind = 'ingest' and key = 'k1'), 'done 0.2500', 'done, with its cost');
select ok(public.enqueue_job('ingest', 'k1') <> (select id from public.jobs where kind = 'ingest' and key = 'k1' and status = 'done'),
  'the same work can be queued again once the first run is done');

-- Retries with growing waits, then failure.
select public.enqueue_job('embed', 'k2');
select * from public.claim_jobs('embed', 'w1');
select is(public.fail_job((select id from public.jobs where key = 'k2'), 'w1', 'timeout'), 'queued', 'a first failure queues a retry');
select is((select run_after from public.jobs where key = 'k2'), now() + interval '1 minute', 'the first retry waits 1 minute');
select is((select count(*) from public.claim_jobs('embed', 'w1')), 0::bigint, 'a job waiting for its retry is not claimed early');
update public.jobs set run_after = now() - interval '1 second' where key = 'k2';
select * from public.claim_jobs('embed', 'w1');
select is(public.fail_job((select id from public.jobs where key = 'k2'), 'w1', 'timeout again'), 'queued', 'a second failure queues another retry');
select is((select run_after from public.jobs where key = 'k2'), now() + interval '4 minutes', 'the second retry waits 4 minutes');
update public.jobs set run_after = now() - interval '1 second', attempts = 4 where key = 'k2';
select * from public.claim_jobs('embed', 'w1');
select is(public.fail_job((select id from public.jobs where key = 'k2'), 'w1', 'final error'), 'failed', 'the fifth failure stops the job');
select is((select last_error from public.jobs where key = 'k2'), 'final error', 'the error is kept');
select ok((select finished_at is not null from public.jobs where key = 'k2'), 'a failed job records when it stopped');
select is(public.fail_job((select id from public.jobs where key = 'k2'), 'w1', 'late'), null, 'a job no longer held cannot be failed again');

-- A dead worker's job is picked up after its lease runs out.
select public.enqueue_job('frames', 'k3');
select * from public.claim_jobs('frames', 'w1');
update public.jobs set locked_at = now() - interval '20 minutes' where key = 'k3';
select is((select locked_by || ' ' || attempts from public.claim_jobs('frames', 'w2')), 'w2 2', 'w2 takes over an expired lease as attempt 2');
select is(public.finish_job((select id from public.jobs where key = 'k3'), 'w1'), false, 'the dead worker can no longer finish it');
update public.jobs set locked_at = now() - interval '20 minutes', attempts = 5 where key = 'k3';
select is((select count(*) from public.claim_jobs('frames', 'w3')), 0::bigint, 'an expired lease on the final attempt is not retried');
select is((select status from public.jobs where key = 'k3'), 'failed', 'it is failed instead');

-- Spend against the phase 1 limit.
reset role;
insert into public.spend (service, usd, at) values ('apify', 99.00, '2026-11-01'); -- before the limit started: not counted
set local role service_role;
insert into public.spend (service, usd) values ('anthropic', 100.00), ('voyage', 25.50);
select is((select spent_usd from public.spend_status()), 125.50::numeric, 'spend counts every service since the limit started');
select is((select remaining_usd from public.spend_status()), 424.50::numeric, 'remaining is the $550 phase 1 limit minus spend');

select * from finish();
rollback;
