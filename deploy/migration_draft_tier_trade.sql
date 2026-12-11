-- ============================================================
-- 选马制 · 阶段三：档位（1-5 档）+ 队友交换
--
-- 规则（与 ac 确认）：
--   · 每个组别固定 1-5 档；档位挂在报名行上（某人在某届赛事的档位）
--   · 档位来源：管理员手动指定，或按华为分在组内自动分档（可再手动调整）
--   · 选马：首发（active）必须 1/2/3/4/5 档各一人 —— 队长本人占一个档位
--           替补（benched）不限制档位
--   · 交换：双方队长商量后由一方发起、另一方确认；只能同组同档交换；
--           正式只能换正式、替补只能换替补；队长不能被交换；
--           队伍开赛（已有完赛记录）后锁定
--
-- 为什么仍然用 security definer RPC：
--   现有 RLS 只校验「调用者是不是该队队长」，不校验档位与对方是否同意。
--   只靠前端拦截，队长直接调 REST 就能把别档的人拉进队、或单方面把别人的人换走。
--
-- 可重复执行（幂等）。
-- ============================================================

-- ------------------------------------------------------------
-- 1) 档位列
-- ------------------------------------------------------------
alter table public.player_applications
  add column if not exists tier smallint;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'player_applications_tier_check'
  ) then
    alter table public.player_applications
      add constraint player_applications_tier_check
      check (tier is null or (tier between 1 and 5));
  end if;
end $$;

create index if not exists player_applications_event_group_tier_idx
  on public.player_applications (event_id, group_id, tier);

-- ------------------------------------------------------------
-- 2) 按华为分自动分档（组内排序后均分 5 档）
--    只处理该赛事该组别已通过审核的选手；会覆盖已有档位。
-- ------------------------------------------------------------
create or replace function public.draft_auto_tier(
  p_event_id uuid,
  p_group_id uuid
)
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_cnt int;
begin
  if not public.is_admin() then
    raise exception '仅管理员可以自动分档';
  end if;

  with ranked as (
    select
      a.id,
      ntile(5) over (
        order by a.huawei_score desc nulls last, a.created_at
      ) as t
    from public.player_applications a
    where a.event_id = p_event_id
      and a.group_id = p_group_id
      and a.status = 'approved'
  )
  update public.player_applications a
     set tier = r.t
    from ranked r
   where a.id = r.id;

  get diagnostics v_cnt = row_count;
  return v_cnt;
end;
$$;

grant execute on function public.draft_auto_tier(uuid, uuid) to authenticated;

-- ------------------------------------------------------------
-- 3) 候选池（增加档位与「该档位是否已被本队首发占用」）
--    返回列变了，必须先 drop 再建。
-- ------------------------------------------------------------
drop function if exists public.draft_pool(uuid);

create function public.draft_pool(p_team_id uuid)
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

grant execute on function public.draft_pool(uuid) to authenticated;

-- ------------------------------------------------------------
-- 4) 选人（首发必须补齐未占用的档位；替补不限档）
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
  if p_role = 'benched' and v_bench >= 3 then
    raise exception '替补已满 3 人';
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
-- 5) 放人（有待确认交换时拦截）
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

  if exists (
    select 1 from public.draft_trades dt
    where dt.status = 'pending'
      and (dt.from_profile_id = p_profile_id or dt.to_profile_id = p_profile_id)
  ) then
    raise exception '该选手有尚未处理的交换请求，请先撤回或处理后再放人';
  end if;

  delete from public.team_members where id = v_member.id;
end;
$$;

-- ------------------------------------------------------------
-- 5b) 指定队长时必须已分档（队长占一个首发档位）
--     后台建队走前端 API，但管理员直接调 REST 能绕过前端校验，故加触发器兜底。
-- ------------------------------------------------------------
create or replace function public.trg_teams_require_captain_tier()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_tier smallint;
begin
  if new.captain_id is null or new.event_id is null then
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

drop trigger if exists teams_require_captain_tier on public.teams;
create trigger teams_require_captain_tier
  before insert or update of captain_id, event_id on public.teams
  for each row execute function public.trg_teams_require_captain_tier();

-- ------------------------------------------------------------
-- 6) 交换请求表
-- ------------------------------------------------------------
create table if not exists public.draft_trades (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  from_team_id uuid not null references public.teams (id) on delete cascade,
  from_profile_id uuid not null references public.profiles (id) on delete cascade,
  to_team_id uuid not null references public.teams (id) on delete cascade,
  to_profile_id uuid not null references public.profiles (id) on delete cascade,
  tier smallint not null,
  status text not null default 'pending'
    check (status in ('pending', 'accepted', 'rejected', 'cancelled')),
  requested_by uuid not null references public.profiles (id),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);

create index if not exists draft_trades_team_idx
  on public.draft_trades (from_team_id, to_team_id, created_at desc);

-- 同一名选手同一时间只能有一个待确认的交换请求
create unique index if not exists draft_trades_pending_from_key
  on public.draft_trades (from_profile_id) where status = 'pending';
