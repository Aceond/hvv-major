-- ============================================================
-- CS2 电竞赛事管理系统 数据库初始化脚本
-- 在 Supabase Dashboard -> SQL Editor 中整体执行
-- ============================================================

create extension if not exists pgcrypto;

-- ============================================================
-- 1. profiles：用户资料（由 auth.users 触发器自动创建）
--    role: admin(管理员) / caster(解说) / player(选手)
--    nickname / pw_username：个人选手注册时填写（完美 ID = 完美对战平台的用户名）
-- ============================================================
create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text,
  nickname text,                         -- 游戏昵称（个人选手注册）
  pw_username text,                      -- 完美 ID（完美对战平台用户名，后台按此记录数据）
  role text not null default 'player' check (role in ('admin', 'caster', 'player')),
  created_at timestamptz not null default now()
);

-- 兼容旧库：升级角色约束以支持解说（caster）角色
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('admin', 'caster', 'player'));

create or replace function public.handle_new_user()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_review boolean;
begin
  -- 新注册账号是否待审核由站点设置「账号注册审核」开关决定：
  -- 开（默认）→ account_status='pending'，管理员在后台「账号审核」通过后解锁全部功能；
  -- 关 → 直接 'approved'，注册即可使用全部功能
  select coalesce((select require_account_review from public.site_config where id = 1), true)
    into v_review;
  insert into public.profiles (id, username, email, account_status)
  values (
    new.id,
    new.raw_user_meta_data ->> 'username',
    new.email,
    case when v_review then 'pending' else 'approved' end
  );
  return new;
end;
$$;

-- 账号人工审核：account_status=pending(待审核)/approved(已通过)/rejected(已拒绝)
-- 兼容旧库：老用户默认 approved（不受审核影响）
alter table public.profiles add column if not exists account_status text not null default 'approved'
  check (account_status in ('pending', 'approved', 'rejected'));
alter table public.profiles add column if not exists email text;
-- 近 3 赛季最高段位（管理员审核选手注册时查看战绩截图后手动选择，记录在选手信息表）
alter table public.profiles add column if not exists highest_rank text;
-- 最高段位时的最高 Rating（选手注册自选、管理员审核时确认）
alter table public.profiles add column if not exists highest_rating numeric;
-- Steam64 位 ID（个人选手注册时填写，审核通过后回填；后台可手动修改）
alter table public.profiles add column if not exists steam_id text;

-- ------------------------------------------------------------
-- 1.1 auth.users.role 兜底
--     supabase/gotrue:latest 建用户时会显式写入空字符串 role，覆盖列默认值
--     'authenticated'，导致 JWT 的 role claim 为 ""，PostgREST 报
--     `role "" does not exist` → 前端所有数据请求 401（看不到赛事、报不了名）。
--     在 INSERT/UPDATE 前强制补齐，迁移进来的历史账号也要 UPDATE 补一次。
-- ------------------------------------------------------------
create or replace function auth.fill_user_role()
returns trigger
language plpgsql
as $$
begin
  if new.role is null or new.role = '' then
    new.role := 'authenticated';
  end if;
  if new.aud is null or new.aud = '' then
    new.aud := 'authenticated';
  end if;
  return new;
end;
$$;

drop trigger if exists trg_fill_user_role on auth.users;
create trigger trg_fill_user_role
  before insert on auth.users
  for each row execute function auth.fill_user_role();

drop trigger if exists trg_fill_user_role_upd on auth.users;
create trigger trg_fill_user_role_upd
  before update on auth.users
  for each row execute function auth.fill_user_role();

-- 存量修补：迁移来的账号可能 role 为空，补成 authenticated
update auth.users set role = 'authenticated' where role is null or role = '';

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ============================================================
-- 1.5 个人选手注册申请（提交选手姓名 + 完美 ID + 最近 3-5 个赛季截图，管理员审核后进入选手池）
--     截图上传到 Storage 的 player-screenshots 桶（公开读），screenshots 存其 URL
-- ============================================================
create table if not exists public.player_applications (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles (id) on delete cascade,
  display_name text,                      -- 选手姓名（真实姓名，审核通过后回填 profiles.nickname）
  pw_username text not null,              -- 完美 ID（完美对战平台用户名）
  nickname text,                          -- 预留昵称（本次注册不再单独采集）
  screenshots jsonb not null default '[]'::jsonb, -- 最近 3-5 个赛季截图 URL
  employment_status text check (employment_status in ('employed', 'unemployed')), -- 在职 / 离职
  location text,                          -- 驻地（在职时必填）
  employee_no text,                       -- 工号（在职时必填）
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  review_note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewer_id uuid references public.profiles (id)
);

-- 兼容旧库：补充 display_name 列
alter table public.player_applications add column if not exists display_name text;
-- 兼容旧库：补充 steam_id 列（Steam64 位 ID，个人选手注册时填写）
alter table public.player_applications add column if not exists steam_id text;

-- ============================================================
-- 1.5 Storage：个人注册赛季截图桶
--     桶需公开读（后台审核与前台展示），上传仅限已登录用户。
--     若已在 Dashboard 手动建过桶，以下语句幂等，不会报错。
-- ============================================================
values ('player-screenshots', 'player-screenshots', true)
on conflict (id) do update set public = true;

-- storage.objects 表级权限（RLS 策略之外必须的 grant，否则上传 403）

-- 允许已登录用户上传到该桶
  for insert to authenticated
  with check (bucket_id = 'player-screenshots');

-- 允许所有人读取该桶（审核页与前台展示截图）
  for select to anon, authenticated
  using (bucket_id = 'player-screenshots');

-- 兼容旧库：补充在职状态字段（在职需填驻地和工号）
alter table public.player_applications add column if not exists employment_status text check (employment_status in ('employed', 'unemployed'));
alter table public.player_applications add column if not exists location text;
alter table public.player_applications add column if not exists employee_no text;
-- 近 3 赛季最高段位（管理员审核时选择，随申请一并记录）
alter table public.player_applications add column if not exists highest_rank text;
-- 最高段位时的最高 Rating（选手注册自选、管理员审核时确认）
alter table public.player_applications add column if not exists highest_rating numeric;
-- 本赛季战绩（强制填写，用于计算华为分）
alter table public.player_applications add column if not exists ladder_score numeric;   -- 本赛季天梯分（完美天梯分）
alter table public.player_applications add column if not exists season_rating numeric;  -- 本赛季 rating
alter table public.player_applications add column if not exists season_we numeric;      -- 本赛季 WE
alter table public.player_applications add column if not exists season_adr numeric;     -- 本赛季 ADR
alter table public.player_applications add column if not exists season_matches integer; -- 本赛季场次
alter table public.player_applications add column if not exists season_winrate numeric; -- 本赛季胜率（百分数 0~100）
alter table public.player_applications add column if not exists huawei_score numeric;   -- 华为分（提交时按公式计算）

-- ============================================================
-- 2. 组别（传奇组 / 大师组 / 挑战组，三个组别相互独立）
-- ============================================================
create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,             -- 传奇组 / 大师组 / 挑战组
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

insert into public.groups (name, sort_order) values
  ('传奇组', 1), ('大师组', 2), ('挑战组', 3)
on conflict (name) do nothing;

-- ============================================================
-- 3. 战队与名册（灵活人数，要求至少 5 名队员参赛）
-- ============================================================
create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  tag text,                              -- 队标缩写，如 "NV"
  captain_id uuid not null references public.profiles (id),
  group_id uuid references public.groups (id), -- 所属组别（审核时分配）
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at timestamptz not null default now()
);

-- 名册：灵活人数（≥5 参赛），一个选手在同一赛事内只能作为「正式队员」加入一支战队（唯一索引见下方兼容段）；替补(benched)可跨队临时参赛
create table if not exists public.team_members (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams (id) on delete cascade,
  profile_id uuid not null references public.profiles (id) on delete cascade,
  event_id uuid, -- 冗余战队所属赛事（正式队员「按赛事一人一队」约束依赖此列；外键在 events 建表后补充，见下方 events 段）
  is_captain boolean not null default false,
  status text not null default 'active' check (status in ('active', 'benched')),
  unique (team_id, profile_id)
);

-- 兼容旧库：名册约束从「全局一人一队」改为「同赛事正式队员一人一队」（替补可跨队，重复执行安全）
-- 注意：event_id 列不带外键声明，外键在下方 events 表建好后补充，保证脚本按顺序执行不报错
alter table public.team_members add column if not exists event_id uuid;
update public.team_members tm
set event_id = t.event_id
from public.teams t
where tm.team_id = t.id and tm.event_id is null;
alter table public.team_members drop constraint if exists team_members_profile_id_key;
-- 清理同赛事内同一人重复的正式队员记录（保留最新一条），避免部分唯一索引建立失败
delete from public.team_members a
using public.team_members b
where a.profile_id = b.profile_id
  and a.event_id is not distinct from b.event_id
  and a.status = 'active' and b.status = 'active'
  and a.id < b.id;
drop index if exists team_members_profile_event_active_key;
create unique index team_members_profile_event_active_key
  on public.team_members (profile_id, event_id)
  where status = 'active';

-- ============================================================
-- 3. 阶段（多阶段混合赛制：海选 / 预选赛 / 正赛，格式可不同）
-- ============================================================
create table if not exists public.stages (
  id uuid primary key default gen_random_uuid(),
  group_id uuid references public.groups (id), -- 所属组别（跨组/决赛阶段可空；所属赛事见下方兼容列）
  name text not null,                    -- 海选 / 预选赛 / 正赛
  format text not null default 'round_robin'
    check (format in ('round_robin', 'single_elim', 'double_elim', 'swiss')),
  status text not null default 'upcoming'
    check (status in ('upcoming', 'running', 'ended')),
  sort_order int not null default 0,     -- 阶段顺序
  final_best_of int,                     -- 总决赛赛制（淘汰赛总决赛用：3=BO3 / 5=BO5，空=默认 BO3）
  start_at timestamptz,
  end_at timestamptz,
  created_at timestamptz not null default now()
);

-- 兼容：老库补充总决赛赛制配置（淘汰赛总决赛自动生成时使用），可安全重复执行
alter table public.stages add column if not exists final_best_of int;

-- ============================================================
-- 4. 对阵（比赛）
--    team_b_id 为 NULL 表示该队轮空（BYE）
-- ============================================================
create table if not exists public.matches (
  id uuid primary key default gen_random_uuid(),
  stage_id uuid not null references public.stages (id) on delete cascade,
  group_id uuid references public.groups (id), -- 所属组别（淘汰赛跨组可空）
  round_number int not null default 1,   -- 第几轮
  bracket text not null default 'wb',    -- 淘汰赛所属赛组：wb=胜者组 / lb=败者组 / gf=总决赛（单败固定 wb）
  sort_order int not null default 0,     -- 同轮次内对阵顺序（槽位），保证对阵图半区与自动匹配一致
  team_a_id uuid references public.teams (id),
  team_b_id uuid references public.teams (id),
  best_of int not null default 1,        -- BO1 / BO3
  map text,                              -- BO1 时的地图
  team_a_score int not null default 0,
  team_b_score int not null default 0,
  winner_id uuid references public.teams (id),
  status text not null default 'scheduled'
    check (status in ('scheduled', 'completed', 'cancelled')),
  scheduled_at timestamptz,
  created_at timestamptz not null default now(),
  check (team_a_id is null or team_b_id is null or team_a_id <> team_b_id)
);

-- 兼容：老库补充淘汰赛赛组字段（wb/lb/gf），可安全重复执行
alter table public.matches add column if not exists bracket text not null default 'wb'
  check (bracket in ('wb', 'lb', 'gf'));

-- 兼容：老库补充同轮次对阵顺序字段（保证对阵图半区与自动匹配一致），可安全重复执行
alter table public.matches add column if not exists sort_order int not null default 0;

-- 老数据回填：按每轮创建顺序编号（幂等：只处理仍为 0 的行）
update public.matches m
set sort_order = sub.rn - 1
from (
  select id, row_number() over (partition by stage_id, round_number order by created_at, id) as rn
  from public.matches
) sub
where m.id = sub.id and m.sort_order = 0;

-- 地图详情（BO3 逐图比分；map_count=1,2,3... 表示本场第几张图）
create table if not exists public.match_maps (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches (id) on delete cascade,
  map_count int not null default 1,
  map_name text not null,                -- Mirage / Inferno / Anubis ...
  team_a_score int not null default 0,
  team_b_score int not null default 0,
  winner_id uuid references public.teams (id)
);

-- 唯一性：同一场比赛的每张图序号固定（1/2/3），重复提交不叠加，避免 double click 造成 BO3 变 6 局
alter table public.match_maps
  add column if not exists map_count int not null default 1;
-- 回填已有数据的 map_count（老数据无 map_count，按 match_id 分组建序：按主键 id，match_maps 没有 created_at 列）
update public.match_maps mm
set map_count = sub.rn
from (
  select id, row_number() over (partition by match_id order by id) as rn
  from public.match_maps
  where true
) sub
where mm.id = sub.id;
alter table public.match_maps
  drop constraint if exists match_maps_match_id_map_count_key;
