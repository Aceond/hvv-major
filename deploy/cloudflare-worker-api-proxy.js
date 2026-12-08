/**
 * HVV Major —— API 反代（Cloudflare Worker / Pages _worker.js 通用）
 *
 * 用途：公司内网出口防火墙只放行 80/443，源站 API 只监听 8443
 * （443 入站 TLS 会被腾讯云伪造 RST 掐断），导致内网能开页面却登不上。
 * 本脚本把请求转发到源站 8443，内网用户只看到 443 到 Cloudflare，防火墙无感。
 *
 * 两种部署方式都支持（脚本自动适配，不用改）：
 *   A. Worker + 路由：major.hwmajor.club/api/*  → 剥掉 /api 前缀后转发
 *      （同域，页面与 API 共用一个主机名）
 *   B. Pages 项目 + 自定义域：gw.hwmajor.club（整个主机名都是 API）
 *      → 路径不含 /api 前缀，原样转发
 *
 * 部署 A：Workers & Pages → 创建 Worker → 粘贴本文件 → 部署
 *         → 该 Worker 的「自定义域」标签 → 添加路由 major.hwmajor.club/api/*
 * 部署 B：Workers & Pages → 创建 Pages 项目（上传）→ 文件必须命名为 _worker.js
 *         → 该项目的「自定义域」标签 → 设置自定义域 gw.hwmajor.club
 */

/** 源站（灰云 A 记录直连，8443 在 Cloudflare 允许回源的端口白名单内） */
const ORIGIN = 'https://api.hwmajor.club:8443'

/** 需要剥掉再转发的前缀。⚠ 只剥 /api：/auth/v1 必须原样保留，否则 Kong 路由匹配不到 */
const STRIP_PREFIX = '/api'

/** 逐跳头：转发时必须丢弃，否则 Worker/源站会报错或拿到错误长度 */
const HOP_BY_HOP = [
  'connection',
  'keep-alive',
  'proxy-authenticate',
  'proxy-authorization',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
  'host',
  'content-length',
]

export default {
  async fetch(request) {
    const incoming = new URL(request.url)

    const target = new URL(ORIGIN)
    if (incoming.pathname === STRIP_PREFIX || incoming.pathname.startsWith(`${STRIP_PREFIX}/`)) {
      // 部署 A：同域 /api/* → 剥前缀
      target.pathname = incoming.pathname.slice(STRIP_PREFIX.length) || '/'
    } else {
      // 部署 B：整个主机名都是 API，路径原样转发
      target.pathname = incoming.pathname
    }
    target.search = incoming.search

    const headers = new Headers(request.headers)
    for (const h of HOP_BY_HOP) headers.delete(h)
    // ⚠ 必须剥掉 Accept-Encoding：源站 Caddy 配了 `encode zstd gzip`，会按此头压缩响应。
    // Workers 的 fetch() 不保证自动解压，若响应带 content-encoding 而字节已解压（或反之），
    // 浏览器会解析失败 → 接口全部乱码。剥掉后源站返回明文，彻底消除歧义。
    headers.delete('accept-encoding')

    const hasBody = request.method !== 'GET' && request.method !== 'HEAD'

    const init = {
      method: request.method,
      headers,
      redirect: 'manual',
      // 不缓存：登录态相关接口绝不能被边缘缓存
      cache: 'no-store',
    }
    if (hasBody) init.body = request.body

    const upstream = await fetch(target.toString(), init)

    // 原样回传响应头与状态（Kong 的 CORS 头、Set-Cookie 等都要保留）
    const respHeaders = new Headers(upstream.headers)
    respHeaders.set('x-hvv-proxy', 'cf-worker')

    return new Response(upstream.body, {
      status: upstream.status,
      statusText: upstream.statusText,
      headers: respHeaders,
    })
  },
}
