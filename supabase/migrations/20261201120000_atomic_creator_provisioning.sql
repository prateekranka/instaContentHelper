create unique index if not exists members_one_active_per_auth_user_idx
  on public.members (auth_user_id)
  where status = 'active' and auth_user_id is not null;

create or replace function public.provision_creator_membership(
  p_auth_user_id uuid,
  p_display_name text,
  p_email text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_active_count integer;
  v_total_count integer;
  v_member record;
  v_workspace record;
  v_creator record;
  v_name text;
  v_email text;
begin
  if p_auth_user_id is null then
    return jsonb_build_object('error', 'invalid_auth_session', 'status', 401);
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_auth_user_id::text, 0));

  select count(*), count(*) filter (where status = 'active')
    into v_total_count, v_active_count
  from public.members
  where auth_user_id = p_auth_user_id;

  if v_total_count > 0 then
    if v_active_count = 0 then
      return jsonb_build_object('error', 'member_revoked', 'status', 403);
    end if;
    if v_active_count > 1 then
      return jsonb_build_object('error', 'workspace_unavailable', 'status', 409);
    end if;

    select id, workspace_id, email, display_name, role, status
      into v_member
    from public.members
    where auth_user_id = p_auth_user_id
      and status = 'active'
    limit 1;

    select id, name
      into v_workspace
    from public.workspaces
    where id = v_member.workspace_id
      and status = 'active';
    if not found then
      return jsonb_build_object('error', 'workspace_unavailable', 'status', 404);
    end if;

    select id, display_name
      into v_creator
    from public.creators
    where workspace_id = v_member.workspace_id
      and status = 'active'
    order by created_at asc
    limit 1;
    if not found then
      return jsonb_build_object('error', 'creator_unavailable', 'status', 404);
    end if;

    return jsonb_build_object(
      'member', to_jsonb(v_member),
      'workspace', to_jsonb(v_workspace),
      'creator', to_jsonb(v_creator)
    );
  end if;

  v_name := coalesce(nullif(btrim(p_display_name), ''), 'Creator');
  v_email := nullif(lower(btrim(coalesce(p_email, ''))), '');

  insert into public.workspaces (name, status)
  values (v_name || '''s Workspace', 'active')
  returning id, name into v_workspace;

  insert into public.creators (workspace_id, display_name, status)
  values (v_workspace.id, v_name, 'active')
  returning id, display_name into v_creator;

  insert into public.members (workspace_id, auth_user_id, email, display_name, role, status)
  values (v_workspace.id, p_auth_user_id, v_email, v_name, 'creator', 'active')
  returning id, workspace_id, email, display_name, role, status into v_member;

  insert into public.creator_profiles (
    workspace_id,
    creator_id,
    status,
    version,
    onboarding_state,
    content_pillars,
    voice_rules,
    never_say,
    recurring_formats,
    custom_subjects,
    taste_example_ids,
    production_formats,
    on_camera_restrictions,
    recent_context,
    first_idea_handoff,
    created_by_member_id
  )
  values (
    v_workspace.id,
    v_creator.id,
    'active',
    1,
    'new',
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    '[]'::jsonb,
    '{}'::jsonb,
    '[]'::jsonb,
    '{}'::jsonb,
    v_member.id
  );

  return jsonb_build_object(
    'member', to_jsonb(v_member),
    'workspace', to_jsonb(v_workspace),
    'creator', to_jsonb(v_creator)
  );
end;
$$;

revoke all on function public.provision_creator_membership(uuid, text, text) from public, anon, authenticated;
grant execute on function public.provision_creator_membership(uuid, text, text) to service_role;
