-- Punch fan game: public leaderboard + messages.
-- Run once in the Supabase SQL editor (idempotent).
-- Visitors (anon key) may only READ runs and ADD new runs; they cannot edit or delete.
-- The owner deletes unwanted rows in the Table editor (service role bypasses RLS).

create table if not exists public.punch_runs (
  id         uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  name       text not null check (char_length(btrim(name)) between 1 and 24),
  message    text check (message is null or char_length(btrim(message)) between 1 and 280),
  time_ms    integer not null check (time_ms between 20000 and 7200000),  -- a real run takes 20 s+
  lights     smallint not null default 0 check (lights between 0 and 29),
  hugs       integer not null default 0 check (hugs between 0 and 100000),
  lang       text not null default 'pt' check (lang in ('pt', 'en'))
);

create index if not exists punch_runs_fastest on public.punch_runs (time_ms, lights desc, created_at);
create index if not exists punch_runs_first   on public.punch_runs (created_at);

alter table public.punch_runs enable row level security;

-- Column-level grants: clients cannot choose id or created_at.
revoke all on public.punch_runs from anon, authenticated;
grant select on public.punch_runs to anon, authenticated;
grant insert (name, message, time_ms, lights, hugs, lang) on public.punch_runs to anon, authenticated;

drop policy if exists "punch: read runs" on public.punch_runs;
create policy "punch: read runs" on public.punch_runs
  for select to anon, authenticated using (true);

drop policy if exists "punch: add run" on public.punch_runs;
create policy "punch: add run" on public.punch_runs
  for insert to anon, authenticated with check (true);
