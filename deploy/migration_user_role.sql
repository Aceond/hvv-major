-- ============================================================
-- 修复：auth.users.role 为空导致前端全部 401
--
-- 现象：
--   - 用户能登录（/auth/v1/user 返回 200）
--   - 但查 profiles / events 全部 401
--   - PostgREST 报 {"code":"22023","message":"role \"\" does not exist"}
--   - 前端表现：右上角不显示名字、看不到赛事列表、报名失败
--
-- 根因：
--   supabase/gotrue:latest 创建用户时显式写入 role = ''，覆盖了
--   auth.users.role 列的默认值 'authenticated'。GoTrue 生成 JWT 时
--   直接把该字段写进 role claim，PostgREST 拿它当数据库角色用 →
--   找不到名为 "" 的角色 → 401。
--
-- 执行：docker exec -i hvv-postgres psql -U postgres -d postgres -f -
-- ============================================================

-- 1. INSERT/UPDATE 兜底，避免新用户再踩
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

-- 2. 存量修补
update auth.users set role = 'authenticated' where role is null or role = '';

-- 3. 核对（应为 0）
select count(*) as remaining_empty_role
from auth.users
where role is null or role = '';

-- 注意：修好后用户浏览器里仍是旧 JWT（role 为空，1 小时有效）。
-- supabase-js 自动刷新 token 时会重新读取，通常无需操作；
-- 若页面仍异常，让用户退出后重新登录一次即可。
