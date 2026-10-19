-- ============================================================
-- 冠军展播：组别冠军海报字段（event_champions.image）
-- 首页轮播按组别展示冠军海报，后台「往届冠军」页上传。
-- 用法：docker exec -i hvv-postgres psql -U postgres -d postgres < migration_champion_image.sql
-- 幂等：add column if not exists 可安全重复执行。
-- ============================================================
alter table public.event_champions add column if not exists image text;

\echo 'event_champions.image 字段已就绪。'
