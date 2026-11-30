create function public.mira_history_apply_choice(
  p_workspace uuid, p_creator uuid, p_member uuid, p_instagram text, p_version timestamptz,
  p_action text, p_niche text, p_handles text[], p_revision integer, p_index integer, p_text text
) returns boolean language plpgsql set search_path = '' as $$
declare
  target uuid;
begin
  perform 1 from public.creator_instagram_connections
    where workspace_id = p_workspace and creator_id = p_creator and ig_user_id = p_instagram
      and connected_at = p_version and revoked_at is null
      and (token_expires_at is null or token_expires_at > clock_timestamp())
      and account_type in ('business', 'media_creator') for share;
  if not found then return false; end if;
  if p_action in ('allow', 'decline') then
    perform public.mira_history_decide_v2(p_workspace, p_creator, p_member, p_instagram,
      case when p_action = 'allow' then 'allowed' else 'declined' end, p_niche);
    return true;
  end if;
  select id into target from public.mira_history_jobs
    where workspace_id = p_workspace and creator_id = p_creator and instagram_id = p_instagram
      and decision = 'allowed' and consent_version = 2 for update;
  if not found then return false; end if;
  if p_action = 'change' then
    return public.mira_history_edit_summary(target, p_revision, p_index, p_text);
  elsif p_action = 'approvePool' then
    if exists (select 1 from public.mira_history_jobs where id = target and pool_approved_at is not null) then
      return p_handles = (select array_agg(handle order by position)
        from public.mira_history_niche_pool where job_id = target);
    end if;
    return public.mira_history_approve_pool(target, p_handles);
  end if;
  return false;
end;
$$;

create function public.mira_history_connect(
  p_workspace uuid, p_creator uuid, p_instagram text, p_username text, p_account_type text,
  p_access_token text, p_expires timestamptz
) returns void language plpgsql set search_path = '' as $$
begin
  insert into public.creator_instagram_connections (
    workspace_id, creator_id, ig_user_id, username, account_type, access_token, token_expires_at, scopes
  ) values (p_workspace, p_creator, p_instagram, p_username, p_account_type, p_access_token, p_expires,
    'instagram_basic,instagram_manage_insights')
  on conflict (workspace_id, creator_id) do update set
    ig_user_id = excluded.ig_user_id, username = excluded.username, account_type = excluded.account_type,
    access_token = excluded.access_token, token_expires_at = excluded.token_expires_at,
    scopes = excluded.scopes, connected_at = clock_timestamp(), revoked_at = null;

  update public.mira_history_jobs set decision = 'pending', consent_version = null, consented_at = null,
      lease_id = null, lease_until = null
    where workspace_id = p_workspace and creator_id = p_creator and instagram_id <> p_instagram and decision = 'allowed';
  update public.mira_history_posts as posts set comments = '{}'
    from public.mira_history_jobs as jobs where jobs.id = posts.job_id and jobs.workspace_id = p_workspace
      and jobs.creator_id = p_creator and jobs.decision <> 'allowed' and cardinality(posts.comments) > 0;
  update public.mira_history_jobs set comments_checked_at = null, next_step_at = clock_timestamp(), issue = null
    where workspace_id = p_workspace and creator_id = p_creator and instagram_id = p_instagram
      and decision = 'allowed' and (comments_missing or issue = 'instagram_reconnect');
end;
$$;

create function public.mira_history_disconnect(p_workspace uuid, p_creator uuid)
returns void language plpgsql set search_path = '' as $$
begin
  update public.creator_instagram_connections set revoked_at = clock_timestamp(), access_token = ''
    where workspace_id = p_workspace and creator_id = p_creator and revoked_at is null;
  perform public.mira_history_pause(p_workspace, p_creator);
end;
$$;

alter table public.mira_history_jobs add column watch_ticket uuid;
update public.mira_history_jobs set watch_ticket = run_id;
alter table public.mira_history_jobs alter column watch_ticket set not null;

create function public.mira_history_rotate_ticket() returns trigger language plpgsql set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    new.watch_ticket := new.run_id;
  elsif old.decision is distinct from new.decision or old.run_id is distinct from new.run_id then
    new.watch_ticket := gen_random_uuid();
  end if;
  return new;
end;
$$;

create trigger mira_history_rotate_ticket before insert or update of decision, run_id on public.mira_history_jobs
  for each row execute function public.mira_history_rotate_ticket();