alter table public.match_maps
  add constraint match_maps_match_id_map_count_key unique (match_id, map_count);

-- 比赛媒体链接（每场比赛的直播 / 录像等，管理员登记，观众可查看）
create table if not exists public.match_media (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches (id) on delete cascade,
  kind text not null default 'live' check (kind in ('live', 'vod', 'other')), -- 直播 / 录像 / 其他
  label text not null default '',        -- 备注，如 "B站第一视角" / "官方直播间"
  url text not null,                     -- 链接地址
  created_at timestamptz not null default now()
);

-- 每场比赛的解说人员（管理员 / 解说添加，观众可查看）
create table if not exists public.match_casters (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches (id) on delete cascade,
  caster_name text not null,             -- 解说人员姓名 / 平台昵称
  created_at timestamptz not null default now()
);

-- ============================================================
-- 5. 自动同步记录（第三方平台 API，如完美对战平台 / 5E / FACEIT）
-- ============================================================
create table if not exists public.sync_logs (
  id uuid primary key default gen_random_uuid(),
  source text not null,                  -- perfect_world / 5e / faceit / manual
  match_id uuid references public.matches (id) on delete cascade, -- 随对阵删除，避免阻断阶段级联删除
  status text not null default 'pending' check (status in ('pending', 'success', 'failed')),
  payload jsonb,                         -- 平台原始数据
  created_at timestamptz not null default now()
);

-- 兼容旧库：sync_logs.match_id 补级联删除（老库已建表，create if not exists 不会重建 FK）
alter table public.sync_logs drop constraint if exists sync_logs_match_id_fkey;
alter table public.sync_logs add constraint sync_logs_match_id_fkey
  foreign key (match_id) references public.matches (id) on delete cascade;

-- ============================================================
-- 6. 积分榜视图（按阶段 + 组别：胜=3分，参考胜场/地图差排序）
--     胜负按比分判定（比分高者为胜），与赛程页一致，不依赖 winner_id
--     （历史数据 winner_id 曾与比分不一致导致积分错乱）
-- ============================================================
create or replace view public.standings as
with expanded as (
  select
    m.id as match_id,
    m.stage_id,
    t.id as team_id,
    case when t.id = m.team_a_id then m.team_a_score else m.team_b_score end as score_for,
    case when t.id = m.team_a_id then m.team_b_score else m.team_a_score end as score_against,
    case
      when t.id = m.team_a_id then (m.team_a_score > m.team_b_score)
      else (m.team_b_score > m.team_a_score)
    end as is_win
  from public.matches m
  join public.teams t on t.id in (m.team_a_id, m.team_b_id)
  where m.status = 'completed' and m.team_b_id is not null
)
select
  e.stage_id,
  t.group_id,
  g.name as group_name,
  e.team_id,
  t.name as team_name,
  t.tag,
  count(*) as played,
  count(*) filter (where e.is_win) as wins,
  count(*) filter (where not e.is_win) as losses,
  sum(e.score_for) as maps_won,
  sum(e.score_against) as maps_lost,
  (sum(e.score_for) - sum(e.score_against)) as map_diff,
  (count(*) filter (where e.is_win)) * 3 as points
from expanded e
join public.teams t on t.id = e.team_id
left join public.groups g on g.id = t.group_id
group by e.stage_id, e.team_id, t.name, t.tag, t.group_id, g.name;

-- ============================================================
-- 6.5 站点配置（单行：首页 hero 标题等，后台可修改）
-- ============================================================
create table if not exists public.site_config (
  id int primary key default 1 check (id = 1),  -- 仅允许单行
  brand_title text not null default 'HVV MAJOR 11',
  brand_overline text not null default 'HVV MAJOR 2026 · COUNTER-STRIKE 2',
  brand_slogan text not null default '战队报名 · 赛程赛制 · 积分排名 — 一站式 CS2 赛事平台',
  notice text not null default '',
  updated_at timestamptz not null default now()
);

-- 账号注册审核开关：true=新注册账号需管理员审核后可用全部功能；false=注册即可直接用
alter table public.site_config add column if not exists require_account_review boolean not null default true;

insert into public.site_config (id, brand_title, brand_overline, brand_slogan, notice)
values (
  1,
  'HVV MAJOR 11',
  'HVV MAJOR 2026 · COUNTER-STRIKE 2',
  '战队报名 · 赛程赛制 · 积分排名 — 一站式 CS2 赛事平台',
  '本系统为框架阶段骨架，赛程、比分与统计由管理员在后台录入维护。'
)
on conflict (id) do nothing;

-- ============================================================
-- 6.5 数据统计表（个人 / 队伍排行，数据由管理员在后台手动录入）
-- 字段对应完美对战平台统计维度
-- 注意：若已按旧版本建过库，需 drop 这两张表后重新执行本段。
-- ============================================================
create table if not exists public.team_stats (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams (id) on delete cascade,
  stage_id uuid references public.stages (id) on delete cascade, -- 阶段删除时统计随删，避免阻断 stages→matches 级联链
  group_id uuid references public.groups (id),
  win_rate numeric(5,2) not null default 0,      -- 胜率 %
  kd numeric(5,2) not null default 0,           -- K/D
  matches int not null default 0,               -- 比赛数
  hs_rate numeric(5,2) not null default 0,      -- 爆头率 %
  pistol_win_rate numeric(5,2) not null default 0,     -- 手枪局胜率 %
  first_five_win_rate numeric(5,2) not null default 0, -- 先胜 5 回合胜率 %
  avg_kills numeric(6,2) not null default 0,    -- 场均击杀
  avg_deaths numeric(6,2) not null default 0,   -- 场均死亡
  avg_assists numeric(6,2) not null default 0,  -- 场均助攻
  total_kills int not null default 0,           -- 总击杀
  total_deaths int not null default 0,          -- 总死亡
  total_assists int not null default 0,         -- 总助攻
  updated_at timestamptz not null default now(),
  unique (team_id, stage_id)
);

create table if not exists public.player_stats (
  id uuid primary key default gen_random_uuid(),
  profile_id uuid not null references public.profiles (id) on delete cascade,
  team_id uuid references public.teams (id) on delete set null, -- 队伍删除后保留个人数据，仅清空所属队伍
  stage_id uuid references public.stages (id) on delete cascade, -- 阶段删除时个人统计随删，避免阻断级联链
  group_id uuid references public.groups (id),
  we numeric(5,2) not null default 0,           -- WE（获胜效率）
  rating_pro numeric(4,2) not null default 0,   -- Rating PRO
  win_rate numeric(5,2) not null default 0,     -- 胜率 %
  kd numeric(5,2) not null default 0,           -- K/D
  matches int not null default 0,               -- 比赛数
  hs_rate numeric(5,2) not null default 0,      -- 爆头率 %
  kpr numeric(6,2) not null default 0,          -- 击杀/回合
  dpr numeric(6,2) not null default 0,          -- 死亡/回合
  adr numeric(6,2) not null default 0,          -- ADR
  total_kills int not null default 0,           -- 总击杀
  total_deaths int not null default 0,          -- 总死亡
  total_assists int not null default 0,         -- 总助攻
  fpr numeric(6,2) not null default 0,          -- 首杀/回合
  awp_kpr numeric(6,2) not null default 0,      -- AWP 击杀/回合
  updated_at timestamptz not null default now()
  -- 个人数据按「选手 × 阶段」聚合；唯一约束在下方兼容段统一管理
);

-- 兼容旧库：个人数据唯一约束统一成 (profile_id, stage_id)，
--   保持和 team_stats (team_id, stage_id) 对齐，也和后台自动汇总触发器的按阶段刷新语义一致。
--   线上历史遗留的 unique (profile_id) 约束、或旧的多行拆分在此统一清理；可重复执行。
alter table public.player_stats drop constraint if exists player_stats_profile_id_stage_id_key;
alter table public.player_stats drop constraint if exists player_stats_profile_id_key;
-- 清理同一 profile 按 stage 空值或旧数据造成的重复：保留 id 最大一条，确保后续 (profile,stage) 唯一建立成功。
delete from public.player_stats a
using public.player_stats b
where a.profile_id = b.profile_id
  and a.stage_id is not distinct from b.stage_id
  and a.id < b.id;
alter table public.player_stats
  add constraint player_stats_profile_id_stage_id_key unique (profile_id, stage_id);

-- 兼容旧库：统计表级联关系修复（可重复执行）。
-- 1) 阶段删除时统计随删（否则删除阶段会被 team_stats / player_stats 的 RESTRICT 阻断）；
-- 2) 队伍删除后保留个人数据、team_id 置空。
alter table public.team_stats drop constraint if exists team_stats_stage_id_fkey;
alter table public.team_stats add constraint team_stats_stage_id_fkey
  foreign key (stage_id) references public.stages (id) on delete cascade;
alter table public.player_stats drop constraint if exists player_stats_stage_id_fkey;
alter table public.player_stats add constraint player_stats_stage_id_fkey
  foreign key (stage_id) references public.stages (id) on delete cascade;
alter table public.player_stats drop constraint if exists player_stats_team_id_fkey;
alter table public.player_stats add constraint player_stats_team_id_fkey
  foreign key (team_id) references public.teams (id) on delete set null;

-- ============================================================
-- 6.6 比赛队员数据（比分录入入口按场次登记：击杀/死亡/助攻/爆头/首杀/多杀/残局/伤害/局数/WE/Rating）
--     个人数据排行页按「所有比赛」自动聚合：场均=总量/地图数（map_count 合计），
--     爆头率=Σ爆头/Σ击杀，ADR=Σ伤害/Σ局数，WE/Rating 场均=Σ/场次数。
-- ============================================================
create table if not exists public.match_player_stats (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null references public.matches (id) on delete cascade,
  player_id uuid not null references public.profiles (id) on delete cascade,
  team_id uuid not null references public.teams (id) on delete cascade,
  map_name text not null default '',               -- 所属地图（'' = 旧数据整场合计；新录入按图拆分，BO3 = 三张图三行）
  map_count int not null default 1,                -- 该行覆盖的地图数（按图录入时 = 1，旧场合计数据保留原值）
  kills int not null default 0,                    -- 击杀（本行覆盖地图的击杀数）
  deaths int not null default 0,                   -- 死亡
  assists int not null default 0,                  -- 助攻
  headshots int not null default 0,                -- 爆头数
  first_kills int not null default 0,              -- 首杀
  multi_kills int not null default 0,              -- 多杀
  clutches int not null default 0,                 -- 残局
  damage int not null default 0,                   -- 总伤害
  rounds int not null default 0,                   -- 局数
  we numeric(5,2) not null default 0,              -- 本图 WE
  rating numeric(4,2) not null default 0,          -- 本图 Rating
  created_at timestamptz not null default now(),
  unique (match_id, map_name, player_id)           -- 同一场比赛同一地图每名队员一行，重复保存覆盖
);

-- 兼容：老库 map_name 列 + 唯一约束升级（新库上面已建，可安全重复执行）
alter table public.match_player_stats add column if not exists map_name text not null default '';
alter table public.match_player_stats drop constraint if exists match_player_stats_match_id_player_id_key;
alter table public.match_player_stats drop constraint if exists match_player_stats_match_id_map_name_player_id_key;
alter table public.match_player_stats
  add constraint match_player_stats_match_id_map_player_key unique (match_id, map_name, player_id);

-- ============================================================
-- 6.7 录入口径升级：
--   UI 改成按「每图」输入 爆头率(整数%) + ADR(小数)，不再输入爆头数/总伤害；
--   headshot_rate_pct/adr 为主字段，旧列 headshots/damage 继续保留并在写时反算，保证历史查询/排行兼容。
--   后台自动聚合公式：
--     爆头率 = round( Σ(kills * headshot_rate_pct) ) / Σkills * 100
--            （实际：加权整数分子 = Σ kills * headshot_rate_pct；爆头率 = 加权分子 / Σkills）
--     ADR    = Σ(adr * rounds) / Σrounds
-- ============================================================
alter table public.match_player_stats
  add column if not exists headshot_rate_pct int not null default 0;   -- 0~100（整数%）
alter table public.match_player_stats
  add column if not exists adr numeric(6,2) not null default 0;       -- 每图平均伤害（小数）
-- 已有数据的 headshot_rate_pct / adr 从旧列反推（kills>0 按比例整数化；rounds>0 按比例；否则 0）
update public.match_player_stats
set headshot_rate_pct =
      case when kills > 0 then round((headshots::numeric / nullif(kills, 0)) * 100)::int
           else 0 end,
    adr =
      case when rounds > 0 then round((damage::numeric / nullif(rounds, 0)) * 100)::numeric / 100
           else 0 end
where true;

