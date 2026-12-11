-- ============================================================
-- 选马制（分组后由队长选人）—— 阶段一：选手分组 + 指定队长自动建队
--
-- 背景：现有流程是「队长自己建队 → 管理员补队员」。选马制改为
--   管理员把通过审核的个人选手分到组别（传奇/大师/挑战）
--   → 管理员在组内指定队长（自动建队，队长即该队 captain）
--   → 队长从同组选人（阶段二，另行实现）
--
-- 可重复执行（幂等）。
-- ============================================================

-- ------------------------------------------------------------
-- 1) 选手所属组别
--    挂在报名行上而不是 profiles：组别是「某人在某届赛事的分组」，
--    同一选手跨赛事可以分到不同组。
-- ------------------------------------------------------------
alter table public.player_applications
  add column if not exists group_id uuid references public.groups (id) on delete set null;

comment on column public.player_applications.group_id is '选马制：管理员为该选手在本次赛事指定的组别';

create index if not exists player_applications_event_group_idx
  on public.player_applications (event_id, group_id);

-- ------------------------------------------------------------
-- 2) 撤销队长需要删除战队
--    teams 原本只有 insert/update 授权（队长建队后不删），选马制下
--    管理员要能撤回误指定的队长，必须补 delete 授权与策略。
--    team_members 对 teams 是 on delete cascade，名册随队删除。
-- ------------------------------------------------------------
drop policy if exists teams_delete on public.teams;
create policy teams_delete on public.teams
  for delete using (public.is_admin());

grant delete on public.teams to authenticated;

-- ------------------------------------------------------------
-- 3) 校验：报名行必须已通过审核才能被指定为队长（由应用层保证，
--    这里仅加注释说明，不加约束以免影响历史数据）
-- ------------------------------------------------------------
comment on table public.player_applications is
  '个人选手注册申请；status=approved 且 group_id 非空时进入该赛事对应组别的选马池';
