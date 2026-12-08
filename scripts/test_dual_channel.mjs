// 验证多通道回退逻辑：把 src/lib/supabase.ts 打包后注入假 fetch/location 跑真实代码路径
import { build } from 'esbuild'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dir = mkdtempSync(join(tmpdir(), 'hvv-'))
const outfile = join(dir, 'supabase.mjs')

await build({
  entryPoints: ['src/lib/supabase.ts'],
  bundle: true,
  format: 'esm',
  // neutral 平台解析不了 @supabase/* 的 main/module 字段，必须用 node
  platform: 'node',
  outfile,
  define: {
    'import.meta.env.VITE_SUPABASE_URL': '"https://api.hwmajor.club:8443"',
    'import.meta.env.VITE_SUPABASE_ANON_KEY': '"' + 'a'.repeat(40) + '"',
  },
  logLevel: 'error',
})

// ---- 假环境 ----
const DIRECT = 'https://api.hwmajor.club:8443'
const PROXY_SAME = 'https://major.hwmajor.club/api'
const PROXY_GW = 'https://gw.hwmajor.club'
globalThis.location = { origin: 'https://major.hwmajor.club', search: '' }
// auth-js 的 supportsLocalStorage() 要求 window + document 同时存在，否则退内存存储（token 不落盘）
globalThis.window = globalThis
globalThis.document = { addEventListener() {}, removeEventListener() {}, visibilityState: 'visible' }

const store = new Map()
globalThis.localStorage = {
  getItem: (k) => (store.has(k) ? store.get(k) : null),
  setItem: (k, v) => store.set(k, String(v)),
  removeItem: (k) => store.delete(k),
}

// 各链路可用状态（测试里逐项拨动）
const up = { [DIRECT]: true, [PROXY_SAME]: false, [PROXY_GW]: false }
const calls = []
globalThis.fetch = async (input) => {
  const u = typeof input === 'string' ? input : input.url
  calls.push(u)
  const base = [DIRECT, PROXY_SAME, PROXY_GW].find((b) => u.startsWith(b))
  if (base && !up[base]) throw new TypeError('Failed to fetch')
  if (u.includes('/auth/v1/token')) {
    return new Response(
      JSON.stringify({
        access_token: 'eyJ' + 'b'.repeat(20) + '.' + 'c'.repeat(20) + '.' + 'd'.repeat(20),
        refresh_token: 'r'.repeat(20),
        token_type: 'bearer',
        expires_in: 3600,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        user: { id: 'u1', aud: 'authenticated', role: 'authenticated', email: 'a@b.c', app_metadata: {}, user_metadata: {}, created_at: new Date().toISOString() },
      }),
      { status: 200, headers: { 'content-type': 'application/json' } },
    )
  }
  return new Response('{}', { status: 200, headers: { 'content-type': 'application/json' } })
}

const mod = await import('file://' + outfile.replace(/\\/g, '/'))
const { supabase, getApiBase } = mod

const results = []
const check = (name, ok, extra = '') => results.push({ name, ok, extra })

// 1. 外网：直连可用，应保持直连
await supabase.from('events').select('*').limit(1)
check('直连可用时走直连', getApiBase() === DIRECT, getApiBase())
check('直连请求未走代理', !calls.some((u) => u.startsWith(PROXY_SAME) || u.startsWith(PROXY_GW)), calls.join(' | '))

// 2. 同域反代已部署：直连被封 → 切同域 /api
calls.length = 0
up[DIRECT] = false
up[PROXY_SAME] = true
await supabase.from('events').select('*').limit(1)
check('直连被封后切同域反代', getApiBase() === PROXY_SAME, getApiBase())

// 3. 切过去后不再尝试直连
calls.length = 0
await supabase.from('teams').select('*').limit(1)
check('反代生效后不再撞直连', !calls.some((u) => u.startsWith(DIRECT)), calls.join(' | '))

// 4. 同域反代未部署、只有 gw 子域：应从同域回退到 gw
calls.length = 0
up[PROXY_SAME] = false
up[PROXY_GW] = true
await supabase.from('teams').select('*').limit(1)
check('同域不可用时切到 gw 子域', getApiBase() === PROXY_GW, getApiBase())

// 5. 路径改写（gw 子域不带 /api 前缀）
calls.length = 0
await supabase.from('matches').select('*').limit(1)
check('gw 路径改写正确', calls.some((u) => u === PROXY_GW + '/rest/v1/matches?select=*&limit=1'), calls.join(' | '))

// 6. 登录态写入固定 storageKey（真实登录一次）
await supabase.auth.signInWithPassword({ email: 'a@b.c', password: 'x' })
const tokenKeys = [...store.keys()].filter((k) => k.includes('auth-token'))
check('登录态写入固定 storageKey', tokenKeys.length > 0 && tokenKeys.every((k) => k === 'sb-api-auth-token'), tokenKeys.join(',') || '(空)')

// 7. 全部不通时必须抛错，不能静默当成功
up[DIRECT] = false
up[PROXY_SAME] = false
up[PROXY_GW] = false
let threw = false
try {
  await supabase.from('events').select('*').limit(1).throwOnError()
} catch {
  threw = true
}
check('全部不通时抛错而非静默成功', threw)

let fail = 0
for (const r of results) {
  if (!r.ok) fail++
  console.log((r.ok ? 'PASS ' : 'FAIL ') + r.name + (r.ok ? '' : '  → ' + r.extra))
}
console.log(fail === 0 ? `\n全部通过（${results.length} 项）` : `\n${fail} 项失败`)
process.exit(fail === 0 ? 0 : 1)