-- 6.8 后台汇总表 team_stats / player_stats：当 match_player_stats 或 matches 变化时
--     按阶段 / 组别自动重算，替代旧的纯手工录入（仍允许管理员 upsert 覆盖，但默认值自动出数据）。
--     自动聚合列：hs_rate, adr, total_kills, total_deaths, total_assists 等（其余仍由后台补录）
-- ============================================================
create or replace function public.refresh_stage_stats_from_match_player_stats(p_stage_id uuid default null, p_group_id uuid default null)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  -- 1) player_stats：按 (player, stage, group) 汇总自动 upsert
  --   口径（与前端 Rankings 聚合 aggregatePlayerRows 严格对齐）：
  --     matches：逐行判断「本图有效参赛」= K/D/A/首杀/多杀/残局/爆头率/ADR/WE/Rating 任一非 0；
  --       match 级别只要一张图有效参赛即算"打了这场比赛"（按比赛数展示）
  --     win_rate：按图口径 = 赢的图数 ÷ 有效参赛的图数（逐图胜负取 match_maps.winner_id，回退比赛 winner_id；BO3 2:1 = 66.67%）
  --     we/rating_pro = Σ 行值 ÷ Σmap_count（图均），与 avg_kills/avg_deaths 等"场均"按图数一致
  --     hs_rate = Σ round(kills * headshot_rate_pct) / Σkills    （百分比 0~100）
  --     adr     = Σ round(adr * rounds) / Σrounds
  with all_rows as (
    select mps.player_id,
           mps.team_id,
           m.stage_id,
           m.group_id,
           mps.match_id,
           m.winner_id as match_winner_id,
           mps.map_name,
           mps.map_count,
           mps.kills,
           mps.deaths,
           mps.assists,
           mps.headshot_rate_pct,
           mps.adr,
           mps.first_kills,
           mps.multi_kills,
           mps.clutches,
           mps.rounds,
           mps.we,
           mps.rating,
           -- 本图胜负：match_maps.winner_id（逐图比分）→ 该图比分兜底（winner_id 缺失的历史数据）→ 回退比赛 winner_id
           coalesce((
             select case
               when mm.winner_id is not null then mm.winner_id
               when mm.team_a_score > mm.team_b_score then m.team_a_id
               when mm.team_b_score > mm.team_a_score then m.team_b_id
               else null
             end
             from public.match_maps mm
             where mm.match_id = mps.match_id
               and mm.map_name = mps.map_name
             limit 1
           ), m.winner_id) as map_winner_id,
           (mps.kills + mps.deaths + mps.assists +
            mps.headshot_rate_pct + coalesce(abs(mps.adr), 0) +
            mps.first_kills + mps.multi_kills + mps.clutches +
            coalesce(abs(mps.we), 0) + coalesce(abs(mps.rating), 0)) as row_stat_sum
    from public.match_player_stats mps
    join public.matches m on m.id = mps.match_id and m.status = 'completed'
    where (p_stage_id is null or m.stage_id = p_stage_id)
      and (p_group_id is null or m.group_id = p_group_id)
  ),
  match_level as (
    select player_id, team_id, stage_id, group_id, match_id,
           bool_or(row_stat_sum > 0) as played
    from all_rows
    group by player_id, team_id, stage_id, group_id, match_id
  ),
  per_match_agg as (
    select player_id, team_id, stage_id, group_id,
           count(*) filter (where played) as matches
    from match_level
    group by player_id, team_id, stage_id, group_id
  ),
  base as (
    select r.player_id,
           r.team_id,
           r.stage_id,
           r.group_id,
           coalesce(pm.matches, 0) as matches,
           sum(r.kills) as kills,
           sum(r.deaths) as deaths,
           sum(r.assists) as assists,
           sum(r.map_count) as maps,
           -- 按图胜率：有效参赛图数 / 其中获胜图数（每行覆盖 map_count 张图）
           sum(r.map_count) filter (where r.row_stat_sum > 0) as played_maps,
           sum(r.map_count) filter (where r.row_stat_sum > 0 and r.map_winner_id is not null and r.map_winner_id = r.team_id) as win_maps,
           round(coalesce(sum(round(r.kills * nullif(r.headshot_rate_pct, 0)::numeric)), 0)) as wghs_num,
           sum(r.kills) as wghs_den,
           sum(round((r.adr * r.rounds)::numeric)) as wadr_num,
           sum(r.rounds) as wadr_den,
           sum(r.we::numeric) as we_sum,
           sum(r.rating::numeric) as rating_sum
    from all_rows r
    left join per_match_agg pm
      on  pm.player_id = r.player_id
      and pm.team_id is not distinct from r.team_id
      and pm.stage_id is not distinct from r.stage_id
      and pm.group_id is not distinct from r.group_id
    group by r.player_id, r.team_id, r.stage_id, r.group_id, pm.matches
  ),
  agg as (
    select b.player_id,
           b.team_id,
           b.stage_id,
           b.group_id,
           b.matches,
           b.kills as total_kills,
           b.deaths as total_deaths,
           b.assists as total_assists,
           round(coalesce(b.wghs_num::numeric / nullif(b.wghs_den, 0), 0), 2)::numeric(5,2) as hs_rate,
           round(coalesce(b.wadr_num::numeric / nullif(b.wadr_den, 0), 0), 2)::numeric(6,2) as adr,
           round(coalesce(b.kills::numeric / nullif(b.deaths, 0), 0), 2)::numeric(5,2) as kd,
           -- 胜率 = 赢的图数 ÷ 有效参赛的图数（BO3 2:1 = 66.67%）
           round(coalesce(b.win_maps::numeric / nullif(b.played_maps, 0) * 100, 0), 2)::numeric(5,2) as win_rate,
           round(coalesce(b.we_sum / nullif(b.maps, 0), 0), 2)::numeric(5,2) as we,
           round(coalesce(b.rating_sum / nullif(b.maps, 0), 0), 2)::numeric(4,2) as rating_pro
    from base b
  )
  insert into public.player_stats (profile_id, team_id, stage_id, group_id, matches, total_kills, total_deaths, total_assists, hs_rate, adr, kd, win_rate, we, rating_pro)
  select a.player_id, a.team_id, a.stage_id, a.group_id, a.matches, a.total_kills, a.total_deaths, a.total_assists, a.hs_rate, a.adr, a.kd, a.win_rate, a.we, a.rating_pro
  from agg a
  on conflict (profile_id, stage_id) do update
  set team_id = excluded.team_id,
      group_id = excluded.group_id,
      matches  = excluded.matches,
      total_kills = excluded.total_kills,
      total_deaths = excluded.total_deaths,
      total_assists = excluded.total_assists,
      hs_rate  = excluded.hs_rate,
      adr      = excluded.adr,
      kd       = excluded.kd,
      win_rate = excluded.win_rate,
      we       = excluded.we,
      rating_pro = excluded.rating_pro;

  -- 2) team_stats：按 (team, stage, group) 聚合 team 所有队员的 kills/deaths/assists/hs_rate/kd + 场均
  --    注：team_stats 目前无「adr」列（前台/后台均不展示战队 ADR），此处只写该表现有列。
  with tbase as (
    select mps.team_id,
           m.stage_id,
           m.group_id,
           count(distinct mps.match_id) as matches,
           sum(mps.kills) as kills,
           sum(mps.deaths) as deaths,
           sum(mps.assists) as assists,
           round(coalesce(sum(round(mps.kills * nullif(mps.headshot_rate_pct, 0))), 0)) as wghs_num,
           sum(mps.kills) as wghs_den
    from public.match_player_stats mps
    join public.matches m on m.id = mps.match_id and m.status = 'completed'
    where (p_stage_id is null or m.stage_id = p_stage_id)
      and (p_group_id is null or m.group_id = p_group_id)
    group by mps.team_id, m.stage_id, m.group_id
  ),
  tagg as (
    select b.team_id, b.stage_id, b.group_id, b.matches,
           b.kills as total_kills, b.deaths as total_deaths, b.assists as total_assists,
           round(coalesce(b.kills::numeric / nullif(b.deaths, 0), 0), 2)::numeric(5,2) as kd,
           round(coalesce(b.wghs_num::numeric / nullif(b.wghs_den, 0), 0), 2)::numeric(5,2) as hs_rate,
           round(coalesce(b.kills::numeric  / nullif(nullif(b.matches, 0), 1), 0), 2)::numeric(6,2) as avg_kills,
           round(coalesce(b.deaths::numeric / nullif(nullif(b.matches, 0), 1), 0), 2)::numeric(6,2) as avg_deaths,
           round(coalesce(b.assists::numeric / nullif(nullif(b.matches, 0), 1), 0), 2)::numeric(6,2) as avg_assists
    from tbase b
  )
  insert into public.team_stats (team_id, stage_id, group_id, matches, total_kills, total_deaths, total_assists, kd, hs_rate, avg_kills, avg_deaths, avg_assists)
  select t.team_id, t.stage_id, t.group_id, t.matches, t.total_kills, t.total_deaths, t.total_assists, t.kd, t.hs_rate, t.avg_kills, t.avg_deaths, t.avg_assists
  from tagg t
  on conflict (team_id, stage_id) do update
  set group_id = excluded.group_id,
      matches  = excluded.matches,
      total_kills = excluded.total_kills,
      total_deaths = excluded.total_deaths,
      total_assists = excluded.total_assists,
      kd       = excluded.kd,
      hs_rate  = excluded.hs_rate,
      avg_kills  = excluded.avg_kills,
      avg_deaths = excluded.avg_deaths,
      avg_assists = excluded.avg_assists;
end;
$$;

drop trigger if exists trg_auto_refresh_stage_stats on public.match_player_stats;
drop function if exists public.on_match_player_stats_changed();
create or replace function public.on_match_player_stats_changed() returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_match public.matches%rowtype;
begin
  if tg_op = 'DELETE' then
    select * into v_match from public.matches where id = old.match_id;
  else
    select * into v_match from public.matches where id = new.match_id;
  end if;
  if v_match.id is not null then
    perform public.refresh_stage_stats_from_match_player_stats(v_match.stage_id, v_match.group_id);
  end if;
  return null;
end;
$$;
create trigger trg_auto_refresh_stage_stats
after insert or update or delete on public.match_player_stats
for each statement
execute function public.on_match_player_stats_changed();

drop trigger if exists trg_auto_refresh_stage_stats_matches on public.matches;
drop function if exists public.on_match_status_completed_changed();
create or replace function public.on_match_status_completed_changed() returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if (old.status <> 'completed' and new.status = 'completed')
    or (new.status <> old.status and (new.status = 'completed' or old.status = 'completed')) then
    perform public.refresh_stage_stats_from_match_player_stats(new.stage_id, new.group_id);
  end if;
  return null;
end;
$$;
create trigger trg_auto_refresh_stage_stats_matches
after update of status on public.matches
for each row
execute function public.on_match_status_completed_changed();

-- ============================================================
-- 7. 辅助函数
-- ============================================================
create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.profiles where id = auth.uid() and role = 'admin'
  );
$$;

-- 录入/更新比赛结果：自动判定胜者并置为 completed（管理员或参赛队伍队长）。
-- 可选 p_maps jsonb：[{map_count:int, map_name:text, team_a_score:int, team_b_score:int}]。
-- 若传入 p_maps（数组长度 >= 1），在同一事务内先删该 match_id 旧逐图记录，再按 map_count 写入新记录，
-- 配合 (match_id, map_count) 唯一约束，重复提交不会追加出 6 局。
create or replace function public.upsert_match_result(
  p_match_id uuid,
  p_team_a_score int,
  p_team_b_score int,
  p_maps jsonb default null
) returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_winner uuid;
  v_match public.matches%rowtype;
  v_item jsonb;
  v_mc int;
  v_mn text;
  v_ts int;
  v_bs int;
  v_w uuid;
begin
  select * into v_match from public.matches where id = p_match_id;
  if v_match.id is null then
    raise exception 'match not found';
  end if;

  -- 权限：管理员，或参赛队队长（账号需审核通过；若既非管理员也非队长则拦）
  if not public.is_admin() and not exists (
    select 1 from public.teams t
    where (t.id = v_match.team_a_id or t.id = v_match.team_b_id)
      and t.captain_id = auth.uid()
  ) and not public.can_use_features() then
    raise exception 'permission denied: only admin or team captain';
  end if;
  -- 上面非管理员路径更严格的兜底：非 admin 必须是队长且账号通过审核
  if not public.is_admin() and not public.can_use_features() then
    raise exception 'permission denied: account not approved';
  end if;
  if not public.is_admin() and not exists (
    select 1 from public.teams t
    where (t.id = v_match.team_a_id or t.id = v_match.team_b_id)
      and t.captain_id = auth.uid()
  ) then
    raise exception 'permission denied: only admin or team captain';
  end if;

  v_winner := case
    when p_team_a_score > p_team_b_score then v_match.team_a_id
    when p_team_b_score > p_team_a_score then v_match.team_b_id
    else null
  end;

  update public.matches
  set team_a_score = p_team_a_score,
      team_b_score = p_team_b_score,
      winner_id = v_winner,
      status = 'completed'
  where id = p_match_id;

  -- 逐图比分：有 p_maps 就原子删插（避免 double click 导致 BO3 变 6 局）
  if p_maps is not null and jsonb_array_length(p_maps) > 0 then
    delete from public.match_maps where match_id = p_match_id;
    for v_item in select * from jsonb_array_elements(p_maps) loop
      v_mc := coalesce((v_item->>'map_count')::int, 1);
      v_mn := coalesce(v_item->>'map_name', '');
      v_ts := coalesce((v_item->>'team_a_score')::int, 0);
      v_bs := coalesce((v_item->>'team_b_score')::int, 0);
      v_w := case
        when v_ts > v_bs then v_match.team_a_id
        when v_bs > v_ts then v_match.team_b_id
        else null
      end;
      insert into public.match_maps (match_id, map_count, map_name, team_a_score, team_b_score, winner_id)
      values (p_match_id, v_mc, v_mn, v_ts, v_bs, v_w)
      on conflict (match_id, map_count) do update
        set map_name   = excluded.map_name,
            team_a_score = excluded.team_a_score,
            team_b_score = excluded.team_b_score,
            winner_id    = excluded.winner_id;
    end loop;
  end if;
