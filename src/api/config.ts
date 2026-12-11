// 站点配置数据访问层（首页 hero 标题等，后台可修改）
// 未配置 Supabase（演示模式）时读写 localStorage 持久化。
import { supabase, isSupabaseConfigured } from '@/lib/supabase'

export interface SiteConfig {
  brand_title: string // 首页 hero 大标题，如 "HVV MAJOR 11"
  brand_overline: string // 标题上方一行小字
  brand_slogan: string // 标题下方标语
  notice: string // 赛事公告
  require_account_review: boolean // 账号注册审核开关：true=新注册账号需管理员审核
}

/**
 * 兜底配置（数据库读不到 / 演示模式时使用）。
 * ⚠ 标题里**不要写死届数**：写死了「11」的话，只要数据库一次读不到，首页就会显示一个
 * 已经过期的届数，比"没有标题"更糟（用户以为还在打第 11 届）。
 * 这里用不含届数的品牌名，届数由数据库配置的 brand_title 决定。
 */
export const DEFAULT_SITE_CONFIG: SiteConfig = {
  brand_title: 'HWCS MAJOR',
  brand_overline: 'COUNTER-STRIKE 2 赛事平台',
  brand_slogan: '战队报名 · 赛程赛制 · 积分排名 — 一站式 CS2 赛事平台',
  notice: '赛事公告请在后台「站点配置」中维护。',
  require_account_review: true,
}

const STORAGE_KEY = 'hvv_site_config'

/** 读取站点配置 */
export async function getSiteConfig(): Promise<SiteConfig> {
  if (!isSupabaseConfigured || !supabase) {
    try {
      const raw = localStorage.getItem(STORAGE_KEY)
      if (raw) return { ...DEFAULT_SITE_CONFIG, ...JSON.parse(raw) }
    } catch {
      /* 忽略损坏的本地缓存 */
    }
    return { ...DEFAULT_SITE_CONFIG }
  }
  const { data } = await supabase
    .from('site_config')
    .select('brand_title, brand_overline, brand_slogan, notice, require_account_review')
    .eq('id', 1)
    .maybeSingle()
  if (data) {
    // 逐字段兜底：数据库里某个字段为 null / 空串时回退默认值，避免首页出现空白标题
    const merged = { ...DEFAULT_SITE_CONFIG, ...data }
    return {
      ...merged,
      brand_title: merged.brand_title?.trim() || DEFAULT_SITE_CONFIG.brand_title,
      brand_overline: merged.brand_overline?.trim() || DEFAULT_SITE_CONFIG.brand_overline,
      brand_slogan: merged.brand_slogan?.trim() || DEFAULT_SITE_CONFIG.brand_slogan,
      notice: merged.notice?.trim() || DEFAULT_SITE_CONFIG.notice,
      require_account_review:
        typeof merged.require_account_review === 'boolean'
          ? merged.require_account_review
          : DEFAULT_SITE_CONFIG.require_account_review,
    }
  }
  return { ...DEFAULT_SITE_CONFIG }
}

/** 更新站点配置（单行 upsert，仅管理员可调用） */
export async function updateSiteConfig(cfg: SiteConfig) {
  if (!isSupabaseConfigured || !supabase) {
    localStorage.setItem(STORAGE_KEY, JSON.stringify(cfg))
    return
  }
  await supabase.from('site_config').upsert({ id: 1, ...cfg })
}
