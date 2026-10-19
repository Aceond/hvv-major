-- ============================================================
-- 恢复 dump.sql 之后执行：给 GoTrue / API 角色授权 auth schema
-- 用法：docker exec -i hvv-postgres psql -U postgres -d postgres < grant-auth.sql
-- ============================================================

-- GoTrue 用 supabase_auth_admin 连库，需要 auth schema 全权限
grant usage on schema auth to supabase_auth_admin;
grant all on all tables in schema auth to supabase_auth_admin;
grant all on all sequences in schema auth to supabase_auth_admin;
grant all on all functions in schema auth to supabase_auth_admin;

-- API 角色读权限（前端查自己 profile 时经 PostgREST 访问 auth 相关）
grant usage on schema auth to anon, authenticated;
grant select on auth.users to authenticated;

-- ============================================================
-- 关键：PostgREST 用 authenticator 连接加载 schema，
-- 但 authenticator 是 noinherit，不会继承 anon 的权限，
-- 必须直接授予 public schema 的权限，否则所有表返回 PGRST125（Invalid path）
-- ============================================================
grant usage on schema public to authenticator;
grant all on all tables in schema public to authenticator;
grant all on all sequences in schema public to authenticator;

-- ============================================================
-- 关键：gotrue 单实例模式查用户用 instance_id = 全零 UUID，
-- 云上迁移的用户 instance_id 是 NULL → 查询永远 0 行 → 登录报
-- "Invalid login credentials"。恢复后必须把 NULL 对齐成全零。
-- ============================================================
update auth.users set instance_id = '00000000-0000-0000-0000-000000000000' where instance_id is null;

-- gotrue 登录还要写 public.auth_login_failures（登录安全表），
-- --no-privileges 导出会剥掉所有 GRANT，这里补上
grant usage on schema public to supabase_auth_admin;
grant all on all tables in schema public to supabase_auth_admin;

\echo 'auth schema 授权完成。'
