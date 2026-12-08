import { createClient, type SupabaseClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const anonKey = import.meta.env.VITE_SUPABASE_ANON_KEY

/** 是否已配置 Supabase 密钥（未配置时应用运行在演示模式） */
export const isSupabaseConfigured = Boolean(url && anonKey)

/** 请求超时时间（毫秒）：防止挂机/切后台后 token 刷新或网络异常后请求无限挂起 */
const REQUEST_TIMEOUT_MS = 10_000
/** Storage 上传超时（毫秒）：赛季截图体积较大，放宽到 60s，避免大图被 10s 兜底误杀 */
const UPLOAD_TIMEOUT_MS = 60_000
/** 探活超时：判断某条链路是否可用，4s 足够（正常直连 0.15s） */
const PROBE_TIMEOUT_MS = 4_000

// ============================================================
// 多通道：直连源站优先，失败自动回退 Cloudflare 反代（443）
// ============================================================
// 背景：后端只监听 8443（443 入站 TLS 会被腾讯云伪造 RST 掐断），而公司内网
// 出口防火墙普遍只放行 80/443 —— 内网能打开页面（走 Cloudflare）却登不上。
// 解法：Cloudflare 侧把请求反代到源站 8443，内网只看到 443，防火墙无感。
// 这里负责在各条链路之间自动选择与切换：
//   直连  → https://api.hwmajor.club:8443   （外网用户，0.15s）
//   反代1 → https://major.hwmajor.club/api  （Worker 路由，同域）
//   反代2 → https://gw.hwmajor.club         （Pages 自定义域，独立子域）
// 两个反代任选其一部署即可，没部署的那个探活失败后自动跳过，不影响使用。
// 外网用户始终优先直连，不会因为多了代理而变慢。

/** 直连源站基址（去掉末尾斜杠） */
const DIRECT_BASE = (url ?? '').replace(/\/$/, '')

/** 反代基址候选（按顺序尝试；未部署的会在探活时失败并跳过） */
const PROXY_BASES = [
  typeof location !== 'undefined' && location.origin && location.origin !== 'null'
    ? `${location.origin}/api`
    : '',
  'https://gw.hwmajor.club',
].filter(Boolean)

/** 所有可用基址：直连排第一 */
const CANDIDATES = [DIRECT_BASE, ...PROXY_BASES].filter(Boolean)

/** 当前实际使用的基址 */
let activeBase = DIRECT_BASE
/** URL 参数强制指定链路（排查用）：?api=0 / ?api=1 / ?api=2 */
let modeLocked = false

function readForcedIndex(): number | null {
  if (typeof location === 'undefined') return null
  try {
    const q = new URLSearchParams(location.search).get('api')
    if (q === null) return null
    const i = Number(q)
    return Number.isInteger(i) && i >= 0 && i < CANDIDATES.length ? i : null
  } catch {
    return null
  }
}

/** 当前实际使用的链路基址（调试用） */
export function getApiBase(): string {
  return activeBase
}

/** 把直连地址改写到指定基址；非本后端的地址返回 null（不代理） */
function rewrite(rawUrl: string, base: string): string | null {
  if (base === DIRECT_BASE) return rawUrl
  if (!DIRECT_BASE) return null
  if (rawUrl === DIRECT_BASE) return base
  if (rawUrl.startsWith(`${DIRECT_BASE}/`)) return base + rawUrl.slice(DIRECT_BASE.length)
  return null
}

/** 探活：GET /auth/v1/health 判断某条链路是否真的通 */
async function probe(base: string): Promise<boolean> {
  if (!base) return false
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), PROBE_TIMEOUT_MS)
  try {
    const resp = await fetch(`${base}/auth/v1/health`, {
      method: 'GET',
      signal: controller.signal,
      headers: anonKey ? { apikey: anonKey } : undefined,
    })
    return resp.ok
  } catch {
    // 网络层失败（端口被封 / DNS 劫持 / TLS 被掐）才算不可用
    return false
  } finally {
    clearTimeout(timer)
  }
}

function toUrlString(input: RequestInfo | URL): string {
  return typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
}

