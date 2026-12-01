create table public.mira_history_settings (
  singleton boolean primary key default true check (singleton),
  watch_limit integer not null default 45 check (watch_limit between 0 and 45),
  frame_limit integer not null default 6 check (frame_limit between 0 and 6),
  summary_limit integer not null default 1 check (summary_limit between 0 and 1)
);

insert into public.mira_history_settings default values;

create table public.mira_history_jobs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  creator_id uuid not null references public.creators(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  instagram_id text not null,
  decision text not null check (decision in ('pending', 'allowed', 'declined')),
  consent_version integer check (consent_version = 1),
  consented_at timestamptz,
  niche text not null default '',
  pool_approved_at timestamptz,
  stage text not null default 'posts'
    check (stage in ('posts', 'insights', 'comments', 'rank', 'niche', 'watch', 'summary', 'complete')),
  run_kind text not null default 'initial' check (run_kind in ('initial', 'daily', 'weekly')),
  run_id uuid not null default gen_random_uuid(),
  run_started_at timestamptz not null default now(),
  last_daily_at timestamptz,
  last_weekly_at timestamptz,
  next_step_at timestamptz not null default now(),
  lease_id uuid,
  lease_until timestamptz,
  failures integer not null default 0,
  processed integer not null default 0 check (processed >= 0),
  total integer not null default 0 check (total >= processed),
  comments_missing boolean not null default false,
  comments_checked_at timestamptz,
  watch_count integer not null default 0 check (watch_count between 0 and 45),
  summary_count integer not null default 0 check (summary_count between 0 and 1),
  work jsonb not null default '{}',
  issue text,
  unique (workspace_id, creator_id, instagram_id),
  check ((decision = 'allowed') = (consent_version is not null and consented_at is not null)),
  check ((lease_id is null) = (lease_until is null))
);

create index mira_history_jobs_due on public.mira_history_jobs (next_step_at)
  where decision = 'allowed';

create table public.mira_history_posts (
  job_id uuid not null references public.mira_history_jobs(id) on delete cascade,
  post_id text not null,
  posted_at timestamptz not null,
  discovered_run uuid not null,
  post jsonb not null,
  insights_run uuid,
  comments_run uuid,
  comments text[] not null default '{}',
  primary key (job_id, post_id)
);

create index mira_history_posts_date on public.mira_history_posts (job_id, posted_at desc);

create table public.mira_history_notes (
  job_id uuid not null references public.mira_history_jobs(id) on delete cascade,
  reel_key text not null,
  source text not null check (source in ('own', 'niche')),
  run_id uuid not null,
  note jsonb not null,
  created_at timestamptz not null default now(),
  primary key (job_id, reel_key)
);

create table public.mira_history_niche_pool (
  job_id uuid not null references public.mira_history_jobs(id) on delete cascade,
  position integer not null check (position between 0 and 29),
  handle text not null check (handle ~ '^[a-zA-Z0-9_.]{1,30}$'),
  primary key (job_id, position),
  unique (job_id, handle)
);

create table public.mira_history_brand_summaries (
  job_id uuid primary key references public.mira_history_jobs(id) on delete cascade,
  points jsonb not null check (jsonb_typeof(points) = 'array' and jsonb_array_length(points) between 3 and 6),
  revision integer not null default 1,
  edited_at timestamptz,
  updated_at timestamptz not null default now()
);

alter table public.mira_history_settings enable row level security;
alter table public.mira_history_jobs enable row level security;
alter table public.mira_history_posts enable row level security;
alter table public.mira_history_notes enable row level security;
alter table public.mira_history_niche_pool enable row level security;
alter table public.mira_history_brand_summaries enable row level security;

revoke all on public.mira_history_settings, public.mira_history_jobs, public.mira_history_posts,
  public.mira_history_notes, public.mira_history_niche_pool, public.mira_history_brand_summaries
  from public, anon, authenticated;
grant select, insert, update, delete on public.mira_history_settings, public.mira_history_jobs,
  public.mira_history_posts, public.mira_history_notes, public.mira_history_niche_pool,
  public.mira_history_brand_summaries to service_role;

create function public.mira_history_decide(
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
    case when p_decision = 'allowed' then 1 end,
    case when p_decision = 'allowed' then clock_timestamp() end, p_niche)
  on conflict (workspace_id, creator_id, instagram_id) do nothing;
  select * into strict target from public.mira_history_jobs
    where workspace_id = p_workspace and creator_id = p_creator and instagram_id = p_instagram
    for update;
  if target.decision = p_decision then return; end if;
  update public.mira_history_jobs set
    decision = p_decision,
    member_id = p_member,
    consent_version = case when p_decision = 'allowed' then 1 end,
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

create function public.mira_history_pause(p_workspace uuid, p_creator uuid)
returns void language plpgsql set search_path = '' as $$
begin
  update public.mira_history_jobs set decision = 'pending', consent_version = null,
      consented_at = null, lease_id = null, lease_until = null
    where workspace_id = p_workspace and creator_id = p_creator and decision = 'allowed';
  update public.mira_history_posts as posts set comments = '{}'
    from public.mira_history_jobs as jobs
    where jobs.id = posts.job_id and jobs.workspace_id = p_workspace and jobs.creator_id = p_creator
      and jobs.decision <> 'allowed' and cardinality(posts.comments) > 0;
