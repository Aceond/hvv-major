-- 修复：profiles.email 对匿名用户泄露
-- 第一次尝试用 `revoke select (email)` 无效——anon/authenticated 持有表级 SELECT，
-- 表级权限会覆盖列级撤销。必须先撤销表级，再逐列授予（不含 email）。
-- 后台账号列表改走 security definer RPC（内部校验 is_admin()）。
-- 注意：steam_id / pw_username / nickname 保持可读——公开赛程页、比分录入弹窗、
--       PWA 导入都依赖它们。

begin;

revoke select on table public.profiles from anon, authenticated;

grant select (id, username, nickname, pw_username, role, created_at,
              account_status, highest_rank, highest_rating, steam_id)
  on table public.profiles to anon, authenticated;

-- 管理员专用账号列表 RPC（唯一能看到 email 的入口）
create or replace function public.admin_list_accounts()
returns table (
  id uuid,
  username text,
  email text,
  role text,
  account_status text,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception '仅管理员可查看账号列表';
  end if;

  return query
  select p.id, p.username, p.email, p.role, p.account_status, p.created_at
  from public.profiles p
  order by p.created_at desc;
end;
$$;

revoke all on function public.admin_list_accounts() from public;
grant execute on function public.admin_list_accounts() to authenticated;

-- 让 PostgREST 立刻感知权限与函数变化
notify pgrst, 'reload schema';

commit;
