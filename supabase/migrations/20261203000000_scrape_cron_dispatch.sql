-- Reliable scrape schedule.
--
-- GitHub Actions' own `schedule:` trigger is best-effort: on free runners the
-- 05/11/17 UTC runs regularly started 3-6 hours late or were dropped
-- entirely (e.g. nothing at all between 2026-12-02 08:29 and 2026-12-03),
-- so no digest e-mails went out. `workflow_dispatch` events are not dropped,
-- so the database now fires one at the scheduled times via pg_cron + pg_net.
-- The GitHub `schedule:` stays as a fallback; scrape.yml skips a scheduled
-- run when a scrape already ran in the last few hours.
--
-- Needs a GitHub token (fine-grained PAT, this repo only, "Actions: read and
-- write") stored in Vault under the name `github_dispatch_token`. It is NOT
-- created here, so it never lands in git — add it once in the SQL editor:
--
--   select vault.create_secret('<token>', 'github_dispatch_token');
--
-- Without it `dispatch_scrape_workflow()` raises and the cron run is logged
-- as failed in cron.job_run_details.

create extension if not exists pg_cron;
create extension if not exists pg_net;

create or replace function public.dispatch_scrape_workflow()
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  token text;
begin
  select decrypted_secret into token
  from vault.decrypted_secrets
  where name = 'github_dispatch_token'
  limit 1;

  if token is null or token = '' then
    raise exception 'vault secret github_dispatch_token is missing';
  end if;

  return net.http_post(
    url := 'https://api.github.com/repos/pmoravek188-bit/scrapping_auta/actions/workflows/scrape.yml/dispatches',
    headers := jsonb_build_object(
      'Authorization', 'Bearer ' || token,
      'Accept', 'application/vnd.github+json',
      'X-GitHub-Api-Version', '2022-11-28',
      'User-Agent', 'scrapping-auta-pg-cron',
      'Content-Type', 'application/json'
    ),
    body := jsonb_build_object('ref', 'claude/car-search-app-y4b753', 'inputs', jsonb_build_object())
  );
end;
$$;

-- Only the cron job (runs as postgres) may call it.
revoke all on function public.dispatch_scrape_workflow() from public, anon, authenticated;

-- Same times as scrape.yml's cron: 05:00, 11:00, 17:00 UTC.
select cron.unschedule('scrape-dispatch')
where exists (select 1 from cron.job where jobname = 'scrape-dispatch');

select cron.schedule(
  'scrape-dispatch',
  '0 5,11,17 * * *',
  $$select public.dispatch_scrape_workflow()$$
);
