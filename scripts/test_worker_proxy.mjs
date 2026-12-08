// 本地验证 Worker 反代逻辑：打桩全局 fetch，检查路径改写 / 头处理 / 方法与 body 透传
import { readFileSync, writeFileSync, mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const src = readFileSync('deploy/cloudflare-worker-api-proxy.js', 'utf8')
const dir = mkdtempSync(join(tmpdir(), 'hvv-worker-'))
const modPath = join(dir, 'worker.mjs')
writeFileSync(modPath, src)
const worker = (await import('file://' + modPath.replace(/\\/g, '/'))).default

const results = []
const check = (name, ok, extra = '') => results.push({ name, ok, extra })

let captured = null
globalThis.fetch = async (input, init) => {
  captured = { url: typeof input === 'string' ? input : input.url, init }
  return new Response(JSON.stringify({ ok: true }), {
    status: 200,
    headers: { 'content-type': 'application/json', 'access-control-allow-origin': '*' },
  })
}

const req = (path, opts = {}) =>
  new Request('https://major.hwmajor.club' + path, opts)

// 1. 路径剥前缀：/api/rest/v1/events → https://api.hwmajor.club:8443/rest/v1/events
await worker.fetch(req('/api/rest/v1/events?select=*'))
check('路径剥 /api 前缀', captured.url === 'https://api.hwmajor.club:8443/rest/v1/events?select=*', captured.url)

// 2. 查询串保留
check('查询串保留', captured.url.includes('?select=*'), captured.url)

// 3. Accept-Encoding 必须被剥掉（否则源站 gzip + 头处理不当 = 乱码）
check('剥掉 Accept-Encoding', !captured.init.headers.has('accept-encoding'), 'accept-encoding=' + captured.init.headers.get('accept-encoding'))

// 4. 逐跳头必须剥掉
const hopLeft = ['connection', 'keep-alive', 'transfer-encoding', 'upgrade', 'content-length'].filter((h) =>
  captured.init.headers.has(h),
)
check('逐跳头已剥离', hopLeft.length === 0, hopLeft.join(','))

// 5. 鉴权头必须原样透传
await worker.fetch(req('/api/rest/v1/profiles', { headers: { authorization: 'Bearer tok123', apikey: 'key456' } }))
check('Authorization 透传', captured.init.headers.get('authorization') === 'Bearer tok123', String(captured.init.headers.get('authorization')))
check('apikey 透传', captured.init.headers.get('apikey') === 'key456', String(captured.init.headers.get('apikey')))

// 6. POST body 透传 + 方法保留
await worker.fetch(req('/api/auth/v1/signup', { method: 'POST', body: JSON.stringify({ email: 'a@b.c' }), headers: { 'content-type': 'application/json' } }))
check('POST 方法保留', captured.init.method === 'POST', captured.init.method)
check('POST body 透传', captured.init.body != null, String(captured.init.body))

// 7. GET 不带 body
await worker.fetch(req('/api/rest/v1/teams'))
check('GET 不带 body', captured.init.body == null, String(captured.init.body))

// 8. 响应头原样回传（Kong 的 CORS 头不能丢）
const resp = await worker.fetch(req('/api/rest/v1/teams'))
check('CORS 头保留', resp.headers.get('access-control-allow-origin') === '*', String(resp.headers.get('access-control-allow-origin')))
check('打上代理标记', resp.headers.get('x-hvv-proxy') === 'cf-worker', String(resp.headers.get('x-hvv-proxy')))

// 9. 响应体可用（不是乱码）
const text = await resp.text()
check('响应体为合法 JSON', JSON.parse(text).ok === true, text)

// 10. /auth/v1 必须原样保留（剥掉会导致 Kong 路由匹配不到）
await worker.fetch(req('/auth/v1/verify?token=abc'))
check('/auth/v1 原样保留', captured.url === 'https://api.hwmajor.club:8443/auth/v1/verify?token=abc', captured.url)

// 11. 非 /api 路径原样转发到源站（部署 B：整个主机名都是 API）
captured = null
const passResp = await worker.fetch(req('/events'))
check('非 /api 路径转发到源站', captured.url === 'https://api.hwmajor.club:8443/events', captured.url)
check('转发响应打上代理标记', passResp.headers.get('x-hvv-proxy') === 'cf-worker', String(passResp.headers.get('x-hvv-proxy')))

// 12. 部署 B：/api 前缀不存在时不应误剥（/apixxx 不是 /api）
captured = null
await worker.fetch(req('/apixyz/rest'))
check('不误剥相似前缀', captured.url === 'https://api.hwmajor.club:8443/apixyz/rest', captured.url)

let fail = 0
for (const r of results) {
  if (!r.ok) fail++
  console.log((r.ok ? 'PASS ' : 'FAIL ') + r.name + (r.ok ? '' : '  → ' + r.extra))
}
console.log(fail === 0 ? `\n全部通过（${results.length} 项）` : `\n${fail} 项失败`)
process.exit(fail === 0 ? 0 : 1)