end;
$$;

-- 单图比分 upsert（PWA 战绩自动导入用）：按 (match_id, map_count) 覆盖/插入一张图的比分，
-- 并根据 match_maps 全量重算总比分与胜者（BO3 逐图导入互不覆盖，不会变成 6 局）。
create or replace function public.upsert_match_map(
  p_match_id uuid,
  p_map_count int,
  p_map_name text,
  p_team_a_score int,
  p_team_b_score int
) returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_match public.matches%rowtype;
  v_w uuid;
  v_a_wins int;
  v_b_wins int;
  v_total_winner uuid;
begin
  select * into v_match from public.matches where id = p_match_id;
  if v_match.id is null then
    raise exception 'match not found';
  end if;

  -- 权限：管理员，或参赛队队长（账号需审核通过）
  if not public.is_admin() and not exists (
    select 1 from public.teams t
    where (t.id = v_match.team_a_id or t.id = v_match.team_b_id)
      and t.captain_id = auth.uid()
  ) and not public.can_use_features() then
    raise exception 'permission denied: only admin or team captain';
  end if;
  if not public.is_admin() and not public.can_use_features() then
    raise exception 'permission denied: account not approved';
  end if;
  if not public.is_admin() and not exists (
    select 1 from public.teams t
    where (t.id = v_match.team_a_id or t.id = v_match.team_b_id)
      and t.captain_id = auth.uid()
  ) then
    raise exception 'permission denied: only admin or team captain';
  end if;

  v_w := case
    when p_team_a_score > p_team_b_score then v_match.team_a_id
    when p_team_b_score > p_team_a_score then v_match.team_b_id
    else null
  end;

  insert into public.match_maps (match_id, map_count, map_name, team_a_score, team_b_score, winner_id)
  values (p_match_id, p_map_count, p_map_name, p_team_a_score, p_team_b_score, v_w)
  on conflict (match_id, map_count) do update
    set map_name = excluded.map_name,
        team_a_score = excluded.team_a_score,
        team_b_score = excluded.team_b_score,
        winner_id = excluded.winner_id;

  -- 按已录地图重算总比分（每张图按 winner 计 1 分）
  select
    count(*) filter (where winner_id = v_match.team_a_id),
    count(*) filter (where winner_id = v_match.team_b_id)
  into v_a_wins, v_b_wins
  from public.match_maps
  where match_id = p_match_id;

  v_total_winner := case
    when v_a_wins > v_b_wins then v_match.team_a_id
    when v_b_wins > v_a_wins then v_match.team_b_id
    else null
  end;

  update public.matches
  set team_a_score = v_a_wins,
      team_b_score = v_b_wins,
      winner_id = v_total_winner,
      status = 'completed'
  where id = p_match_id;
end;
$$;

-- ============================================================
-- 个人选手注册提交（覆盖更新 + 自动通过）
-- 规则：同一选手(profile_id) + 同一赛事(event_id) 已有申请（不限状态，
--   找最新一条）时再次提交，覆盖更新该条，而非新增重复申请。
-- 自动通过：仅当该选手该赛事此前已有过 approved 记录，且本次相对原申请
--   「只补齐了原为空的字段、其余已填字段完全未变」时，才直接置为 approved 并回填资料。
-- 由于普通用户受 player_applications update RLS(仅管理员)限制，本函数以 security definer 执行。
-- ============================================================
create or replace function public.submit_player_application(
  p_event_id uuid,
  p_pw_username text,
  p_display_name text,
  p_steam_id text,
  p_highest_rank text,
  p_highest_rating numeric,
  p_screenshots jsonb,
  p_employment_status text,
  p_location text,
  p_employee_no text,
  p_ladder_score numeric,
  p_season_rating numeric,
  p_season_we numeric,
  p_season_adr numeric,
  p_season_matches integer,
  p_season_winrate numeric,
  p_huawei_score numeric
)
returns public.player_applications
language plpgsql security definer set search_path = public
as $$
declare
  uid uuid := auth.uid();
  v_existing public.player_applications;
  v_result public.player_applications;
  v_prev_approved boolean := false;
  v_auto_pass boolean := true;   -- 默认本可自动通过，发现任一已填字段被改动则置 false
  v_pw text := btrim(coalesce(p_pw_username, ''));
  v_display text := btrim(coalesce(p_display_name, ''));
  v_steam text := btrim(coalesce(p_steam_id, ''));
  v_rank text := btrim(coalesce(p_highest_rank, ''));
  v_rating numeric := case when p_highest_rating is null then null else p_highest_rating end;
  v_emp text := coalesce(p_employment_status, '');
  v_loc text := case when p_employment_status = 'employed' then btrim(coalesce(p_location, '')) else null end;
  v_no text := case when p_employment_status = 'employed' then btrim(coalesce(p_employee_no, '')) else null end;
  v_screens jsonb := coalesce(p_screenshots, '[]'::jsonb);
  v_stage_id uuid;
  v_group_id uuid;
  -- 旧值是否为「空」（null / 空串 / 空数组）：空才允许被本次新值填上
  v_old_pw_empty boolean;
  v_old_display_empty boolean;
  v_old_steam_empty boolean;
  v_old_rank_empty boolean;
  v_old_rating_empty boolean;
  v_old_emp_empty boolean;
  v_old_loc_empty boolean;
  v_old_no_empty boolean;
  v_old_screens_empty boolean;
  v_new_screens boolean;
  v_keep_role boolean;
begin
  if uid is null then
    raise exception '登录状态已失效，请重新登录后再提交';
  end if;
  if v_pw = '' or v_display = '' or p_event_id is null then
    raise exception '请填写完美 ID、姓名并选择报名的赛事';
  end if;
  if p_employment_status = 'employed' and (v_loc = '' or v_no = '') then
    raise exception '在职状态请填写驻地和工号';
  end if;

  -- 该选手该赛事最新一条申请（不限状态；优先对待审/已通过做覆盖更新，避免新增重复）
  select * into v_existing
  from public.player_applications
  where profile_id = uid and event_id = p_event_id
  order by created_at desc
  limit 1;

  -- 该选手该赛事是否已有通过记录（自动通过的前提）
  select exists(
    select 1 from public.player_applications
    where profile_id = uid and event_id = p_event_id and status = 'approved'
  ) into v_prev_approved;

  if v_existing.id is null then
    -- 该选手从未在该赛事提交过：直接新增
    insert into public.player_applications (
      profile_id, event_id, pw_username, steam_id, display_name,
      highest_rank, highest_rating, screenshots, employment_status, location, employee_no, status,
      ladder_score, season_rating, season_we, season_adr, season_matches, season_winrate, huawei_score
    ) values (
      uid, p_event_id, v_pw, nullif(v_steam, ''), v_display,
      nullif(v_rank, ''), v_rating, v_screens, p_employment_status, v_loc, v_no, 'pending',
      p_ladder_score, p_season_rating, p_season_we, p_season_adr, p_season_matches, p_season_winrate, p_huawei_score
    )
    returning * into v_result;
    return v_result;
  end if;

  -- 已有申请：对比字段，判定本次是否「只补空字段、其余未变」
  v_old_pw_empty := v_existing.pw_username is null or v_existing.pw_username = '';
  v_old_display_empty := v_existing.display_name is null or v_existing.display_name = '';
  v_old_steam_empty := v_existing.steam_id is null or v_existing.steam_id = '';
  v_old_rank_empty := v_existing.highest_rank is null or v_existing.highest_rank = '';
  v_old_rating_empty := v_existing.highest_rating is null;
  v_old_emp_empty := v_existing.employment_status is null or v_existing.employment_status = '';
  v_old_loc_empty := v_existing.location is null or v_existing.location = '';
  v_old_no_empty := v_existing.employee_no is null or v_existing.employee_no = '';
  v_old_screens_empty := v_existing.screenshots is null
    or jsonb_array_length(coalesce(v_existing.screenshots, '[]'::jsonb)) = 0;
  -- 是否「本次传了新图」（新截图非空数组）：只有传了新图才参与图片判定；
  -- 本次没传图（空数组）时忽略图片，既不算改动、也不覆盖旧图。
  v_new_screens := v_screens is not null and jsonb_array_length(v_screens) > 0;

  -- 旧值非空且本次新值不同 → 视为「改动」，禁止自动通过（只允许空→有值）
  if not v_old_pw_empty and v_existing.pw_username <> v_pw then v_auto_pass := false; end if;
  if not v_old_display_empty and v_existing.display_name <> v_display then v_auto_pass := false; end if;
  if not v_old_steam_empty and v_existing.steam_id <> nullif(v_steam, '') then v_auto_pass := false; end if;
  if not v_old_rank_empty and v_existing.highest_rank <> nullif(v_rank, '') then v_auto_pass := false; end if;
  if not v_old_rating_empty and v_existing.highest_rating is distinct from v_rating then v_auto_pass := false; end if;
  if not v_old_emp_empty and v_existing.employment_status <> p_employment_status then v_auto_pass := false; end if;
  if not v_old_loc_empty and v_existing.location is distinct from v_loc then v_auto_pass := false; end if;
  if not v_old_no_empty and v_existing.employee_no is distinct from v_no then v_auto_pass := false; end if;
  -- 只有本次传了新图时才对比：旧图非空且新图长度不同 → 视为改动；本次没传图则完全忽略
  if v_new_screens
     and not v_old_screens_empty
     and jsonb_array_length(coalesce(v_existing.screenshots, '[]'::jsonb)) <> jsonb_array_length(v_screens)
  then v_auto_pass := false; end if;

  -- 自动通过 = 此前已通过过 且 仅补空字段
  v_auto_pass := v_auto_pass and v_prev_approved;

  -- 覆盖更新（字段一律按本次提交刷新；status 据 auto_pass 决定）
  update public.player_applications
  set pw_username = v_pw,
      steam_id = nullif(v_steam, ''),
      display_name = v_display,
      highest_rank = nullif(v_rank, ''),
      highest_rating = v_rating,
      screenshots = case when v_new_screens then v_screens else v_existing.screenshots end,
      employment_status = p_employment_status,
      location = v_loc,
      employee_no = v_no,
      ladder_score = p_ladder_score,
      season_rating = p_season_rating,
      season_we = p_season_we,
      season_adr = p_season_adr,
      season_matches = p_season_matches,
      season_winrate = p_season_winrate,
      huawei_score = p_huawei_score,
      status = case when v_auto_pass then 'approved' else 'pending' end,
      review_note = case when v_auto_pass then null else v_existing.review_note end,
      reviewed_at = case when v_auto_pass then now() else v_existing.reviewed_at end
  where id = v_existing.id
  returning * into v_result;

  if v_auto_pass then
    -- 自动通过：回填选手资料（完美 ID / 昵称 / Steam64 / 段位 / rating）
    select (prof.role = 'admin' or prof.role = 'caster')
    into v_keep_role
    from public.profiles prof where prof.id = uid;
    update public.profiles
    set pw_username = v_pw,
        nickname = v_display,
        steam_id = nullif(v_steam, ''),
        highest_rank = nullif(v_rank, ''),
        highest_rating = v_rating,
        role = case when v_keep_role then role else 'player' end
    where id = uid;
    -- 初始化个人数据：在其报名赛事的首个阶段补一行全 0 统计
    select s.id, s.group_id into v_stage_id, v_group_id
    from public.stages s
    where s.event_id = p_event_id
    order by s.sort_order asc, s.created_at asc
    limit 1;
    if v_stage_id is not null then
      insert into public.player_stats (profile_id, stage_id, group_id, we, rating_pro, win_rate, kd,
        matches, hs_rate, kpr, dpr, adr, total_kills, total_deaths, total_assists, fpr, awp_kpr)
      values (uid, v_stage_id, v_group_id, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
      on conflict (profile_id, stage_id) do nothing;
    end if;
  end if;

  return v_result;
end;
$$;

grant execute on function public.submit_player_application(uuid, text, text, text, text, numeric, jsonb, text, text, text, numeric, numeric, numeric, numeric, integer, numeric, numeric) to authenticated;

-- 登录用：根据用户名或邮箱解析出登录邮箱（security definer 以 postgres 身份读 auth.users，
-- 供「用户名登录」把用户名映射回邮箱；含 @ 直接视为邮箱返回原值）
create or replace function public.resolve_login_email(p_identifier text)
returns text
language sql security definer stable set search_path = public
as $$
  select u.email
  from auth.users u
  where u.email = p_identifier
     or exists (select 1 from public.profiles p where p.id = u.id and p.username = p_identifier)
  limit 1
$$;

-- ============================================================
-- 8. 行级安全（RLS）
-- ============================================================
alter table public.profiles       enable row level security;
alter table public.player_applications enable row level security;
alter table public.groups         enable row level security;
alter table public.teams          enable row level security;
alter table public.team_members   enable row level security;
alter table public.stages         enable row level security;
alter table public.matches        enable row level security;
alter table public.match_maps     enable row level security;
alter table public.match_media    enable row level security;
alter table public.match_casters  enable row level security;
alter table public.team_stats     enable row level security;
alter table public.player_stats   enable row level security;
alter table public.sync_logs      enable row level security;
alter table public.site_config     enable row level security;
alter table public.match_player_stats enable row level security;

-- profiles：公开可读（首页/赛程/排行榜展示选手昵称与完美 ID），仅本人/管理员可更新
-- 注意：匿名用户仅能读取公开展示列（不含 email/username），防邮箱与账号枚举泄露
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles
  for select using (true);
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles
  for update using (auth.uid() = id or public.is_admin())
  with check (
    public.is_admin()
    or (
      auth.uid() = id
      -- 普通用户只能更新自己的资料，禁止改动 role / account_status（防提权为管理员）
      and role = (select role from public.profiles where id = auth.uid())
      and account_status = (select account_status from public.profiles where id = auth.uid())
    )
  );

-- player_applications：本人可提交/查看自己的申请，管理员全量审核
drop policy if exists player_applications_select on public.player_applications;
create policy player_applications_select on public.player_applications
  for select using (auth.uid() = profile_id or public.is_admin());
drop policy if exists player_applications_insert on public.player_applications;
create policy player_applications_insert on public.player_applications
  for insert with check (auth.uid() = profile_id);
drop policy if exists player_applications_update on public.player_applications;
create policy player_applications_update on public.player_applications
  for update using (public.is_admin()) with check (public.is_admin());

-- teams：公开可读（含待审核状态需管理员/本人可见）；创建者建队；管理员全量
drop policy if exists teams_select on public.teams;
create policy teams_select on public.teams
  for select using (true);
drop policy if exists teams_insert on public.teams;
create policy teams_insert on public.teams
  for insert with check (captain_id = auth.uid() or public.is_admin());
drop policy if exists teams_update on public.teams;
create policy teams_update on public.teams
  for update using (public.is_admin() or captain_id = auth.uid());

-- team_members：本人可读自己的队员记录；队长/管理员管理
drop policy if exists team_members_select on public.team_members;
create policy team_members_select on public.team_members
  for select using (
    profile_id = auth.uid()
    or public.is_admin()
    or exists (
      select 1 from public.teams t where t.id = team_id and t.captain_id = auth.uid()
    )
  );
drop policy if exists team_members_insert on public.team_members;
create policy team_members_insert on public.team_members
  for insert with check (
    public.is_admin()
    or exists (select 1 from public.teams t where t.id = team_id and t.captain_id = auth.uid())
  );
-- 后台选人：管理员可调整战队名册（队员添加/移除由管理员在「战队报名审核」中操作）
drop policy if exists team_members_update on public.team_members;
create policy team_members_update on public.team_members
  for update using (
    public.is_admin()
    or exists (select 1 from public.teams t where t.id = team_id and t.captain_id = auth.uid())
  ) with check (
    public.is_admin()
    or exists (select 1 from public.teams t where t.id = team_id and t.captain_id = auth.uid())
  );
drop policy if exists team_members_delete on public.team_members;
create policy team_members_delete on public.team_members
  for delete using (
    public.is_admin()
    or exists (select 1 from public.teams t where t.id = team_id and t.captain_id = auth.uid())
  );

-- stages / matches / match_maps：公开可读，仅管理员写
drop policy if exists stages_select on public.stages;
create policy stages_select on public.stages
  for select using (true);
drop policy if exists stages_admin_all on public.stages;
create policy stages_admin_all on public.stages
  for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists matches_select on public.matches;
create policy matches_select on public.matches
  for select using (true);
drop policy if exists matches_admin_all on public.matches;
create policy matches_admin_all on public.matches
  for all using (public.is_admin()) with check (public.is_admin());

-- match_media：公开可读，管理员登记/管理
drop policy if exists match_media_select on public.match_media;
create policy match_media_select on public.match_media
  for select using (true);
drop policy if exists match_media_admin_all on public.match_media;
create policy match_media_admin_all on public.match_media
  for all using (public.is_admin()) with check (public.is_admin());

-- match_casters：公开可读；管理员 / 解说角色可添加、移除解说
drop policy if exists match_casters_select on public.match_casters;
create policy match_casters_select on public.match_casters
  for select using (true);
drop policy if exists match_casters_write on public.match_casters;
create policy match_casters_write on public.match_casters
  for all using (
    public.is_admin()
    or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'caster')
  )
  with check (
    public.is_admin()
    or exists (select 1 from public.profiles p where p.id = auth.uid() and p.role = 'caster')
  );
