-- ============================================================
-- 队伍制度按赛事配置 + 替补上限管理员自定
--
-- 背景（与 ac 确认）：
--   · 每个赛事由管理员在后台选择「队伍制度」：
--       draft = 选马制（管理员分组分档 → 指定队长建队 → 队长选人）
--       open  = 自建队报名（选手自己填队名报名，管理员审核配人）
--   · 替补人数上限不再写死 3，改为每个赛事一个 bench_limit（管理员自定）
--   · 首发仍固定 5 人（1-5 档各一人）
--
-- 数据库层强制（前端拦不住直接调 REST 的情况）：
--   · draft 赛事：不允许选手自建队（只允许管理员建队），不允许自建队赛事里选马
--   · open  赛事：不要求队长分档（分档是选马制概念），选马 RPC 直接拒绝
--
-- 可重复执行（幂等）。
-- ============================================================

-- ------------------------------------------------------------
-- 1) events 新增两列
-- ------------------------------------------------------------
alter table public.events
  add column if not exists team_mode text not null default 'draft',
  add column if not exists bench_limit int not null default 3;

do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'events_team_mode_check'
  ) then
    alter table public.events
      add constraint events_team_mode_check check (team_mode in ('draft', 'open'));
  end if;
  if not exists (
    select 1 from pg_constraint where conname = 'events_bench_limit_check'
  ) then
    alter table public.events
      add constraint events_bench_limit_check check (bench_limit between 0 and 20);
  end if;
end $$;

comment on column public.events.team_mode is '队伍制度：draft=选马制（管理员指定队长） / open=自建队报名';
comment on column public.events.bench_limit is '选马制下每支队伍的替补人数上限（管理员自定，0 = 不允许替补）';

-- ------------------------------------------------------------
-- 2) 候选池：该赛事必须是选马制
-- ------------------------------------------------------------
create or replace function public.draft_pool(p_team_id uuid)
returns table (
  application_id uuid,
  profile_id uuid,
  display_name text,
  pw_username text,
  huawei_score numeric,
  highest_rank text,
  tier smallint,
  tier_taken boolean,
  benched_elsewhere boolean
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_team record;
  v_mode text;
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

  select team_mode into v_mode from public.events where id = v_team.event_id;
  if v_mode is distinct from 'draft' then
    raise exception '该赛事未启用选马制，队伍由选手自行报名';
  end if;

  return query
  select
    a.id,
    a.profile_id,
    a.display_name,
    a.pw_username,
    a.huawei_score,
    a.highest_rank,
    a.tier,
    -- 本队首发（含队长）已占用该档位时为 true：首发需 1-5 档各一人
    exists (
      select 1
      from public.team_members tm
      join public.player_applications a2
        on a2.profile_id = tm.profile_id
       and a2.event_id = v_team.event_id
      where tm.team_id = p_team_id
        and tm.status = 'active'
        and a2.tier is not null
        and a2.tier = a.tier
    ) as tier_taken,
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
  order by a.tier nulls last, a.huawei_score desc nulls last, a.created_at;
end;
$$;

-- ------------------------------------------------------------
-- 3) 选人：按赛事的 bench_limit 限制替补，按赛事制度放行/拒绝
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
  v_mode text;
  v_bench_limit int;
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

  select team_mode, bench_limit into v_mode, v_bench_limit
  from public.events where id = v_team.event_id;
  if v_mode is distinct from 'draft' then
    raise exception '该赛事未启用选马制，队伍由选手自行报名';
  end if;
  v_bench_limit := coalesce(v_bench_limit, 3);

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

  -- 有待确认的交换请求时不能选（否则确认时会状态打架）
  if exists (
    select 1 from public.draft_trades dt
    where dt.status = 'pending'
      and (dt.from_profile_id = p_profile_id or dt.to_profile_id = p_profile_id)
  ) then
    raise exception '该选手有尚未处理的交换请求，暂时不能选择';
  end if;

  select count(*) into v_active
  from public.team_members where team_id = p_team_id and status = 'active';
  select count(*) into v_bench
  from public.team_members where team_id = p_team_id and status = 'benched';

  -- 正式队员上限 5 人（含队长本人）
  if p_role = 'active' and v_active >= 5 then
    raise exception '正式队员已满 5 人，可改选为替补';
  end if;
  -- 替补上限：每个赛事由管理员自定
  if p_role = 'benched' and v_bench >= v_bench_limit then
    if v_bench_limit = 0 then
      raise exception '该赛事不允许选替补';
    end if;
    raise exception '替补已满 % 人', v_bench_limit;
  end if;

  -- 首发必须 1-5 档各一人：未分档不能当首发；该档位已被本队首发占用也不能
  if p_role = 'active' then
    if v_app.tier is null then
      raise exception '该选手尚未分档，不能选为首发（可先选为替补）';
    end if;
    if exists (
      select 1
      from public.team_members tm
      join public.player_applications a2
        on a2.profile_id = tm.profile_id
       and a2.event_id = v_team.event_id
      where tm.team_id = p_team_id
        and tm.status = 'active'
        and a2.tier = v_app.tier
    ) then
      raise exception '你的队伍已有 % 档首发队员，首发需 1-5 档各一人', v_app.tier;
    end if;
  end if;

  insert into public.team_members (team_id, profile_id, is_captain, status, event_id)
  values (p_team_id, p_profile_id, false, p_role, v_team.event_id);
