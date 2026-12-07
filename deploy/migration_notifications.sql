-- ============================================================
-- 站内信（消息中心）
-- 1. notifications 表：每个用户只能读自己的消息；管理员通过触发器写入
-- 2. 触发器：player_applications.status 由 pending 变为 approved/rejected 时自动发消息
--    覆盖两条审核路径：后台手动审核 + 补齐字段自动通过（submit_player_application RPC）
-- 3. 幂等：可重复执行
-- ============================================================

create extension if not exists pgcrypto;

-- ---------- 表 ----------
create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  type text not null,                    -- 'application_approved' | 'application_rejected' | 'info'
  title text not null,
  body text,
  event_id uuid,                         -- 关联赛事，用于「重新填写报名」跳转预选
  application_id uuid,                   -- 关联报名申请
  is_read boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists notifications_user_created_idx
  on public.notifications (user_id, created_at desc);

-- ---------- RLS ----------
alter table public.notifications enable row level security;

drop policy if exists notifications_select on public.notifications;
create policy notifications_select on public.notifications
  for select using (auth.uid() = user_id or public.is_admin());

drop policy if exists notifications_update on public.notifications;
create policy notifications_update on public.notifications
  for update using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- 不允许客户端直接 insert/delete：消息只由服务端触发器生成

-- ---------- 授权 ----------
grant select, update on public.notifications to authenticated;

-- ---------- 触发器函数 ----------
create or replace function public.notify_application_review()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_event_name text;
  v_type text;
  v_title text;
  v_body text;
begin
  -- 只在状态真正发生变化、且结果为终态时发消息
  if tg_op <> 'UPDATE' then
    return null;
  end if;
  if old.status is not distinct from new.status then
    return new;
  end if;
  if new.status not in ('approved', 'rejected') then
    return new;
  end if;

  select name into v_event_name from public.events where id = new.event_id;
  v_event_name := coalesce(v_event_name, '本次赛事');

  if new.status = 'approved' then
    v_type := 'application_approved';
    v_title := '报名审核通过';
    v_body := '你提交的「' || v_event_name || '」个人选手报名已通过审核，已进入选手池。队长创建战队时可在此选手池中选择你。';
  else
    v_type := 'application_rejected';
    v_title := '报名审核未通过';
    v_body := '你提交的「' || v_event_name || '」个人选手报名未通过审核。请检查报名信息与赛季截图是否符合要求，然后点击消息中的「重新填写报名」再次提交。';
  end if;

  insert into public.notifications (user_id, type, title, body, event_id, application_id)
  values (new.profile_id, v_type, v_title, v_body, new.event_id, new.id);

  return new;
end;
$$;

drop trigger if exists trg_notify_application_review on public.player_applications;
create trigger trg_notify_application_review
after update of status on public.player_applications
for each row execute function public.notify_application_review();

-- ---------- 补发历史：已审核但没有对应消息的申请（仅补最近 200 条，避免误伤） ----------
insert into public.notifications (user_id, type, title, body, event_id, application_id, created_at)
select
  a.profile_id,
  case when a.status = 'approved' then 'application_approved' else 'application_rejected' end,
  case when a.status = 'approved' then '报名审核通过' else '报名审核未通过' end,
  case when a.status = 'approved'
    then '你提交的「' || coalesce(e.name, '本次赛事') || '」个人选手报名已通过审核，已进入选手池。队长创建战队时可在此选手池中选择你。'
    else '你提交的「' || coalesce(e.name, '本次赛事') || '」个人选手报名未通过审核。请检查报名信息与赛季截图是否符合要求，然后点击消息中的「重新填写报名」再次提交。'
  end,
  a.event_id,
  a.id,
  coalesce(a.reviewed_at, a.created_at)
from public.player_applications a
left join public.events e on e.id = a.event_id
where a.status in ('approved', 'rejected')
  and a.reviewed_at > now() - interval '30 days'
  and not exists (
    select 1 from public.notifications n
    where n.application_id = a.id
      and n.type = case when a.status = 'approved' then 'application_approved' else 'application_rejected' end
  );

-- 让 PostgREST 重新加载 schema cache，否则新建表暂时不可通过 REST 访问
notify pgrst, 'reload schema';
