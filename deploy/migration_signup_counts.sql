-- ============================================================
-- 赛事报名人数（公开聚合统计）
-- 只返回每个赛事的「通过审核选手数 / 战队数」，不含任何个人信息。
-- anon 游客也可调用，用于赛事页公开展示；幂等可重复执行。
-- ============================================================

create or replace function public.get_event_signup_counts()
returns table (event_id uuid, player_count bigint, team_count bigint)
language sql
stable
security definer
set search_path = public
as $$
  select
    e.id,
    (select count(*) from public.player_applications a
      where a.event_id = e.id and a.status = 'approved'),
    (select count(*) from public.teams t
      where t.event_id = e.id and t.status <> 'rejected')
  from public.events e;
$$;

revoke all on function public.get_event_signup_counts() from public;
grant execute on function public.get_event_signup_counts() to anon, authenticated;

-- 让 PostgREST 识别新 RPC
notify pgrst, 'reload schema';