create unique index if not exists draft_trades_pending_to_key
  on public.draft_trades (to_profile_id) where status = 'pending';

alter table public.draft_trades enable row level security;

drop policy if exists draft_trades_select on public.draft_trades;
create policy draft_trades_select on public.draft_trades
  for select using (
    public.is_admin()
    or exists (
      select 1 from public.teams t
      where (t.id = from_team_id or t.id = to_team_id)
        and t.captain_id = auth.uid()
    )
  );

-- 不允许客户端直接写：发起/确认/撤回一律走 RPC
grant select on public.draft_trades to authenticated;

-- ------------------------------------------------------------
-- 7) 发起交换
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

grant execute on function public.draft_trade_request(uuid, uuid, uuid, uuid) to authenticated;

-- ------------------------------------------------------------
-- 8) 确认 / 拒绝交换（只有对方队长可处理）
-- ------------------------------------------------------------
create or replace function public.draft_trade_respond(
  p_trade_id uuid,
  p_accept boolean
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_trade record;
  v_to_team record;
  v_from_team record;
  v_from_member record;
  v_to_member record;
  v_from_app record;
  v_to_app record;
begin
  select * into v_trade from public.draft_trades where id = p_trade_id for update;
  if v_trade.id is null then
    raise exception '交换请求不存在';
  end if;
  if v_trade.status <> 'pending' then
    raise exception '该交换请求已处理';
  end if;

  select * into v_to_team from public.teams where id = v_trade.to_team_id;
  if v_to_team.id is null then
    raise exception '对方队伍不存在';
  end if;
  if v_to_team.captain_id <> auth.uid() then
    raise exception '只有被请求一方的队长可以确认';
  end if;

  if not p_accept then
    update public.draft_trades
       set status = 'rejected', resolved_at = now()
     where id = p_trade_id;
    return;
  end if;

  -- 确认时必须重新校验全部条件（发起到确认之间状态可能已变）
  select * into v_from_team from public.teams where id = v_trade.from_team_id;
  if v_from_team.id is null then
    raise exception '发起方队伍已不存在';
  end if;
  if v_from_team.event_id is distinct from v_to_team.event_id
     or v_from_team.group_id is distinct from v_to_team.group_id then
    raise exception '两支队伍已不属于同一赛事或组别，无法交换';
  end if;

  if exists (
    select 1 from public.matches m
    where (m.team_a_id in (v_trade.from_team_id, v_trade.to_team_id)
        or m.team_b_id in (v_trade.from_team_id, v_trade.to_team_id))
      and m.status = 'completed'
  ) then
    raise exception '有队伍已开赛，不能再交换队员';
  end if;

  select * into v_from_member from public.team_members
   where team_id = v_trade.from_team_id and profile_id = v_trade.from_profile_id;
  select * into v_to_member from public.team_members
   where team_id = v_trade.to_team_id and profile_id = v_trade.to_profile_id;
  if v_from_member.id is null or v_to_member.id is null then
    raise exception '其中一名选手已不在原队伍，交换失效';
  end if;
  if v_from_member.is_captain or v_to_member.is_captain then
    raise exception '队长不能被交换';
  end if;
  if v_from_member.status <> v_to_member.status then
    raise exception '双方身份已不一致（正式/替补），交换失效';
  end if;

  select * into v_from_app from public.player_applications
   where profile_id = v_trade.from_profile_id and event_id = v_trade.event_id and status = 'approved';
  select * into v_to_app from public.player_applications
   where profile_id = v_trade.to_profile_id and event_id = v_trade.event_id and status = 'approved';
  if v_from_app.id is null or v_to_app.id is null then
    raise exception '交换双方必须是本赛事已通过审核的选手';
  end if;
  if v_from_app.tier is null or v_to_app.tier is null or v_from_app.tier <> v_to_app.tier then
    raise exception '双方档位已不一致，只能同档位交换';
  end if;

  if exists (
    select 1 from public.team_members tm
    where tm.team_id = v_trade.to_team_id and tm.profile_id = v_trade.from_profile_id
  ) or exists (
    select 1 from public.team_members tm
    where tm.team_id = v_trade.from_team_id and tm.profile_id = v_trade.to_profile_id
  ) then
    raise exception '其中一名选手已在对方队伍中，无法交换';
  end if;

  -- 执行交换：只换 team_id，身份与档位都不变，两队人数结构保持不变
  update public.team_members set team_id = v_trade.to_team_id where id = v_from_member.id;
  update public.team_members set team_id = v_trade.from_team_id where id = v_to_member.id;

  update public.draft_trades
     set status = 'accepted', resolved_at = now()
   where id = p_trade_id;

  insert into public.notifications (user_id, type, title, body, event_id)
  values (
    v_from_team.captain_id,
    'info',
    '队友交换已生效',
    '「' || v_to_team.name || '」已确认交换：'
      || coalesce(v_from_app.display_name, v_from_app.pw_username) || ' 与 '
      || coalesce(v_to_app.display_name, v_to_app.pw_username) || ' 已互换队伍。',
    v_trade.event_id
  );
end;
$$;

grant execute on function public.draft_trade_respond(uuid, boolean) to authenticated;

-- ------------------------------------------------------------
-- 9) 撤回交换（发起方队长或管理员）
-- ------------------------------------------------------------
create or replace function public.draft_trade_cancel(p_trade_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_trade record;
begin
  select * into v_trade from public.draft_trades where id = p_trade_id;
  if v_trade.id is null then
    raise exception '交换请求不存在';
  end if;
  if v_trade.status <> 'pending' then
    raise exception '该交换请求已处理';
  end if;
  if v_trade.requested_by <> auth.uid() and not public.is_admin() then
    raise exception '只有发起方队长可以撤回';
  end if;

  update public.draft_trades
     set status = 'cancelled', resolved_at = now()
   where id = p_trade_id;
end;
$$;

grant execute on function public.draft_trade_cancel(uuid) to authenticated;

-- ------------------------------------------------------------
-- 10) 我的交换列表（pending + 最近历史）
-- ------------------------------------------------------------
create or replace function public.draft_trades(p_team_id uuid)
returns table (
  id uuid,
  event_id uuid,
  from_team_id uuid,
  from_team_name text,
  from_profile_id uuid,
  from_name text,
  to_team_id uuid,
  to_team_name text,
  to_profile_id uuid,
  to_name text,
  tier smallint,
  status text,
  created_at timestamptz,
  resolved_at timestamptz,
  is_incoming boolean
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
    raise exception '只有该队队长可以查看交换记录';
  end if;

  return query
  select
    dt.id,
    dt.event_id,
    dt.from_team_id,
    ft.name,
    dt.from_profile_id,
    coalesce(fa.display_name, fa.pw_username),
    dt.to_team_id,
    tt.name,
    dt.to_profile_id,
    coalesce(ta.display_name, ta.pw_username),
    dt.tier,
    dt.status,
    dt.created_at,
    dt.resolved_at,
    (dt.to_team_id = p_team_id) as is_incoming
  from public.draft_trades dt
  join public.teams ft on ft.id = dt.from_team_id
  join public.teams tt on tt.id = dt.to_team_id
  left join public.player_applications fa
    on fa.profile_id = dt.from_profile_id and fa.event_id = dt.event_id
  left join public.player_applications ta
    on ta.profile_id = dt.to_profile_id and ta.event_id = dt.event_id
  where dt.from_team_id = p_team_id or dt.to_team_id = p_team_id
  order by (dt.status = 'pending') desc, dt.created_at desc
  limit 50;
end;
$$;

grant execute on function public.draft_trades(uuid) to authenticated;

-- ------------------------------------------------------------
-- 11) 可交换对象：同组其他队伍的队员（用于发起交换时选人）
-- ------------------------------------------------------------
create or replace function public.draft_trade_candidates(p_team_id uuid)
returns table (
  team_id uuid,
  team_name text,
  profile_id uuid,
  display_name text,
  pw_username text,
  tier smallint,
  status text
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
    raise exception '只有该队队长可以查看可交换对象';
  end if;

  return query
  select
    t.id,
    t.name,
    tm.profile_id,
    a.display_name,
    a.pw_username,
    a.tier,
    tm.status
  from public.teams t
  join public.team_members tm on tm.team_id = t.id
  left join public.player_applications a
    on a.profile_id = tm.profile_id and a.event_id = v_team.event_id
  where t.event_id = v_team.event_id
    and t.group_id = v_team.group_id
    and t.id <> p_team_id
    and tm.is_captain = false          -- 队长不能被交换
    and a.tier is not null             -- 未分档无法参与交换
  order by t.name, (tm.status = 'active') desc, a.tier;
end;
$$;

grant execute on function public.draft_trade_candidates(uuid) to authenticated;

-- ------------------------------------------------------------
-- 12) 本队名册（含档位）
--     player_applications 的 RLS 只允许本人/管理员读，队长读不到队员档位，
--     前台需要它来展示「首发还缺哪些档位」，故单独提供。
-- ------------------------------------------------------------
create or replace function public.draft_roster(p_team_id uuid)
returns table (
  member_id uuid,
  profile_id uuid,
  display_name text,
  pw_username text,
  is_captain boolean,
  status text,
  tier smallint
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
    raise exception '只有该队队长可以查看名册档位';
  end if;

  return query
  select
    tm.id,
    tm.profile_id,
    a.display_name,
    a.pw_username,
    tm.is_captain,
    tm.status,
    a.tier
  from public.team_members tm
  left join public.player_applications a
    on a.profile_id = tm.profile_id and a.event_id = v_team.event_id
  where tm.team_id = p_team_id
  order by (tm.status = 'active') desc, tm.is_captain desc, a.tier nulls last;
end;
$$;

grant execute on function public.draft_roster(uuid) to authenticated;
