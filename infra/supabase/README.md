# Supabase — Punch leaderboard

The fan game at `/punch/` (`web/projects/shell/public/punch/index.html`) keeps its leaderboard and
players' messages in a free Supabase project.

1. Create a project at supabase.com (free plan).
2. SQL editor → paste `punch.sql` → Run. It creates `public.punch_runs` with row-level security:
   visitors can read and insert, never update or delete.
3. Project Settings → API keys: copy the **Project URL** and the **publishable** key
   (`sb_publishable_…`, or the legacy `anon` key). Both are public by design — never use the
   `secret` / `service_role` key in the page.
4. Put them in `SUPABASE_URL` and `SUPABASE_KEY` at the top of the game's ranking section.

Messages are published immediately, without a filter (owner's choice). To remove one: Table editor
→ `punch_runs` → delete the row.

Note: the run time is measured in the browser, so a determined player could fake it. The table
rejects impossible times (< 20 s); this is a fan game, not a competition with prizes.