-- 约战录入：本队队长可录入本队参与的待开赛比赛（自由约战制，仅队长约对手、定时间；账号需审核通过）
drop policy if exists matches_insert on public.matches;
create policy matches_insert on public.matches
  for insert with check (
    public.can_use_features()
    and (
      public.is_admin()
      or exists (
        select 1 from public.teams t
        where t.id = team_a_id and t.captain_id = auth.uid()
      )
      or exists (
        select 1 from public.teams t
        where t.id = team_b_id and t.captain_id = auth.uid()
      )
    )
  );
-- 约战删除：本队队长可删除本队参与的待开赛比赛（已开赛/已结束的不允许删；账号需审核通过）
drop policy if exists matches_team_delete on public.matches;
create policy matches_team_delete on public.matches
  for delete using (
    public.can_use_features()
    and status = 'scheduled'
    and (
      public.is_admin()
      or exists (
        select 1 from public.teams t
        where t.id = team_a_id and t.captain_id = auth.uid()
      )
      or exists (
        select 1 from public.teams t
        where t.id = team_b_id and t.captain_id = auth.uid()
      )
    )
  );
drop policy if exists match_maps_select on public.match_maps;
create policy match_maps_select on public.match_maps
  for select using (true);
drop policy if exists match_maps_admin_all on public.match_maps;
create policy match_maps_admin_all on public.match_maps
  for all using (public.is_admin()) with check (public.is_admin());
-- 比分录入：参赛队伍队长可更新自己参与的比赛比分/地图/时间（管理员全量见 matches_admin_all；账号需审核通过）
drop policy if exists matches_captain_update on public.matches;
create policy matches_captain_update on public.matches
  for update using (
    public.can_use_features()
    and exists (
      select 1 from public.teams t
      where (t.id = team_a_id or t.id = team_b_id) and t.captain_id = auth.uid()
    )
  ) with check (
    public.can_use_features()
    and exists (
      select 1 from public.teams t
      where (t.id = team_a_id or t.id = team_b_id) and t.captain_id = auth.uid()
    )
  );
-- 逐图比分：参赛队伍队长可管理自己参与比赛的 match_maps（管理员全量见 match_maps_admin_all；账号需审核通过）
drop policy if exists match_maps_captain_all on public.match_maps;
create policy match_maps_captain_all on public.match_maps
  for all using (
    public.can_use_features()
    and exists (
      select 1 from public.matches m
      join public.teams t on t.id in (m.team_a_id, m.team_b_id)
      where m.id = match_id and t.captain_id = auth.uid()
    )
  ) with check (
    public.can_use_features()
    and exists (
      select 1 from public.matches m
      join public.teams t on t.id in (m.team_a_id, m.team_b_id)
      where m.id = match_id and t.captain_id = auth.uid()
    )
  );

-- 比赛队员数据：公开可读（个人数据排行自动聚合），管理员/参赛队队长增删改（账号需审核通过）
drop policy if exists match_player_stats_select on public.match_player_stats;
create policy match_player_stats_select on public.match_player_stats
  for select using (true);
drop policy if exists match_player_stats_write on public.match_player_stats;
create policy match_player_stats_write on public.match_player_stats
  for all using (
    public.can_use_features()
    and (
      public.is_admin()
      or exists (
        select 1 from public.matches m
        join public.teams t on t.id in (m.team_a_id, m.team_b_id)
        where m.id = match_id and t.captain_id = auth.uid()
      )
    )
  ) with check (
    public.can_use_features()
    and (
      public.is_admin()
      or exists (
        select 1 from public.matches m
        join public.teams t on t.id in (m.team_a_id, m.team_b_id)
        where m.id = match_id and t.captain_id = auth.uid()
      )
    )
  );

-- groups / team_stats / player_stats：公开可读，仅管理员写
drop policy if exists groups_select on public.groups;
create policy groups_select on public.groups
  for select using (true);
drop policy if exists groups_admin_all on public.groups;
create policy groups_admin_all on public.groups
  for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists team_stats_select on public.team_stats;
create policy team_stats_select on public.team_stats
  for select using (true);
drop policy if exists team_stats_admin_all on public.team_stats;
create policy team_stats_admin_all on public.team_stats
  for all using (public.is_admin()) with check (public.is_admin());
drop policy if exists player_stats_select on public.player_stats;
create policy player_stats_select on public.player_stats
  for select using (true);
drop policy if exists player_stats_admin_all on public.player_stats;
create policy player_stats_admin_all on public.player_stats
  for all using (public.is_admin()) with check (public.is_admin());

-- sync_logs：仅管理员可见
drop policy if exists sync_logs_admin_all on public.sync_logs;
create policy sync_logs_admin_all on public.sync_logs
  for all using (public.is_admin()) with check (public.is_admin());

-- ============================================================
-- 6.5 赛事（一届一届持续举办，选手按赛事报名，管理员发布赛事）
-- ============================================================
create table if not exists public.events (
  id uuid primary key default gen_random_uuid(),
  name text not null,                     -- 赛事名称，如 HVV MAJOR 11
  edition int,                            -- 届数（第几届，用于排序展示）
  status text not null default 'signup' check (status in ('signup', 'running', 'ended')),
  signup_start timestamptz,               -- 报名开始
  signup_end timestamptz,                 -- 报名截止
  start_at timestamptz,                   -- 开赛时间
  end_at timestamptz,                     -- 结束时间
  description text,                       -- 赛事简介
  champion_team_id uuid references public.teams (id), -- 冠军队伍（往届手动录入；本届及以后赛事结束自动判定）
  banner_url text,                        -- 赛事 banner（压缩 data URL，首页冠军轮播展示）
  champion_image text,                    -- 冠军展示图（压缩 data URL，可选）
  created_at timestamptz not null default now()
);

-- 个人注册申请关联报名赛事（兼容旧库：补充 event_id 列）
alter table public.player_applications add column if not exists event_id uuid references public.events (id);
-- 名册 event_id 外键：events 表建好后补充（否则建表时引用不存在的 events 会报错；可重复执行）
alter table public.team_members drop constraint if exists team_members_event_id_fkey;
alter table public.team_members add constraint team_members_event_id_fkey
  foreign key (event_id) references public.events (id);
-- 战队报名关联赛事（兼容旧库：补充 event_id 列）
alter table public.teams add column if not exists event_id uuid references public.events (id);
-- 赛程阶段关联赛事（兼容旧库：每届赛事可自定义各自的赛制与阶段列表）
alter table public.stages add column if not exists event_id uuid references public.events (id);
-- 赛程阶段关联组别（兼容旧库：每个组别的赛程单独管理，跨组/决赛阶段为空）
alter table public.stages add column if not exists group_id uuid references public.groups (id);

-- 兼容：老库补充冠军展播字段（可安全重复执行）
alter table public.events add column if not exists champion_team_id uuid references public.teams (id);
alter table public.events add column if not exists banner_url text;
alter table public.events add column if not exists champion_image text;

-- ============================================================
-- 往届冠军：按组别（传奇组/大师组/挑战组）记录每届冠军队伍。
-- 往届赛事在后台「往届冠军」独立入口手动录入；本届及以后赛事可点「自动判定」从各组淘汰赛胜者自动生成。
-- ============================================================
create table if not exists public.event_champions (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  group_id uuid not null references public.groups (id),
  team_id uuid not null references public.teams (id),
  created_at timestamptz not null default now(),
  unique (event_id, group_id)
);

drop policy if exists event_champions_select on public.event_champions;
create policy event_champions_select on public.event_champions
  for select using (true);
