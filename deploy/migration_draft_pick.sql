-- ============================================================
-- 选马制 · 阶段二：队长从前台选同组选手
--
-- 为什么用 RPC 而不是前端直接写 team_members：
--   现有 RLS 只校验「调用者是不是该队队长」，不校验「被选的人是不是同组」。
--   只靠前端拦截的话，队长直接调 REST API 就能把别的组的人拉进队。
--   因此选人/放人一律走 security definer 函数，在数据库内强制：
--     只能选同赛事 + 同组 + 已通过审核 + 尚未被别队选走的选手。
--
-- 规则（与 ac 确认）：
--   · 正式队员上限 5 人（含队长），替补上限 3 人
--   · 自由选，不分轮次
--   · 队长可把已选的人放回池子，但队伍一旦开赛（已有已完成比赛）即锁定
--
-- 可重复执行（幂等）。
-- ============================================================

-- ------------------------------------------------------------
-- 1) 候选池：某队队长可见的「同组待选选手」
-- ------------------------------------------------------------
create or replace function public.draft_pool(p_team_id uuid)
returns table (
  application_id uuid,
  profile_id uuid,
  display_name text,
  pw_username text,
  huawei_score numeric,
  highest_rank text,
  benched_elsewhere boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team record;
begin
  select * into v_team from public.teams where id = p_team_id;
  if v_team.id is null then
    raise exception '队伍不存在';
  end if;
  if v_team.captain_id <> auth.uid() then
    raise exception '只有该队队长可以查看选马池';
  end if;
  if v_team.event_id is null or v_team.group_id is null then
    raise exception '该队伍未关联赛事或组别，无法选人';
  end if;

  return query
  select
    a.id,
    a.profile_id,
    a.display_name,
    a.pw_username,
    a.huawei_score,
    a.highest_rank,
    exists (
      select 1 from public.team_members tm
      where tm.profile_id = a.profile_id
        and tm.event_id = v_team.event_id
        and tm.status = 'benched'
    ) as benched_elsewhere
  from public.player_applications a
  where a.event_id = v_team.event_id
    and a.status = 'approved'
    and a.group_id = v_team.group_id
    -- 已被任何队伍选为正式队员的选手不再出现在池中（替补可跨队，仍可选）
    and not exists (
      select 1 from public.team_members tm
      where tm.profile_id = a.profile_id
        and tm.event_id = v_team.event_id
        and tm.status = 'active'
    )
  order by a.huawei_score desc nulls last, a.created_at;
end;
$$;

-- ------------------------------------------------------------
-- 2) 选人：把同组选手选入本队（active 正式 / benched 替补）
-- ------------------------------------------------------------
create or replace function public.draft_pick(
  p_team_id uuid,
  p_profile_id uuid,
  p_role text default 'active'
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team record;
  v_app record;
  v_active int;
  v_bench int;
begin
  if p_role not in ('active', 'benched') then
    raise exception '角色只能是正式队员或替补';
  end if;

  select * into v_team from public.teams where id = p_team_id;
  if v_team.id is null then
    raise exception '队伍不存在';
  end if;
  if v_team.captain_id <> auth.uid() then
    raise exception '只有该队队长可以选人';
  end if;
  if v_team.event_id is null or v_team.group_id is null then
    raise exception '该队伍未关联赛事或组别，无法选人';
  end if;

  -- 候选人必须是本赛事已通过审核的个人选手
  select * into v_app
  from public.player_applications
  where profile_id = p_profile_id
    and event_id = v_team.event_id
    and status = 'approved';
  if v_app.id is null then
    raise exception '该选手未在本赛事通过审核，无法选择';
  end if;

  -- 核心约束：只能选同组
  if v_app.group_id is distinct from v_team.group_id then
    raise exception '只能选择同组选手';
  end if;

  -- 先判「已在我队」，再判「被别队选走」：顺序反了会让重复选自己队的人看到误导性提示
  if exists (
    select 1 from public.team_members tm
    where tm.team_id = p_team_id and tm.profile_id = p_profile_id
  ) then
    raise exception '该选手已在你的队伍中';
  end if;

  if exists (
    select 1 from public.team_members tm
    where tm.profile_id = p_profile_id
      and tm.event_id = v_team.event_id
      and tm.status = 'active'
  ) then
    raise exception '该选手已被其他队伍选走';
  end if;

  select count(*) into v_active
  from public.team_members where team_id = p_team_id and status = 'active';
  select count(*) into v_bench
  from public.team_members where team_id = p_team_id and status = 'benched';

  -- 正式队员上限 5 人（含队长本人）
  if p_role = 'active' and v_active >= 5 then
    raise exception '正式队员已满 5 人，可改选为替补';
  end if;
  if p_role = 'benched' and v_bench >= 3 then
    raise exception '替补已满 3 人';
  end if;

  insert into public.team_members (team_id, profile_id, is_captain, status, event_id)
  values (p_team_id, p_profile_id, false, p_role, v_team.event_id);
end;
$$;

-- ------------------------------------------------------------
-- 3) 放人：队长把已选选手放回选马池（队伍开赛后锁定）
-- ------------------------------------------------------------
create or replace function public.draft_release(p_team_id uuid, p_profile_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team record;
  v_member record;
  v_played int;
begin
  select * into v_team from public.teams where id = p_team_id;
  if v_team.id is null then
    raise exception '队伍不存在';
  end if;
  if v_team.captain_id <> auth.uid() then
    raise exception '只有该队队长可以移除队员';
  end if;

  select * into v_member
  from public.team_members
  where team_id = p_team_id and profile_id = p_profile_id;
  if v_member.id is null then
    raise exception '该选手不在你的队伍中';
  end if;
  if v_member.is_captain then
    raise exception '不能移除队长';
  end if;

  -- 已有完赛记录则阵容锁定，避免赛程数据与名册对不上
  select count(*) into v_played
  from public.matches
  where (team_a_id = p_team_id or team_b_id = p_team_id)
    and status = 'completed';
  if v_played > 0 then
    raise exception '队伍已开赛，不能再调整阵容';
  end if;

  delete from public.team_members where id = v_member.id;
end;
$$;

grant execute on function public.draft_pool(uuid) to authenticated;
grant execute on function public.draft_pick(uuid, uuid, text) to authenticated;
grant execute on function public.draft_release(uuid, uuid) to authenticated;
