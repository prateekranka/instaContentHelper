alter table public.mira_history_jobs
  drop constraint mira_history_jobs_consent_version_check,
  add column watch_processed integer not null default 0 check (watch_processed between 0 and 45),
  add column watch_total integer not null default 0 check (watch_total between watch_processed and 45),
  add column watch_pending boolean generated always as
    (stage = 'watch' and watch_processed < watch_total) stored;

update public.mira_history_posts
  set post = post - 'mediaURL' - 'coverURL'
  where post ?| array['mediaURL', 'coverURL'];

update public.mira_history_jobs
  set stage = case
      when stage = 'watch' and run_kind = 'daily' then 'rank'
      when stage = 'watch' then 'niche'
      else stage
    end,
    work = case
      when stage in ('watch', 'niche') then jsonb_build_object('own', coalesce(work -> 'own', '[]'::jsonb))
      else work - 'watchIndex'
    end
  where stage in ('watch', 'niche') or work ? 'watchIndex';

update public.mira_history_jobs
  set decision = 'pending', consent_version = null, consented_at = null,
    lease_id = null, lease_until = null
  where consent_version = 1;

update public.mira_history_posts as posts set comments = '{}'
  from public.mira_history_jobs as jobs
  where jobs.id = posts.job_id and jobs.decision <> 'allowed' and cardinality(posts.comments) > 0;

alter table public.mira_history_jobs
  add constraint mira_history_jobs_consent_version_check check (consent_version = 2);

drop function public.mira_history_decide(uuid, uuid, uuid, text, text, text);

create function public.mira_history_decide_v2(
  p_workspace uuid, p_creator uuid, p_member uuid, p_instagram text, p_decision text, p_niche text
) returns void language plpgsql set search_path = '' as $$
declare
  target public.mira_history_jobs;
begin
  if p_decision not in ('pending', 'allowed', 'declined') then
    raise exception 'invalid_history_decision';
  end if;
  insert into public.mira_history_jobs (workspace_id, creator_id, member_id, instagram_id, decision, consent_version, consented_at, niche)
  values (p_workspace, p_creator, p_member, p_instagram, p_decision,
    case when p_decision = 'allowed' then 2 end,
    case when p_decision = 'allowed' then clock_timestamp() end, p_niche)
  on conflict (workspace_id, creator_id, instagram_id) do nothing;
  select * into strict target from public.mira_history_jobs
    where workspace_id = p_workspace and creator_id = p_creator and instagram_id = p_instagram
    for update;
  if target.decision = p_decision then return; end if;
  update public.mira_history_jobs set
    decision = p_decision,
    member_id = p_member,
    consent_version = case when p_decision = 'allowed' then 2 end,
    consented_at = case when p_decision = 'allowed' then clock_timestamp() end,
    niche = case when p_niche <> '' then p_niche else niche end,
    lease_id = null, lease_until = null, next_step_at = clock_timestamp(),
    issue = null, failures = 0
    where id = target.id;
  if p_decision <> 'allowed' then
    update public.mira_history_posts set comments = '{}' where job_id = target.id and cardinality(comments) > 0;
  end if;
end;
$$;

create or replace function public.mira_history_claim(p_id uuid)
returns setof public.mira_history_jobs language sql set search_path = '' as $$
  update public.mira_history_jobs set
    lease_id = gen_random_uuid(),
    lease_until = clock_timestamp() + interval '180 seconds'
  where id = p_id and decision = 'allowed' and consent_version = 2
    and not watch_pending
    and next_step_at <= clock_timestamp()
    and (lease_until is null or lease_until <= clock_timestamp())
  returning *;
$$;

create function public.mira_history_claim_reel(p_id uuid, p_run uuid, p_index integer)
returns setof public.mira_history_jobs language sql set search_path = '' as $$
  update public.mira_history_jobs set
    lease_id = gen_random_uuid(),
    lease_until = clock_timestamp() + interval '180 seconds'
  where id = p_id and decision = 'allowed' and consent_version = 2
    and watch_pending and run_id = p_run and watch_processed = p_index
    and issue is distinct from 'instagram_reconnect'
    and (lease_until is null or lease_until <= clock_timestamp())
  returning *;
$$;

create function public.mira_history_reserve_reel(
  p_id uuid, p_lease uuid, p_run uuid, p_index integer, p_spend boolean, p_comments_missing boolean
) returns boolean language sql set search_path = '' as $$
  with reserved as (
    update public.mira_history_jobs as jobs set
      watch_processed = jobs.watch_processed + 1,
      watch_count = jobs.watch_count + p_spend::integer,
      next_step_at = clock_timestamp(),
      comments_missing = coalesce(p_comments_missing, jobs.comments_missing),
      comments_checked_at = case when p_comments_missing is null then jobs.comments_checked_at else clock_timestamp() end
    from public.mira_history_settings as settings
    where jobs.id = p_id and jobs.lease_id = p_lease and jobs.run_id = p_run
      and jobs.decision = 'allowed' and jobs.consent_version = 2 and jobs.watch_pending
      and jobs.watch_processed = p_index and jobs.lease_until > clock_timestamp()
      and p_spend is not null and (not p_spend or jobs.watch_count < settings.watch_limit)
    returning 1
  )
  select exists (select 1 from reserved);
$$;

revoke all on function public.mira_history_decide_v2(uuid, uuid, uuid, text, text, text),
  public.mira_history_claim_reel(uuid, uuid, integer),
  public.mira_history_reserve_reel(uuid, uuid, uuid, integer, boolean, boolean)
  from public, anon, authenticated;
grant execute on function public.mira_history_decide_v2(uuid, uuid, uuid, text, text, text),
  public.mira_history_claim_reel(uuid, uuid, integer),
  public.mira_history_reserve_reel(uuid, uuid, uuid, integer, boolean, boolean) to service_role;