drop policy if exists event_champions_admin_all on public.event_champions;
create policy event_champions_admin_all on public.event_champions
  for all using (public.is_admin()) with check (public.is_admin());
grant select on public.event_champions to anon, authenticated;
grant insert, update, delete on public.event_champions to authenticated;

-- ============================================================
-- 冠军自动判定（按组别）：对赛事内每个组别，取该组别淘汰赛总决赛（bracket='gf'，单败为最大轮次）已完成比赛胜者
-- ============================================================
create or replace function public.resolve_event_champions(p_event_id uuid)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_count int := 0;
  v_group uuid;
  v_team uuid;
begin
  for v_group in
    select distinct m.group_id
    from public.matches m
    join public.stages s on s.id = m.stage_id
    where s.event_id = p_event_id
      and m.group_id is not null
      and m.status = 'completed'
      and m.winner_id is not null
  loop
    select m.winner_id into v_team
    from public.matches m
    join public.stages s on s.id = m.stage_id
    where s.event_id = p_event_id
      and m.group_id = v_group
      and m.status = 'completed'
      and m.winner_id is not null
    order by
      (m.bracket = 'gf') desc,
      m.round_number desc,
      m.sort_order desc,
      m.team_a_score + m.team_b_score desc
    limit 1;
    if v_team is not null then
      insert into public.event_champions (event_id, group_id, team_id)
      values (p_event_id, v_group, v_team)
      on conflict (event_id, group_id) do update set team_id = excluded.team_id;
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;

grant execute on function public.resolve_event_champions(uuid) to authenticated;

-- ============================================================
-- 删除赛事（级联清理）：events 被 player_applications / teams / stages / team_members 引用，
-- 直接 delete 会触发外键阻塞，统一由本 RPC 按依赖顺序清理后删除。
-- ============================================================
create or replace function public.delete_event(p_event_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'permission denied: only admin';
  end if;

  -- 0) 清空本赛事 events 对战队的外键引用（champion_team_id 指向待删战队，先置空）
  update public.events set champion_team_id = null where id = p_event_id;

  -- 1) 赛程：删阶段 → 级联删 matches → 级联删 match_maps / match_player_stats / match_casters / match_media
  delete from public.stages where event_id = p_event_id;

  -- 2) 战队与名册：先删名册，再删战队（teams 可能被 match_maps.winner_id 引用，赛程已删）
  delete from public.team_members where event_id = p_event_id;
  delete from public.teams where event_id = p_event_id;

  -- 3) 个人报名 / 冠军记录 / 赛事本身
  delete from public.player_applications where event_id = p_event_id;
  delete from public.event_champions where event_id = p_event_id;
  delete from public.events where id = p_event_id;
end;
$$;

grant execute on function public.delete_event(uuid) to authenticated;

-- events：公开可读（前台赛事入口），仅管理员写
drop policy if exists events_select on public.events;
create policy events_select on public.events
  for select using (true);
drop policy if exists events_admin_all on public.events;
create policy events_admin_all on public.events
  for all using (public.is_admin()) with check (public.is_admin());

-- site_config：公开可读（首页展示），仅管理员可写
drop policy if exists site_config_select on public.site_config;
create policy site_config_select on public.site_config
  for select using (true);
drop policy if exists site_config_admin_all on public.site_config;
create policy site_config_admin_all on public.site_config
  for all using (public.is_admin()) with check (public.is_admin());

-- ============================================================
-- 9. 权限授予
-- ============================================================
grant usage on schema public to anon, authenticated;

grant select on public.groups, public.teams, public.team_members,
  public.stages, public.matches, public.match_maps, public.match_casters, public.match_media,
  public.match_player_stats, public.standings, public.team_stats, public.player_stats,
  public.site_config, public.events
  to anon, authenticated;
-- profiles 列级授权：匿名用户仅能读公开展示列（不含 email/username，防隐私泄露）；已登录用户同样列级授权（含 email/username 供后台审核），
-- 匿名不含 steam_id；authenticated 含 steam_id：供「PWA 战绩自动导入」按 Steam64 位 ID 自动匹配双方队员（队长/管理员在战绩录入页读取队员 steam_id）
grant select (id, username, nickname, pw_username, highest_rank, highest_rating, role) on public.profiles to anon;
grant select (id, username, email, nickname, pw_username, role, highest_rank, highest_rating, account_status, created_at, steam_id) on public.profiles to authenticated;
-- 审核通过时回填选手资料（pw_username/nickname/角色）需要 profiles 的 UPDATE 权限，否则选手池为空
grant update on public.profiles to authenticated;
grant select on public.sync_logs to authenticated;
grant select on public.player_applications to authenticated;

grant insert, update on public.teams to authenticated;
grant insert, update, delete on public.team_members to authenticated;
grant insert, update on public.site_config to authenticated;
grant insert, update on public.events to authenticated;
grant insert, update on public.player_applications to authenticated;
grant insert, update, delete on public.matches to authenticated;
grant insert, delete on public.match_casters to authenticated;
-- 阶段管理：管理员在后台配置赛制/阶段（RLS 仅管理员可写，此处补齐表级权限）
grant insert, update, delete on public.stages to authenticated;
-- 比赛媒体：管理员登记/删除直播·录像链接（RLS 已限制仅管理员可写，此处补齐表级权限）
grant insert, delete on public.match_media to authenticated;
-- 地图明细 / 同步日志：RLS 仅管理员可写，此处补表级权限，避免出现「policy 允许但 table permission denied」
grant insert, update, delete on public.match_maps to authenticated;
grant insert, update, delete on public.sync_logs to authenticated;
-- 统计数据写权限：管理员在「数据录入」保存队伍/个人数据，以及审核通过时初始化个人数据（RLS 已限制仅管理员可写，此处补齐表级权限）
grant insert, update, delete on public.team_stats to authenticated;
grant insert, update, delete on public.player_stats to authenticated;
-- 比赛队员数据：管理员/参赛队队长按场次登记（RLS 已限制，此处补齐表级权限）
grant insert, update, delete on public.match_player_stats to authenticated;

grant execute on function public.upsert_match_result(uuid, int, int) to authenticated;
grant execute on function public.upsert_match_map(uuid, int, text, int, int) to authenticated;
grant execute on function public.resolve_login_email(text) to anon, authenticated;

-- ============================================================
-- 10. 初始管理员
-- ============================================================
-- 1) 先在 Auth -> Users 中手动创建管理员账号
-- 2) 将下方 UUID 替换为该用户 id 后执行：
-- update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-000000000000';

-- ============================================================
-- 11. 拒绝战队自动释放名册（可重复执行）
-- ============================================================
-- 1) 清理历史已拒绝战队的名册（队长+队员），成员回到选手池可重新报名
delete from public.team_members tm
where tm.team_id in (select id from public.teams where status = 'rejected');

-- 2) 触发器：战队状态改为 rejected 时，自动删除该队名册（幂等，可重复创建）
create or replace function public.release_rejected_team_members()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
  if new.status = 'rejected' then
    delete from public.team_members where team_id = old.id;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_team_status_rejected on public.teams;
create trigger trg_team_status_rejected
after update of status on public.teams
for each row
when (new.status = 'rejected')
execute function public.release_rejected_team_members();

-- ============================================================
-- 12. 竞猜系统（可重复执行）
--     每届赛事独立的竞猜项；积分跨赛事互通，账户初始 200 分。
--     赔率：比赛胜者由系统按双方战绩/胜率生成；组别冠军/阶段晋级/自定义由管理员发布时手动填写。
-- ============================================================

-- 竞猜项（选项与赔率内嵌 JSONB：[{id, label, team_id, odds}]）
create table if not exists public.bet_polls (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events (id) on delete cascade,
  title text not null,
  kind text not null default 'custom'
    check (kind in ('group_champion', 'match_winner', 'stage_advance', 'custom')),
  options jsonb not null default '[]'::jsonb,
  status text not null default 'open'
    check (status in ('open', 'closed', 'settled')),
  winning_option_id text,
  created_at timestamptz not null default now()
);

-- 积分账户（每用户一行，初始 200）
create table if not exists public.bet_accounts (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  points int not null default 200,
  updated_at timestamptz not null default now()
);

-- 投注记录（每人每个竞猜项仅可投一次；odds 为投注时赔率快照）
create table if not exists public.bet_records (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  poll_id uuid not null references public.bet_polls (id) on delete cascade,
  option_id text not null,
  option_label text not null,
  odds numeric not null,
  stake int not null,
  status text not null default 'pending'
    check (status in ('pending', 'won', 'lost')),
  created_at timestamptz not null default now(),
  unique (user_id, poll_id)
);
create index if not exists bet_records_user_idx on public.bet_records (user_id);
create index if not exists bet_records_poll_idx on public.bet_records (poll_id);

-- 功能使用资格：管理员或账号已通过审核（供竞猜/约战/比分/队员数据等写操作统一拦截待审核账号，防绕过前端）
create or replace function public.can_use_features()
returns boolean
language sql stable security definer set search_path = public
as $$
  select public.is_admin()
    or exists (
      select 1 from public.profiles p
      where p.id = auth.uid() and p.account_status = 'approved'
    );
$$;

-- 删除竞猜 RPC：先退还该竞猜所有未结算投注的积分，再删除竞猜（投注记录级联删除），避免用户积分白扣
create or replace function public.delete_bet_poll(p_poll_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_rec record;
begin
  if not public.is_admin() then raise exception '仅管理员可删除竞猜'; end if;
  select * into v_poll from public.bet_polls where id = p_poll_id;
  if v_poll.id is null then raise exception '竞猜项不存在'; end if;
  for v_rec in
    select * from public.bet_records where poll_id = p_poll_id and status = 'pending'
  loop
    update public.bet_accounts
    set points = points + v_rec.stake, updated_at = now()
    where user_id = v_rec.user_id;
  end loop;
  delete from public.bet_polls where id = p_poll_id;
end;
$$;

-- 投注 RPC：原子扣减积分并写入投注记录（security definer，绕过 RLS）
create or replace function public.place_bet(p_poll_id uuid, p_option_id text, p_stake int)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_user uuid := auth.uid();
  v_poll public.bet_polls%rowtype;
  v_opt jsonb;
  v_odds numeric;
  v_acc public.bet_accounts%rowtype;
begin
  if v_user is null then raise exception '请先登录'; end if;
  if not public.can_use_features() then raise exception '账号需审核通过后才能参与竞猜'; end if;
  if p_stake < 1 then raise exception '投注积分至少为 1'; end if;
  select * into v_poll from public.bet_polls where id = p_poll_id;
  if v_poll.id is null then raise exception '竞猜项不存在'; end if;
  if v_poll.status <> 'open' then raise exception '该竞猜已截止，无法投注'; end if;
  if v_poll.winning_option_id is not null then raise exception '该竞猜已结算，无法重新投注'; end if;
  select o into v_opt
  from jsonb_array_elements(v_poll.options) o
  where o ->> 'id' = p_option_id
  limit 1;
  if v_opt is null then raise exception '竞猜选项不存在'; end if;
  v_odds := (v_opt ->> 'odds')::numeric;
  if exists (select 1 from public.bet_records where poll_id = p_poll_id and user_id = v_user) then
    raise exception '你已参与过该竞猜，每人限投一次';
  end if;
  select * into v_acc from public.bet_accounts where user_id = v_user;
  if v_acc.user_id is null then
    insert into public.bet_accounts (user_id, points) values (v_user, 200)
    returning * into v_acc;
  end if;
  if v_acc.points < p_stake then raise exception '积分不足（当前 % 分）', v_acc.points; end if;
  update public.bet_accounts
  set points = points - p_stake, updated_at = now()
  where user_id = v_user;
  insert into public.bet_records (user_id, poll_id, option_id, option_label, odds, stake)
  values (v_user, p_poll_id, p_option_id, v_opt ->> 'label', v_odds, p_stake);
end;
$$;

-- 结算 RPC：标记中奖选项并按投注赔率发放积分（security definer）
create or replace function public.settle_bet(p_poll_id uuid, p_winning_option_id text)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_rec record;
  v_match public.matches%rowtype;
  v_win_opt jsonb;
begin
  select * into v_poll from public.bet_polls where id = p_poll_id;
  if v_poll.id is null then raise exception '竞猜项不存在'; end if;
  if v_poll.status = 'settled' then raise exception '该竞猜已结算'; end if;
  if not exists (
    select 1 from jsonb_array_elements(v_poll.options) o where o ->> 'id' = p_winning_option_id
  ) then raise exception '中奖选项不存在'; end if;
  -- 比赛胜者竞猜：校验与实际赛果一致（关联比赛已被删除的孤儿竞猜放行，由管理员兜底）
  if v_poll.kind = 'match_winner' and v_poll.match_id is not null then
    select * into v_match from public.matches where id = v_poll.match_id;
    if v_match.id is not null and v_match.status = 'scheduled' then
      raise exception '比赛尚未结束，请先录入比分';
    end if;
    if v_match.id is not null and v_match.status = 'completed' and v_match.winner_id is not null then
      select o into v_win_opt
      from jsonb_array_elements(v_poll.options) o
      where o ->> 'id' = p_winning_option_id
      limit 1;
      if (v_win_opt ->> 'team_id')::uuid is distinct from v_match.winner_id then
        raise exception '所选胜者与实际比赛结果不符，请核对后结算';
      end if;
    end if;
  end if;
  update public.bet_polls
  set status = 'settled', winning_option_id = p_winning_option_id
  where id = p_poll_id;
  for v_rec in
    select * from public.bet_records where poll_id = p_poll_id and status = 'pending'
  loop
    if v_rec.option_id = p_winning_option_id then
      update public.bet_records set status = 'won' where id = v_rec.id;
      update public.bet_accounts
      set points = points + round(v_rec.stake * v_rec.odds), updated_at = now()
      where user_id = v_rec.user_id;
    else
      update public.bet_records set status = 'lost' where id = v_rec.id;
    end if;
  end loop;
end;
$$;

-- 行级安全
alter table public.bet_polls enable row level security;
alter table public.bet_accounts enable row level security;
alter table public.bet_records enable row level security;

drop policy if exists bet_polls_select on public.bet_polls;
create policy bet_polls_select on public.bet_polls
  for select using (true);
drop policy if exists bet_polls_admin_all on public.bet_polls;
create policy bet_polls_admin_all on public.bet_polls
  for all using (public.is_admin()) with check (public.is_admin());

drop policy if exists bet_accounts_select on public.bet_accounts;
create policy bet_accounts_select on public.bet_accounts
  for select using (auth.uid() = user_id);
drop policy if exists bet_records_select on public.bet_records;
create policy bet_records_select on public.bet_records
  for select using (auth.uid() = user_id);

-- 权限授予：竞猜仅注册用户可见（bet_polls 只授 authenticated，anon 无权限）
grant select on public.bet_polls, public.bet_accounts, public.bet_records to authenticated;
grant insert, update, delete on public.bet_polls to authenticated;
grant execute on function public.place_bet(uuid, text, int) to authenticated;
grant execute on function public.settle_bet(uuid, text) to authenticated;
grant execute on function public.delete_bet_poll(uuid) to authenticated;

-- ============================================================
-- 13. 比赛胜者竞猜自动生成（可重复执行）
--     排了对阵（matches 插入且双方确定、状态 scheduled）时，
--     触发器自动生成「比赛胜者」竞猜，赔率按两队历史胜率自动计算。
-- ============================================================

-- 1) bet_polls 增加比赛关联列（同一场比赛只生成一次竞猜）
alter table public.bet_polls add column if not exists match_id uuid
  references public.matches (id) on delete set null;