end;
$$;

create function public.mira_history_store_comments(p_id uuid, p_lease uuid, p_run uuid, p_rows jsonb)
returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs
    where id = p_id and lease_id = p_lease and lease_until > clock_timestamp()
      and run_id = p_run and decision = 'allowed' and stage = 'comments' for update;
  if not found then return; end if;
  update public.mira_history_posts as posts
    set comments = incoming.comments, comments_run = p_run
    from jsonb_to_recordset(p_rows) as incoming(post_id text, comments text[])
    where posts.job_id = p_id and posts.post_id = incoming.post_id and posts.discovered_run = p_run;
end;
$$;

create function public.mira_history_claim(p_id uuid)
returns setof public.mira_history_jobs language sql set search_path = '' as $$
  update public.mira_history_jobs set
    lease_id = gen_random_uuid(),
    lease_until = clock_timestamp() + interval '180 seconds'
  where id = p_id
    and decision = 'allowed' and consent_version = 1
    and next_step_at <= clock_timestamp()
    and (lease_until is null or lease_until <= clock_timestamp())
  returning *;
$$;

create function public.mira_history_approve_pool(p_id uuid, p_handles text[])
returns boolean language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs where id = p_id and decision = 'allowed'
    and pool_approved_at is null for update;
  if not found or coalesce(cardinality(p_handles), 0) not between 1 and 30 then return false; end if;
  insert into public.mira_history_niche_pool (job_id, position, handle)
    select p_id, ordinality - 1, handle
    from unnest(p_handles) with ordinality as pool(handle, ordinality);
  update public.mira_history_jobs set pool_approved_at = clock_timestamp(),
    next_step_at = clock_timestamp(), last_weekly_at = null where id = p_id;
  return true;
end;
$$;

create function public.mira_history_save_note(
  p_id uuid, p_lease uuid, p_run uuid, p_key text, p_source text, p_note jsonb
) returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs
    where id = p_id and lease_id = p_lease and lease_until > clock_timestamp()
      and run_id = p_run and decision = 'allowed' and stage = 'watch' for update;
  if not found then return; end if;
  insert into public.mira_history_notes (job_id, reel_key, source, run_id, note)
    values (p_id, p_key, p_source, p_run, p_note)
  on conflict (job_id, reel_key) do nothing;
end;
$$;

create function public.mira_history_publish_summary(
  p_id uuid, p_lease uuid, p_run uuid, p_points jsonb
) returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs
    where id = p_id and lease_id = p_lease and lease_until > clock_timestamp()
      and run_id = p_run and decision = 'allowed' and stage = 'summary'
      and summary_count = 1 for update;
  if not found then return; end if;
  insert into public.mira_history_brand_summaries (job_id, points) values (p_id, p_points)
  on conflict (job_id) do update
    set points = excluded.points, revision = mira_history_brand_summaries.revision + 1,
      updated_at = clock_timestamp()
    where mira_history_brand_summaries.edited_at is null;
end;
$$;

create function public.mira_history_edit_summary(
  p_id uuid, p_revision integer, p_index integer, p_text text
) returns boolean language plpgsql set search_path = '' as $$
begin
  perform 1 from public.mira_history_jobs where id = p_id and decision = 'allowed' for update;
  if not found then return false; end if;
  update public.mira_history_brand_summaries
    set points = jsonb_set(points, array[p_index::text, 'text'], to_jsonb(p_text), false),
      revision = revision + 1, updated_at = clock_timestamp(), edited_at = clock_timestamp()
    where job_id = p_id and revision = p_revision and p_index >= 0 and p_index < jsonb_array_length(points);
  return found;
end;
$$;

revoke all on function public.mira_history_decide(uuid, uuid, uuid, text, text, text),
  public.mira_history_pause(uuid, uuid), public.mira_history_store_comments(uuid, uuid, uuid, jsonb),
  public.mira_history_claim(uuid), public.mira_history_approve_pool(uuid, text[]),
  public.mira_history_save_note(uuid, uuid, uuid, text, text, jsonb),
  public.mira_history_publish_summary(uuid, uuid, uuid, jsonb),
  public.mira_history_edit_summary(uuid, integer, integer, text) from public, anon, authenticated;
grant execute on function public.mira_history_decide(uuid, uuid, uuid, text, text, text),
  public.mira_history_pause(uuid, uuid), public.mira_history_store_comments(uuid, uuid, uuid, jsonb),
  public.mira_history_claim(uuid), public.mira_history_approve_pool(uuid, text[]),
  public.mira_history_save_note(uuid, uuid, uuid, text, text, jsonb),
  public.mira_history_publish_summary(uuid, uuid, uuid, jsonb),
  public.mira_history_edit_summary(uuid, integer, integer, text) to service_role;