end;
$$;

-- ------------------------------------------------------------
-- 4) 发起交换：同样只在选马制赛事内允许
-- ------------------------------------------------------------
create or replace function public.draft_trade_request(
  p_from_team_id uuid,
  p_from_profile_id uuid,
  p_to_team_id uuid,
  p_to_profile_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_from_team record;
  v_to_team record;
  v_from_member record;
  v_to_member record;
  v_from_app record;
  v_to_app record;
  v_mode text;
  v_id uuid;
begin
  if p_from_team_id = p_to_team_id then
    raise exception '不能与自己的队伍交换';
  end if;
  if p_from_profile_id = p_to_profile_id then
    raise exception '不能交换同一个人';
  end if;

  select * into v_from_team from public.teams where id = p_from_team_id;
  if v_from_team.id is null then
    raise exception '队伍不存在';
  end if;
  if v_from_team.captain_id <> auth.uid() then
    raise exception '只有该队队长可以发起交换';
  end if;

  select * into v_to_team from public.teams where id = p_to_team_id;
  if v_to_team.id is null then
    raise exception '对方队伍不存在';
  end if;

  -- 同赛事、同组别（档位是组内概念，跨组不能换）
  if v_from_team.event_id is null or v_from_team.event_id is distinct from v_to_team.event_id then
    raise exception '两支队伍不属于同一赛事，无法交换';
  end if;
  if v_from_team.group_id is null or v_from_team.group_id is distinct from v_to_team.group_id then
    raise exception '只能同组队伍之间交换';
  end if;

  select team_mode into v_mode from public.events where id = v_from_team.event_id;
  if v_mode is distinct from 'draft' then
    raise exception '该赛事未启用选马制，不支持队友交换';
  end if;

  -- 双方都还没开赛
  if exists (
    select 1 from public.matches m
    where (m.team_a_id in (p_from_team_id, p_to_team_id) or m.team_b_id in (p_from_team_id, p_to_team_id))
      and m.status = 'completed'
  ) then
    raise exception '有队伍已开赛，不能再交换队员';
  end if;

  select * into v_from_member from public.team_members
   where team_id = p_from_team_id and profile_id = p_from_profile_id;
  if v_from_member.id is null then
    raise exception '该选手不在你的队伍中';
  end if;
  if v_from_member.is_captain then
    raise exception '队长不能被交换';
  end if;

  select * into v_to_member from public.team_members
   where team_id = p_to_team_id and profile_id = p_to_profile_id;
  if v_to_member.id is null then
    raise exception '对方选手不在对方队伍中';
  end if;
  if v_to_member.is_captain then
    raise exception '对方是队长，队长之间不能互换队伍';
  end if;

  -- 身份必须对等：正式换正式，替补换替补（保证交换后两队人数结构不变）
  if v_from_member.status <> v_to_member.status then
    raise exception '正式队员只能换正式队员，替补只能换替补';
  end if;

  select * into v_from_app from public.player_applications
   where profile_id = p_from_profile_id and event_id = v_from_team.event_id and status = 'approved';
  select * into v_to_app from public.player_applications
   where profile_id = p_to_profile_id and event_id = v_from_team.event_id and status = 'approved';
  if v_from_app.id is null or v_to_app.id is null then
    raise exception '交换双方必须是本赛事已通过审核的选手';
  end if;

  -- 核心约束：只能同档位交换
  if v_from_app.tier is null or v_to_app.tier is null then
    raise exception '交换双方都必须已分档';
  end if;
  if v_from_app.tier <> v_to_app.tier then
    raise exception '只能同档位交换（你的队员 % 档，对方队员 % 档）', v_from_app.tier, v_to_app.tier;
  end if;

  -- 同一选手不能同时挂两个待确认请求
  if exists (
    select 1 from public.draft_trades dt
    where dt.status = 'pending'
      and (dt.from_profile_id in (p_from_profile_id, p_to_profile_id)
        or dt.to_profile_id in (p_from_profile_id, p_to_profile_id))
  ) then
    raise exception '其中一名选手已有尚未处理的交换请求';
  end if;

  -- 替补可跨队，若目标队已有该选手的记录，交换会产生重复行
  if exists (
    select 1 from public.team_members tm
    where tm.team_id = p_to_team_id and tm.profile_id = p_from_profile_id
  ) or exists (
    select 1 from public.team_members tm
    where tm.team_id = p_from_team_id and tm.profile_id = p_to_profile_id
  ) then
    raise exception '其中一名选手已在对方队伍中，无法交换';
  end if;

  insert into public.draft_trades (
    event_id, from_team_id, from_profile_id, to_team_id, to_profile_id, tier, requested_by
  ) values (
    v_from_team.event_id, p_from_team_id, p_from_profile_id, p_to_team_id, p_to_profile_id,
    v_from_app.tier, auth.uid()
  )
  returning id into v_id;

  -- 通知对方队长（站内信只允许服务端写入）
  insert into public.notifications (user_id, type, title, body, event_id)
  values (
    v_to_team.captain_id,
    'info',
    '收到队友交换请求',
    '「' || v_from_team.name || '」请求用 ' || v_from_app.tier || ' 档队员「'
      || coalesce(v_from_app.display_name, v_from_app.pw_username)
      || '」交换你队的「' || coalesce(v_to_app.display_name, v_to_app.pw_username)
      || '」。请前往选马页确认。',
    v_from_team.event_id
  );

  return v_id;
end;
$$;

-- ------------------------------------------------------------
-- 5) 触发器：选马制赛事不允许选手自建队
--    （管理员建的队 status='approved'；选手自建队走默认 pending）
--    auth.uid() 为空 = 服务端/迁移脚本直接写入，不拦。
-- ------------------------------------------------------------
create or replace function public.trg_teams_guard_team_mode()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_mode text;
begin
  if new.event_id is null or auth.uid() is null then
    return new;
  end if;
  if coalesce(new.status, 'pending') = 'approved' or public.is_admin() then
    return new;
  end if;

  select team_mode into v_mode from public.events where id = new.event_id;
  if v_mode = 'draft' then
    raise exception '该赛事采用选马制，队伍由管理员指定队长创建，不能自行报名';
  end if;

  return new;
end;
$$;

drop trigger if exists teams_guard_team_mode on public.teams;
create trigger teams_guard_team_mode
  before insert on public.teams
  for each row execute function public.trg_teams_guard_team_mode();

-- ------------------------------------------------------------
-- 6) 触发器：队长必须已分档 —— 只在选马制赛事生效
--    （自建队赛事里没有分档概念，否则 open 赛事根本建不了队）
-- ------------------------------------------------------------
create or replace function public.trg_teams_require_captain_tier()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tier smallint;
  v_mode text;
begin
  if new.captain_id is null or new.event_id is null then
    return new;
  end if;

  select team_mode into v_mode from public.events where id = new.event_id;
  if v_mode is distinct from 'draft' then
    return new;
  end if;

  select a.tier into v_tier
  from public.player_applications a
  where a.profile_id = new.captain_id
    and a.event_id = new.event_id
    and a.status = 'approved';

  if v_tier is null then
    raise exception '队长必须先指定档位（1-5）才能建队';
  end if;

  return new;
end;
$$;

grant execute on function public.draft_pool(uuid) to authenticated;
grant execute on function public.draft_pick(uuid, uuid, text) to authenticated;
grant execute on function public.draft_trade_request(uuid, uuid, uuid, uuid) to authenticated;