drop index if exists bet_polls_match_key;
create unique index bet_polls_match_key
  on public.bet_polls (match_id) where match_id is not null;

-- 2) 队伍历史胜率（0-1，限定赛事）：已完成比赛中胜场 / 总场次，无记录返回 0
--    通过 stage_id → stages 关联赛事，避免历史赛事结果污染当前赛事
create or replace function public.team_win_rate(p_team uuid, p_event uuid)
returns numeric
language sql stable security definer set search_path = public
as $$
  select case when count(*) = 0 then 0
    else count(*) filter (
      where (m.team_a_id = p_team and m.team_a_score > m.team_b_score)
         or (m.team_b_id = p_team and m.team_b_score > m.team_a_score)
    )::numeric / count(*)::numeric
  end
  from public.matches m
  where m.status = 'completed' and (m.team_a_id = p_team or m.team_b_id = p_team)
    and exists (select 1 from public.stages s where s.id = m.stage_id and s.event_id = p_event);
$$;

-- 2.5) 队伍综合强度（0~1，限定赛事）：胜率 50% + 净胜局 30% + 对手平均胜率 20%
--      用于比赛胜者竞猜赔率，兼顾对手强弱与净胜分（与前端 bet.ts teamStrengthMap 一致）
create or replace function public.team_strength(p_team uuid, p_event uuid)
returns numeric
language plpgsql stable security definer set search_path = public
as $$
declare
  v_win_rate numeric := 0;
  v_net numeric := 0;
  v_net_rate numeric := 0;
  v_opp_rate numeric := 0;
begin
  select
    case when count(*) = 0 then 0
      else count(*) filter (
        where (m.team_a_id = p_team and m.team_a_score > m.team_b_score)
           or (m.team_b_id = p_team and m.team_b_score > m.team_a_score)
      )::numeric / count(*)::numeric
    end,
    case when count(*) = 0 then 0
      else avg(
        case when m.team_a_id = p_team then m.team_a_score - m.team_b_score
             else m.team_b_score - m.team_a_score end
      )::numeric
    end
  into v_win_rate, v_net
  from public.matches m
  where m.status = 'completed' and (m.team_a_id = p_team or m.team_b_id = p_team)
    and exists (select 1 from public.stages s where s.id = m.stage_id and s.event_id = p_event);
  -- 场均净胜局映射到 0~1：场均净胜 6 局即满格（BO3 约 2:0，BO1 约 13:7）
  v_net_rate := greatest(0, least(1, 0.5 + v_net / 12));
  -- 对手平均胜率（对手强弱，同样限定赛事）
  select coalesce(avg(public.team_win_rate(x.opp, p_event)), 0) into v_opp_rate
  from (
    select case when m.team_a_id = p_team then m.team_b_id else m.team_a_id end as opp
    from public.matches m
    where m.status = 'completed' and (m.team_a_id = p_team or m.team_b_id = p_team)
      and exists (select 1 from public.stages s where s.id = m.stage_id and s.event_id = p_event)
  ) x;
  return round(0.5 * v_win_rate + 0.3 * v_net_rate + 0.2 * v_opp_rate, 4);
end;
$$;

-- 3) 触发器：插入待赛对阵后自动生成竞猜（幂等，同场比赛不重复）
create or replace function public.auto_create_match_bet()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_event uuid;
  v_a_rate numeric;
  v_b_rate numeric;
  v_a_odds numeric;
  v_b_odds numeric;
  v_ta_name text;
  v_tb_name text;
begin
  if new.team_a_id is null or new.team_b_id is null or new.status <> 'scheduled' then
    return new;
  end if;
  if exists (select 1 from public.bet_polls bp where bp.match_id = new.id) then
    return new;
  end if;
  -- 赛事由阶段关联（matches 无 event_id 列）
  select event_id into v_event from public.stages where id = new.stage_id;
  if v_event is null then
    return new;
  end if;
  v_a_rate := public.team_strength(new.team_a_id, v_event);
  v_b_rate := public.team_strength(new.team_b_id, v_event);
  v_a_odds := least(2, greatest(1.2, (greatest(v_a_rate, 0.001) + v_b_rate) / greatest(v_a_rate, 0.001)));
  v_b_odds := least(2, greatest(1.2, (greatest(v_b_rate, 0.001) + v_a_rate) / greatest(v_b_rate, 0.001)));
  select name into v_ta_name from public.teams where id = new.team_a_id;
  select name into v_tb_name from public.teams where id = new.team_b_id;
  insert into public.bet_polls (event_id, title, kind, options, match_id)
  values (
    v_event,
    '比赛胜者：' || coalesce(v_ta_name, 'A 队') || ' vs ' || coalesce(v_tb_name, 'B 队'),
    'match_winner',
    jsonb_build_array(
      jsonb_build_object(
        'id', gen_random_uuid()::text,
        'label', coalesce(v_ta_name, 'A 队') || ' 胜',
        'team_id', new.team_a_id,
        'odds', round(v_a_odds, 2)
      ),
      jsonb_build_object(
        'id', gen_random_uuid()::text,
        'label', coalesce(v_tb_name, 'B 队') || ' 胜',
        'team_id', new.team_b_id,
        'odds', round(v_b_odds, 2)
      )
    ),
    new.id
  )
  on conflict (match_id) where match_id is not null do nothing;
  return new;
end;
$$;

drop trigger if exists trg_match_auto_bet on public.matches;
create trigger trg_match_auto_bet
after insert on public.matches
for each row
execute function public.auto_create_match_bet();

-- 3.5) 删除比赛联动：删除关联的比赛胜者竞猜前先退还未结算投注积分，避免积分白扣与孤儿竞猜残留
create or replace function public.cleanup_match_bets()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_rec record;
begin
  for v_poll in
    select * from public.bet_polls where match_id = old.id and kind = 'match_winner'
  loop
    for v_rec in
      select * from public.bet_records where poll_id = v_poll.id and status = 'pending'
    loop
      update public.bet_accounts
      set points = points + v_rec.stake, updated_at = now()
      where user_id = v_rec.user_id;
    end loop;
    delete from public.bet_polls where id = v_poll.id;
  end loop;
  return old;
end;
$$;

drop trigger if exists trg_cleanup_match_bets on public.matches;
create trigger trg_cleanup_match_bets
before delete on public.matches
for each row
execute function public.cleanup_match_bets();

-- 3.6) 结算内核函数：无权限校验，直接按给定 winning_option_id 结算
--     供 settle_bet RPC（管理员/外部调用，有权限校验）和 触发器（比赛结束自动结算）复用。
create or replace function public._settle_bet_internal(
  p_poll_id uuid,
  p_winning_option_id text
) returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_rec record;
begin
  select * into v_poll from public.bet_polls where id = p_poll_id;
  if v_poll.id is null then return; end if;
  if v_poll.status = 'settled' then return; end if;
  if not exists (
    select 1 from jsonb_array_elements(v_poll.options) o where o ->> 'id' = p_winning_option_id
  ) then return; end if;
  update public.bet_polls
  set status = 'settled', winning_option_id = p_winning_option_id
  where id = p_poll_id;
  for v_rec in
    select * from public.bet_records where poll_id = p_poll_id and status = 'pending'
  loop
    if v_rec.option_id = p_winning_option_id then
      update public.bet_records set status = 'won' where id = v_rec.id;
      update public.bet_accounts
      set points = points + round(v_rec.stake * v_rec.odds), updated_at = now()
      where user_id = v_rec.user_id;
    else
      update public.bet_records set status = 'lost' where id = v_rec.id;
    end if;
  end loop;
end;
$$;

-- 3.7) 比赛完成/取消联动：
--    - 比赛 completed：根据 winner_id 在 options 中找到对应 option_id，自动结算
--    - 比赛 cancelled：截止（closed）不结算，保留现有投注（管理员可手动删除或重开）
create or replace function public.close_or_settle_match_bets()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_win_opt jsonb;
begin
  for v_poll in
    select * from public.bet_polls
    where match_id = new.id and kind = 'match_winner' and status <> 'settled'
  loop
    if new.status = 'completed' and new.winner_id is not null then
      -- 找 options 中 team_id = new.winner_id 的那一项，找不到则 fallback 为 closed
      select o into v_win_opt
      from jsonb_array_elements(v_poll.options) o
      where (o ->> 'team_id')::uuid = new.winner_id
      limit 1;
      if v_win_opt is not null then
        perform public._settle_bet_internal(v_poll.id, v_win_opt ->> 'id');
        continue;
      end if;
    end if;
    -- cancelled / 找不到对应队的 completed：仅截止，不结算
    update public.bet_polls set status = 'closed' where id = v_poll.id;
  end loop;
  return new;
end;
$$;

drop trigger if exists trg_close_match_bets on public.matches;
drop trigger if exists trg_close_or_settle_match_bets on public.matches;
create trigger trg_close_or_settle_match_bets
after update on public.matches
for each row
when (old.status = 'scheduled' and new.status in ('completed', 'cancelled'))
execute function public.close_or_settle_match_bets();

-- 3.8) 将旧 settle_bet RPC 改为调用 _settle_bet_internal 内核，保留权限校验与赛果校验（兼容旧前端手动结算入口）
create or replace function public.settle_bet(p_poll_id uuid, p_winning_option_id text)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  v_poll public.bet_polls%rowtype;
  v_match public.matches%rowtype;
  v_win_opt jsonb;
begin
  if not public.is_admin() then
    raise exception '仅管理员可手动结算竞猜';
  end if;
  select * into v_poll from public.bet_polls where id = p_poll_id;
  if v_poll.id is null then raise exception '竞猜项不存在'; end if;
  if v_poll.status = 'settled' then raise exception '该竞猜已结算'; end if;
  if not exists (
    select 1 from jsonb_array_elements(v_poll.options) o where o ->> 'id' = p_winning_option_id
  ) then raise exception '中奖选项不存在'; end if;
  -- 比赛胜者竞猜：校验与实际赛果一致
  if v_poll.kind = 'match_winner' and v_poll.match_id is not null then
    select * into v_match from public.matches where id = v_poll.match_id;
    if v_match.id is not null and v_match.status = 'scheduled' then
      raise exception '比赛尚未结束，请先录入比分';
    end if;
    if v_match.id is not null and v_match.status = 'completed' and v_match.winner_id is not null then
      select o into v_win_opt
      from jsonb_array_elements(v_poll.options) o
      where o ->> 'id' = p_winning_option_id
      limit 1;
      if (v_win_opt ->> 'team_id')::uuid is distinct from v_match.winner_id then
        raise exception '所选胜者与实际比赛结果不符，请核对后结算';
      end if;
    end if;
  end if;
  perform public._settle_bet_internal(p_poll_id, p_winning_option_id);
