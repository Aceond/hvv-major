-- ============================================================
-- 补全 auth schema 缺失的表（GoTrue v2.19x 官方结构）
-- 背景：dump --table=auth.users 只带了 users，MFA/sessions/flow_state
-- 全缺；mfa_factors 依赖的 factor_type 枚举也没导出。
-- 当前密码登录不依赖这些表，但补齐后启用 MFA/魔法链接等不踩雷。
-- 用法：docker exec -i hvv-postgres psql -U postgres -d postgres < fix-auth-tables.sql
-- 幂等：已存在的对象会跳过/报已存在，无害。
-- ============================================================

-- 1. 枚举类型
create type auth.factor_type as enum ('totp', 'webauthn');
create type auth.aal as enum ('aal1', 'aal2');

-- 2. MFA 因子表
create table auth.mfa_factors (
    id uuid not null,
    user_id uuid not null,
    friendly_name text,
    factor_type auth.factor_type not null,
    secret text not null,
    last_challenged_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    status text not null,
    constraint mfa_factors_pkey primary key (id),
    constraint mfa_factors_user_id_fkey foreign key (user_id) references auth.users(id) on delete cascade
);
create index mfa_factors_user_id_idx on auth.mfa_factors (user_id);

-- 3. 会话表（mfa_amr 的 FK 依赖）
create table auth.sessions (
    id uuid not null,
    user_id uuid not null,
    created_at timestamptz not null,
    updated_at timestamptz not null,
    factor_id uuid,
    aal auth.aal,
    not_after timestamptz,
    ip inet,
    user_agent text,
    tag text,
    constraint sessions_pkey primary key (id),
    constraint sessions_user_id_fkey foreign key (user_id) references auth.users(id) on delete cascade,
    constraint sessions_factor_id_fkey foreign key (factor_id) references auth.mfa_factors(id) on delete cascade
);
create index sessions_user_id_idx on auth.sessions (user_id);
create index sessions_not_after_idx on auth.sessions (not_after);

-- 4. MFA 认证方式记录表
create table auth.mfa_amr (
    id uuid not null,
    session_id uuid not null,
    created_at timestamptz not null,
    updated_at timestamptz not null,
    authentication_method text not null,
    constraint mfa_amr_pkey primary key (id),
    constraint mfa_amr_session_id_fkey foreign key (session_id) references auth.sessions(id) on delete cascade
);
create index mfa_amr_session_id_idx on auth.mfa_amr (session_id);

-- 5. OAuth/魔法链接流程状态表
create table auth.flow_state (
    id uuid not null,
    user_id uuid,
    auth_code text not null,
    code_challenge_method text not null,
    code_challenge text not null,
    provider_type text not null,
    provider text not null,
    created_at timestamptz not null,
    updated_at timestamptz not null,
    authentication_method text not null default 'oauth',
    constraint flow_state_pkey primary key (id)
);

-- 6. 授权（--no-privileges 导出会剥掉所有 GRANT）
grant all on all tables in schema auth to supabase_auth_admin;
grant all on all sequences in schema auth to supabase_auth_admin;
grant all on all functions in schema auth to supabase_auth_admin;

\echo 'auth schema 补全完成（mfa_factors/sessions/mfa_amr/flow_state + 类型）。'
