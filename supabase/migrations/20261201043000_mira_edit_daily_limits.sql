create table public.mira_edit_daily_limits (
  operation text primary key check (operation in ('editRank', 'editRequest')),
  daily_limit integer not null check (daily_limit >= 0)
);

insert into public.mira_edit_daily_limits (operation, daily_limit)
values ('editRank', 20), ('editRequest', 40);

alter table public.mira_edit_daily_limits enable row level security;
revoke all on public.mira_edit_daily_limits from public, anon, authenticated;
grant select, update on public.mira_edit_daily_limits to service_role;

create or replace function public.mira_operation_daily_limit(p_operation text)
returns integer language sql stable set search_path = public as $$
  select case p_operation
    when 'brandDoc' then 5
    when 'pickIdea' then 20
    when 'dealBrief' then 10
    when 'briefCheck' then 10
    when 'brandNote' then 10
    when 'dailyNote' then 1
    else (select daily_limit from public.mira_edit_daily_limits where operation = p_operation)
  end;
$$;

revoke all on function public.mira_operation_daily_limit(text) from public, anon, authenticated;
grant execute on function public.mira_operation_daily_limit(text) to service_role;