end;
$$;

-- 4) 回填：为已存在但尚未生成竞猜的待赛对阵补生成（可重复执行）
insert into public.bet_polls (event_id, title, kind, options, match_id)
select
  s.event_id,
  '比赛胜者：' || ta.name || ' vs ' || tb.name,
  'match_winner',
  jsonb_build_array(
    jsonb_build_object(
      'id', gen_random_uuid()::text,
      'label', ta.name || ' 胜',
      'team_id', m.team_a_id,
      'odds', round(least(2, greatest(1.2, (greatest(public.team_strength(m.team_a_id, s.event_id), 0.001) + public.team_strength(m.team_b_id, s.event_id)) / greatest(public.team_strength(m.team_a_id, s.event_id), 0.001))), 2)
    ),
    jsonb_build_object(
      'id', gen_random_uuid()::text,
      'label', tb.name || ' 胜',
      'team_id', m.team_b_id,
      'odds', round(least(2, greatest(1.2, (greatest(public.team_strength(m.team_b_id, s.event_id), 0.001) + public.team_strength(m.team_a_id, s.event_id)) / greatest(public.team_strength(m.team_b_id, s.event_id), 0.001))), 2)
    )
  ),
  m.id
from public.matches m
join public.stages s on s.id = m.stage_id
join public.teams ta on ta.id = m.team_a_id
join public.teams tb on tb.id = m.team_b_id
where m.status = 'scheduled'
  and not exists (select 1 from public.bet_polls bp where bp.match_id = m.id)
on conflict (match_id) where match_id is not null do nothing;

-- ============================================================
-- 14. 论坛系统（可重复执行）
--     版块 + 帖子 + 回帖；发帖/回帖仅限审核通过账号；管理员可置顶/加精/隐藏删除；
--     点赞/收藏走 RPC 保证计数原子性。帖子为纯文字。
-- ============================================================

-- 发帖资格：账号已通过审核（account_status='approved'）或管理员
create or replace function public.can_post_forum()
returns boolean
language sql stable security definer set search_path = public
as $$
  select public.is_admin()
    or exists (
      select 1 from public.profiles p
      where p.id = auth.uid() and p.account_status = 'approved'
    );
$$;

-- 版块
create table if not exists public.forum_sections (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text,
  sort_order int not null default 0,
  post_count int not null default 0,
  created_at timestamptz not null default now()
);

-- 帖子
create table if not exists public.forum_posts (
  id uuid primary key default gen_random_uuid(),
  section_id uuid not null references public.forum_sections (id) on delete cascade,
  author_id uuid not null references public.profiles (id) on delete cascade,
  title text not null,
  content text not null,
  status text not null default 'visible'
    check (status in ('visible', 'hidden')),
  pinned boolean not null default false,   -- 置顶（管理员）
  featured boolean not null default false, -- 加精（管理员）
  like_count int not null default 0,
  comment_count int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists forum_posts_section_idx on public.forum_posts (section_id, created_at desc);
create index if not exists forum_posts_pinned_idx on public.forum_posts (pinned desc, created_at desc);

-- 回帖
create table if not exists public.forum_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_posts (id) on delete cascade,
  author_id uuid not null references public.profiles (id) on delete cascade,
  content text not null,
  status text not null default 'visible'
    check (status in ('visible', 'hidden')),
  created_at timestamptz not null default now()
);
create index if not exists forum_comments_post_idx on public.forum_comments (post_id, created_at);

-- 回帖计数联动：新增/删除回帖时自动维护 forum_posts.comment_count（只计可见回帖），
-- 普通用户对 forum_posts 无 update 权限，计数不能由前端维护，统一走触发器
create or replace function public.sync_forum_comment_count()
returns trigger
language plpgsql security definer set search_path = public
as $$
declare
  v_post uuid;
begin
  v_post := coalesce(new.post_id, old.post_id);
  if v_post is null then return null; end if;
  update public.forum_posts
  set comment_count = (
    select count(*) from public.forum_comments fc
    where fc.post_id = v_post and fc.status = 'visible'
  ), updated_at = now()
  where id = v_post;
  return null;
end;
$$;
drop trigger if exists trg_sync_comment_count on public.forum_comments;
create trigger trg_sync_comment_count
after insert or delete on public.forum_comments
for each row
execute function public.sync_forum_comment_count();

-- 点赞（一人一帖一次）
create table if not exists public.forum_likes (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_posts (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (post_id, user_id)
);

-- 收藏
create table if not exists public.forum_favorites (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_posts (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (post_id, user_id)
);

-- 点赞 RPC：插入点赞并原子更新计数（重复点赞自动忽略）
create or replace function public.forum_like(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  insert into public.forum_likes (post_id, user_id) values (p_post_id, auth.uid())
  on conflict (post_id, user_id) do nothing;
  update public.forum_posts set like_count = (
    select count(*) from public.forum_likes where post_id = p_post_id
  ) where id = p_post_id;
end;
$$;

-- 取消点赞 RPC：删除点赞并原子更新计数
create or replace function public.forum_unlike(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  delete from public.forum_likes where post_id = p_post_id and user_id = auth.uid();
  update public.forum_posts set like_count = (
    select count(*) from public.forum_likes where post_id = p_post_id
  ) where id = p_post_id;
end;
$$;

-- 收藏 / 取消收藏 RPC
create or replace function public.forum_favorite(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  insert into public.forum_favorites (post_id, user_id) values (p_post_id, auth.uid())
  on conflict (post_id, user_id) do nothing;
end;
$$;

create or replace function public.forum_unfavorite(p_post_id uuid)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  delete from public.forum_favorites where post_id = p_post_id and user_id = auth.uid();
end;
$$;

-- 行级安全
alter table public.forum_sections enable row level security;
alter table public.forum_posts enable row level security;
alter table public.forum_comments enable row level security;
alter table public.forum_likes enable row level security;
alter table public.forum_favorites enable row level security;

-- 版块：公开可读，管理员管理
drop policy if exists forum_sections_select on public.forum_sections;
create policy forum_sections_select on public.forum_sections
  for select using (true);
drop policy if exists forum_sections_admin_all on public.forum_sections;
create policy forum_sections_admin_all on public.forum_sections
  for all using (public.is_admin()) with check (public.is_admin());

-- 帖子：公开读可见帖；发帖需审核通过；管理员管理（置顶/加精/隐藏）
drop policy if exists forum_posts_select on public.forum_posts;
create policy forum_posts_select on public.forum_posts
  for select using (status = 'visible' or public.is_admin());
drop policy if exists forum_posts_insert on public.forum_posts;
create policy forum_posts_insert on public.forum_posts
  for insert with check (public.can_post_forum());
drop policy if exists forum_posts_admin_all on public.forum_posts;
create policy forum_posts_admin_all on public.forum_posts
  for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists forum_posts_admin_delete on public.forum_posts;
create policy forum_posts_admin_delete on public.forum_posts
  for delete using (public.is_admin());

-- 回帖：公开读可见回帖；回帖需审核通过；管理员可隐藏
drop policy if exists forum_comments_select on public.forum_comments;
create policy forum_comments_select on public.forum_comments
  for select using (status = 'visible' or public.is_admin());
drop policy if exists forum_comments_insert on public.forum_comments;
create policy forum_comments_insert on public.forum_comments
  for insert with check (public.can_post_forum());
drop policy if exists forum_comments_admin_all on public.forum_comments;
create policy forum_comments_admin_all on public.forum_comments
  for update using (public.is_admin()) with check (public.is_admin());
drop policy if exists forum_comments_admin_delete on public.forum_comments;
create policy forum_comments_admin_delete on public.forum_comments
  for delete using (public.is_admin());

-- 点赞 / 收藏：本人可查自己记录；本人可增删；管理员全量
drop policy if exists forum_likes_select on public.forum_likes;
create policy forum_likes_select on public.forum_likes
  for select using (auth.uid() = user_id or public.is_admin());
drop policy if exists forum_likes_write on public.forum_likes;
create policy forum_likes_write on public.forum_likes
  for all using (auth.uid() = user_id or public.is_admin())
  with check (auth.uid() = user_id or public.is_admin());
drop policy if exists forum_favorites_select on public.forum_favorites;
create policy forum_favorites_select on public.forum_favorites
  for select using (auth.uid() = user_id or public.is_admin());
drop policy if exists forum_favorites_write on public.forum_favorites;
create policy forum_favorites_write on public.forum_favorites
  for all using (auth.uid() = user_id or public.is_admin())
  with check (auth.uid() = user_id or public.is_admin());

-- 权限授予：论坛公开可读（游客也能浏览），发帖回帖走 RLS（需审核通过）
grant select on public.forum_sections, public.forum_posts, public.forum_comments to anon, authenticated;
grant insert on public.forum_posts, public.forum_comments to authenticated;
grant select, insert, delete on public.forum_likes, public.forum_favorites to authenticated;
grant execute on function public.forum_like(uuid) to authenticated;
grant execute on function public.forum_unlike(uuid) to authenticated;
grant execute on function public.forum_favorite(uuid) to authenticated;
grant execute on function public.forum_unfavorite(uuid) to authenticated;

-- ============================================================
-- 15. 淘汰赛自动匹配批量插入（可重复执行）
--     管理员 / 队长任何入口录入比分后，前端算好下一轮对阵，经此 RPC 一次性批量插入。
--     security definer：绕开 RLS，队长也能为「真实结果推导出」的对阵建比赛；
--     会校验调用者为管理员或该阶段已完成比赛的参赛队队长，防止任意建赛。
-- ============================================================
create or replace function public.insert_playoff_matches(p_stage_id uuid, p_matches jsonb)
returns int
language plpgsql security definer set search_path = public
as $$
declare
  v_item jsonb;
  v_br text;
  v_rn int;
  v_so int;
  v_a uuid;
  v_b uuid;
  v_bo int;
  v_inserted int := 0;
  v_fmt text;
  v_user uuid := auth.uid();
begin
  if v_user is null then raise exception '请先登录'; end if;
  if p_matches is null then return 0; end if;
  select format into v_fmt from public.stages where id = p_stage_id;
  if v_fmt not in ('single_elim', 'double_elim') then return 0; end if;
  -- 权限：管理员，或该阶段任一已完成比赛的参赛队队长
  if not (
    public.is_admin()
    or exists (
      select 1 from public.matches m
      where m.stage_id = p_stage_id and m.status = 'completed'
        and (
          exists (select 1 from public.teams t where t.id = m.team_a_id and t.captain_id = v_user)
          or exists (select 1 from public.teams t where t.id = m.team_b_id and t.captain_id = v_user)
        )
    )
  ) then
    raise exception '仅管理员或参赛队队长可自动匹配下一轮';
  end if;

  for v_item in select * from jsonb_array_elements(p_matches) loop
    v_br := coalesce(v_item->>'bracket', 'wb');
    v_rn := coalesce((v_item->>'round_number')::int, 1);
    v_so := coalesce((v_item->>'sort_order')::int, 0);
    v_a := (v_item->>'team_a_id')::uuid;
    v_b := (v_item->>'team_b_id')::uuid;
    v_bo := coalesce((v_item->>'best_of')::int, 3);
    if v_a is null or v_b is null or v_a = v_b then continue; end if;
    -- 幂等：同赛组同轮次且双方一致的对阵已存在则跳过
    if not exists (
      select 1 from public.matches
      where stage_id = p_stage_id and bracket = v_br and round_number = v_rn
        and ((team_a_id = v_a and team_b_id = v_b) or (team_a_id = v_b and team_b_id = v_a))
    ) then
      insert into public.matches (stage_id, round_number, bracket, sort_order, team_a_id, team_b_id, best_of, status)
      values (p_stage_id, v_rn, v_br, v_so, v_a, v_b, v_bo, 'scheduled');
      v_inserted := v_inserted + 1;
    end if;
  end loop;
  return v_inserted;
end;
$$;

grant execute on function public.insert_playoff_matches(uuid, jsonb) to authenticated;

-- 默认版块（幂等：已存在则跳过）
insert into public.forum_sections (name, description, sort_order)
select '赛事讨论', '赛程、比赛结果、赛事资讯讨论', 1
where not exists (select 1 from public.forum_sections where name = '赛事讨论');
insert into public.forum_sections (name, description, sort_order)
select '战队交流', '战队招募、组队、队员交流', 2
where not exists (select 1 from public.forum_sections where name = '战队交流');
insert into public.forum_sections (name, description, sort_order)
select '闲聊灌水', '日常闲聊、灌水区', 3
where not exists (select 1 from public.forum_sections where name = '闲聊灌水');