/** 请求体是否可重放（ReadableStream 只能消费一次，不能换路重试） */
function isReplayable(input: RequestInfo | URL, init?: RequestInit): boolean {
  const body = init?.body
  if (body == null) return typeof input === 'string' || input instanceof URL
  return (
    typeof body === 'string' ||
    body instanceof Blob ||
    body instanceof FormData ||
    body instanceof URLSearchParams ||
    body instanceof ArrayBuffer ||
    ArrayBuffer.isView(body)
  )
}

function pickTimeout(rawUrl: string, init?: RequestInit): number {
  const method = init?.method ?? 'GET'
  let bodySize = 0
  if (typeof init?.body === 'string') bodySize = init.body.length
  else if (init?.body instanceof ArrayBuffer) bodySize = init.body.byteLength
  else if (ArrayBuffer.isView(init?.body)) bodySize = init.body.byteLength
  // 请求体较大的请求（Storage 对象上传，或截图 data URL 随申请一并入库的大 JSON）放宽超时，
  // 避免大请求在慢速网络上被 10s 兜底误杀导致 Failed to fetch
  const isLarge =
    (rawUrl.includes('/storage/v1/object') && (method === 'POST' || method === 'PUT')) ||
    bodySize > 300_000
  return isLarge ? UPLOAD_TIMEOUT_MS : REQUEST_TIMEOUT_MS
}

/** 单次请求（带超时），base 决定走哪条链路 */
async function requestOnce(
  input: RequestInfo | URL,
  init: RequestInit | undefined,
  base: string,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), timeoutMs)
  try {
    if (base === DIRECT_BASE) return await fetch(input, { ...init, signal: controller.signal })
    const targetUrl = rewrite(toUrlString(input), base)
    if (!targetUrl) throw new TypeError('Failed to fetch')
    // Request 入参要整体换 URL（保留 method/headers/body）；字符串入参直接改写
    const next =
      typeof input === 'string' || input instanceof URL ? targetUrl : new Request(targetUrl, input)
    return await fetch(next as RequestInfo, { ...init, signal: controller.signal })
  } finally {
    clearTimeout(timer)
  }
}

/**
 * 带超时 + 多通道回退的 fetch。
 * - 当前链路网络层失败时，先探活下一条，确认可用才重试
 *   （避免非幂等请求在瞬时抖动时被重复提交）
 * - 换路成功后记住新链路，后续请求直接走它，不再每次先撞墙
 * supabase-js 会把 fetch 抛出的错误包装为 { data, error } 返回，不会向上 throw。
 */
const fetchWithFallback: typeof fetch = async (input, init) => {
  const rawUrl = toUrlString(input)
  const timeoutMs = pickTimeout(rawUrl, init)
  const order = [activeBase, ...CANDIDATES.filter((b) => b !== activeBase)]
  const retryable = isReplayable(input, init)

  let lastErr: unknown
  let idx = 0
  while (idx < order.length) {
    const base = order[idx]
    try {
      const resp = await requestOnce(input, init, base, timeoutMs)
      if (idx > 0) activeBase = base // 换路成功，后续直接走这条
      return resp
    } catch (err) {
      lastErr = err
      if (!retryable || modeLocked) throw err
      // 逐条探活后续候选，找到第一条真正可用的再重试（不能只试一条就放弃）
      let alive = -1
      for (let j = idx + 1; j < order.length; j++) {
        if (await probe(order[j])) {
          alive = j
          break
        }
      }
      if (alive === -1) throw err
      idx = alive
    }
  }
  throw lastErr ?? new TypeError('Failed to fetch')
}

export const supabase: SupabaseClient | null = isSupabaseConfigured
  ? createClient(url, anonKey, {
      global: { fetch: fetchWithFallback },
      // ⚠ 必须显式锁死：默认 key 取自 URL 的主机名（直连 sb-api-auth-token，
      // 同域代理会变成 sb-major-auth-token），不锁的话内网用户切到代理就丢登录态。
      auth: { storageKey: 'sb-api-auth-token' },
    })
  : null

// 启动即探活：内网用户首屏就切到反代，不必等第一个请求撞 10s 超时
const forced = readForcedIndex()
if (forced !== null) {
  activeBase = CANDIDATES[forced]
  modeLocked = true
} else if (isSupabaseConfigured && CANDIDATES.length > 1) {
  void (async () => {
    if (await probe(DIRECT_BASE)) {
      activeBase = DIRECT_BASE
      return
    }
    for (const base of PROXY_BASES) {
      if (await probe(base)) {
        activeBase = base
        return
      }
    }
  })()
}