create function public.mira_history_claim_phone_reel(p_id uuid, p_ticket uuid, p_index integer)
returns setof public.mira_history_jobs language sql set search_path = '' as $$
  update public.mira_history_jobs set lease_id = gen_random_uuid(),
    lease_until = clock_timestamp() + interval '180 seconds'
  where id = p_id and watch_ticket = p_ticket and watch_pending and watch_processed = p_index
    and decision = 'allowed' and consent_version = 2 and issue is distinct from 'instagram_reconnect'
    and (lease_until is null or lease_until <= clock_timestamp())
  returning *;
$$;

create function public.mira_history_store_posts(
  p_id uuid, p_lease uuid, p_run uuid, p_stage text, p_posts jsonb
) returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs where id = p_id and run_id = p_run and lease_id = p_lease
    and lease_until > clock_timestamp() and decision = 'allowed' and consent_version = 2 and stage = p_stage for update;
  if not found then return; end if;
  if p_stage = 'posts' then
    insert into public.mira_history_posts as saved (job_id, post_id, posted_at, discovered_run, post)
      select p_id, item ->> 'id', (item ->> 'timestamp')::timestamptz, p_run, item
      from jsonb_array_elements(p_posts) as item
      on conflict (job_id, post_id) do update set
        posted_at = excluded.posted_at, discovered_run = p_run,
        post = excluded.post || jsonb_build_object('durationSeconds',
          coalesce(nullif(saved.post -> 'durationSeconds', 'null'), excluded.post -> 'durationSeconds'));
  elsif p_stage = 'insights' then
    update public.mira_history_posts as posts set post = item, insights_run = p_run
      from jsonb_array_elements(p_posts) as item
      where posts.job_id = p_id and posts.post_id = item ->> 'id' and posts.discovered_run = p_run;
  end if;
end;
$$;

drop function public.mira_history_reserve_reel(uuid, uuid, uuid, integer, boolean, boolean);

create function public.mira_history_reserve_reel(
  p_id uuid, p_lease uuid, p_run uuid, p_index integer, p_spend boolean, p_comments_missing boolean, p_frames integer default 0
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
      and p_frames between 0 and settings.frame_limit
      and p_spend is not null and (not p_spend or jobs.watch_count < settings.watch_limit)
    returning 1
  )
  select exists (select 1 from reserved);
$$;

create function public.mira_history_reserve_summary(p_id uuid, p_lease uuid, p_run uuid)
returns boolean language sql set search_path = '' as $$
  with reserved as (
    update public.mira_history_jobs as jobs set summary_count = jobs.summary_count + 1
    from public.mira_history_settings as settings
    where jobs.id = p_id and jobs.lease_id = p_lease and jobs.run_id = p_run
      and jobs.decision = 'allowed' and jobs.consent_version = 2 and jobs.stage = 'summary'
      and jobs.lease_until > clock_timestamp() and jobs.summary_count < settings.summary_limit
    returning 1
  )
  select exists (select 1 from reserved);
$$;

revoke all on function public.mira_history_apply_choice(uuid, uuid, uuid, text, timestamptz, text, text, text[], integer, integer, text),
  public.mira_history_connect(uuid, uuid, text, text, text, text, timestamptz),
  public.mira_history_rotate_ticket(), public.mira_history_claim_phone_reel(uuid, uuid, integer),
  public.mira_history_disconnect(uuid, uuid), public.mira_history_store_posts(uuid, uuid, uuid, text, jsonb),
  public.mira_history_reserve_reel(uuid, uuid, uuid, integer, boolean, boolean, integer),
  public.mira_history_reserve_summary(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function public.mira_history_apply_choice(uuid, uuid, uuid, text, timestamptz, text, text, text[], integer, integer, text),
  public.mira_history_connect(uuid, uuid, text, text, text, text, timestamptz),
  public.mira_history_rotate_ticket(), public.mira_history_claim_phone_reel(uuid, uuid, integer),
  public.mira_history_disconnect(uuid, uuid), public.mira_history_store_posts(uuid, uuid, uuid, text, jsonb),
  public.mira_history_reserve_reel(uuid, uuid, uuid, integer, boolean, boolean, integer),
  public.mira_history_reserve_summary(uuid, uuid, uuid) to service_role;
