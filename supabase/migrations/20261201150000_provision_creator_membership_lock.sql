create or replace function public.provision_creator_membership(
  p_auth_user_id uuid,
  p_email text,
  p_display_name text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  member_row public.members%rowtype;
  workspace_row public.workspaces%rowtype;
  creator_row public.creators%rowtype;
  active_count integer;
begin
  if p_auth_user_id is null or coalesce(btrim(p_display_name), '') = '' then
    return jsonb_build_object('error', 'device_session_failed', 'status', 500);
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('provision_creator_membership:' || p_auth_user_id::text, 0)
  );

  select count(*) into active_count
    from public.members
    where auth_user_id = p_auth_user_id and status = 'active';

  if active_count > 1 then
    return jsonb_build_object('error', 'workspace_unavailable', 'status', 409);
  end if;

  if active_count = 0 and exists (
    select 1 from public.members where auth_user_id = p_auth_user_id
  ) then
    return jsonb_build_object('error', 'member_revoked', 'status', 403);
  end if;

  if active_count = 1 then
    select * into member_row
      from public.members
      where auth_user_id = p_auth_user_id and status = 'active';
    select * into workspace_row
      from public.workspaces
      where id = member_row.workspace_id and status = 'active';
    if workspace_row.id is null then
      return jsonb_build_object('error', 'workspace_unavailable', 'status', 404);
    end if;
    select * into creator_row
      from public.creators
      where workspace_id = member_row.workspace_id and status = 'active'
      order by created_at asc
      limit 1;
    if creator_row.id is null then
      return jsonb_build_object('error', 'creator_unavailable', 'status', 404);
    end if;
  else
    insert into public.workspaces (name, status)
      values (p_display_name || '''s Workspace', 'active')
      returning * into workspace_row;

    insert into public.creators (workspace_id, display_name, status)
      values (workspace_row.id, p_display_name, 'active')
      returning * into creator_row;

    insert into public.members (workspace_id, auth_user_id, email, display_name, role, status)
      values (workspace_row.id, p_auth_user_id, p_email, p_display_name, 'creator', 'active')
      returning * into member_row;

    insert into public.creator_profiles (
      workspace_id, creator_id, status, version, onboarding_state,
      content_pillars, voice_rules, never_say, recurring_formats, custom_subjects,
      taste_example_ids, production_formats, on_camera_restrictions, recent_context,
      first_idea_handoff, created_by_member_id
    ) values (
      workspace_row.id, creator_row.id, 'active', 1, 'new',
      '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb, '[]'::jsonb,
      '[]'::jsonb, '[]'::jsonb, '{}'::jsonb, '[]'::jsonb,
      '{}'::jsonb, member_row.id
    );
  end if;

  return jsonb_build_object(
    'member', jsonb_build_object(
      'id', member_row.id,
      'workspace_id', member_row.workspace_id,
      'email', member_row.email,
      'display_name', member_row.display_name,
      'role', member_row.role,
      'status', member_row.status
    ),
    'workspace', jsonb_build_object('id', workspace_row.id, 'name', workspace_row.name),
    'creator', jsonb_build_object('id', creator_row.id, 'display_name', creator_row.display_name)
  );
end $$;

revoke all on function public.provision_creator_membership(uuid, text, text) from public, anon, authenticated;
grant execute on function public.provision_creator_membership(uuid, text, text) to service_role;
