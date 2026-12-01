create or replace function public.mira_account_deletion_scope(p_members uuid[])
returns table (member_ids uuid[], owned_workspaces uuid[], shared_workspaces uuid[])
language sql stable security definer set search_path = '' as $$
  with mine as (
    select distinct m.id, m.workspace_id from public.members m where m.id = any(p_members)
  ), spaces as (
    select distinct mine.workspace_id from mine
  ), owned as (
    select spaces.workspace_id from spaces
    where not exists (
      select 1 from public.members other
      where other.workspace_id = spaces.workspace_id
        and other.status = 'active'
        and not (other.id = any(p_members))
    )
  )
  select
    coalesce((select array_agg(mine.id) from mine), '{}'::uuid[]),
    coalesce((select array_agg(owned.workspace_id) from owned), '{}'::uuid[]),
    coalesce((
      select array_agg(spaces.workspace_id) from spaces
      where not exists (select 1 from owned where owned.workspace_id = spaces.workspace_id)
    ), '{}'::uuid[])
$$;

create or replace function public.mira_account_deletion_paths(p_members uuid[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  scope record;
begin
  select * into scope from public.mira_account_deletion_scope(p_members);
  return jsonb_build_object(
    'shot_pictures', coalesce((
      select jsonb_agg(distinct picture.object_path)
      from public.mira_shot_pictures picture
      join public.mira_generation_jobs job on job.id = picture.job_id
      where job.workspace_id = any(scope.owned_workspaces)
        or job.member_id = any(scope.member_ids)
        or picture.member_id = any(scope.member_ids)
    ), '[]'::jsonb),
    'workspaces', to_jsonb(scope.owned_workspaces)
  );
end;
$$;

create or replace function public.mira_delete_account(p_members uuid[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  scope record;
  owned_members uuid[];
  doomed_jobs uuid[];
  member_id uuid;
begin
  if p_members is null or cardinality(p_members) = 0 then
    raise exception using errcode = '22023', message = 'mira_delete_account_members_required';
  end if;

  for member_id in select distinct m from unnest(p_members) m where m is not null order by 1 loop
    perform pg_advisory_xact_lock(hashtextextended(member_id::text, 0));
  end loop;

  select * into scope from public.mira_account_deletion_scope(p_members);
  if cardinality(scope.member_ids) = 0 then
    return jsonb_build_object('deleted', true, 'members', 0, 'workspaces', 0);
  end if;

  select coalesce(array_agg(m.id), '{}'::uuid[]) into owned_members
  from public.members m where m.workspace_id = any(scope.owned_workspaces);

  select coalesce(array_agg(job.id), '{}'::uuid[]) into doomed_jobs
  from public.mira_generation_jobs job
  where job.workspace_id = any(scope.owned_workspaces) or job.member_id = any(scope.member_ids);

  delete from public.mira_shot_pictures picture
  where picture.job_id = any(doomed_jobs)
    or picture.member_id = any(scope.member_ids)
    or picture.member_id = any(owned_members);
  delete from public.mira_job_cancellations cancellation where cancellation.job_id = any(doomed_jobs);
  delete from public.mira_operation_daily_calls calls
  where calls.member_id = any(scope.member_ids) or calls.member_id = any(owned_members);
  delete from public.mira_generation_jobs job where job.id = any(doomed_jobs);

  if exists (
    select 1 from public.archive_entries entry where entry.workspace_id = any(scope.owned_workspaces)
  ) then
    if exists (
      select 1 from pg_catalog.pg_trigger t
      where t.tgrelid = 'public.archive_entries'::regclass and t.tgname = 'zz_protect_archive_revision_delete'
    ) then
      alter table public.archive_entries disable trigger zz_protect_archive_revision_delete;
      delete from public.archive_entries entry where entry.workspace_id = any(scope.owned_workspaces);
      alter table public.archive_entries enable trigger zz_protect_archive_revision_delete;
    else
      delete from public.archive_entries entry where entry.workspace_id = any(scope.owned_workspaces);
    end if;
  end if;

  delete from public.workspaces workspace where workspace.id = any(scope.owned_workspaces);
  delete from public.members m where m.id = any(scope.member_ids);

  return jsonb_build_object(
    'deleted', true,
    'members', cardinality(scope.member_ids),
    'workspaces', cardinality(scope.owned_workspaces)
  );
end;
$$;

revoke all on function public.mira_account_deletion_scope(uuid[]) from public, anon, authenticated;
revoke all on function public.mira_account_deletion_paths(uuid[]) from public, anon, authenticated;
revoke all on function public.mira_delete_account(uuid[]) from public, anon, authenticated;
grant execute on function public.mira_account_deletion_scope(uuid[]) to service_role;
grant execute on function public.mira_account_deletion_paths(uuid[]) to service_role;
grant execute on function public.mira_delete_account(uuid[]) to service_role;
