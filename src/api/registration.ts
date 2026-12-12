// 报名模块数据访问层（个人选手注册 + 战队报名）
// 流程：个人提交注册申请（完美 ID + 最近三赛季最高分赛季战绩截图 + 天梯走势图）→ 管理员审核通过后进入选手池 → 队长创建战队时从选手池中选择队员
// 未配置 Supabase（演示模式）时返回 mock 数据，配置密钥并执行 schema.sql 后为真实调用。
import { supabase, isSupabaseConfigured } from '@/lib/supabase'
import { mockMembers, mockPlayerStats, mockPlayers, mockStages, mockTeams } from '@/mock/data'
import type {
  ApplicationStatus,
  EmploymentStatus,
  PlayerApplication,
  PlayerItem,
  Team,
  TeamMember,
} from './types'
import { listStages } from './match'
import { demoPushNotification } from './notifications'

// 演示模式下的注册申请（内存存储，页面刷新后清空；真实环境存 player_applications 表）
const demoApplications: PlayerApplication[] = []

/** Steam64 位 ID 校验：17 位纯数字（Steam 个人资料 /profiles/ 后的数字） */
export function isValidSteamId(v: string): boolean {
  return /^\d{17}$/.test(v.trim())
}

/** 本赛季战绩数据（强制填写，用于计算华为分） */
export interface SeasonStats {
  ladderScore: number // 本赛季天梯分（完美天梯分）
  rating: number // 本赛季 rating
  we: number // 本赛季 WE
  adr: number // 本赛季 ADR
  matches: number // 本赛季场次
  winrate: number // 本赛季胜率（百分数 0~100）
}

/**
 * 华为分计算公式：
 * 天梯分*(天梯分+10000)/10000*((WE+10)/20)*SQRT(rating)*((adr+100)/200)*(1-(3/场次/2))
 * 结果保留两位小数。
 *
 * ⚠ 本函数只做纯计算，不做入参校验 —— 报名流程的必填校验在表单层。
 * 直接喂非法值会得到非有限数：场次=0 → -Infinity，rating<0 → NaN。
 * 对外暴露（计算器等）请用 safeCalcHuaweiScore。
 */
export function calcHuaweiScore(s: SeasonStats): number {
  const score =
    (s.ladderScore * (s.ladderScore + 10000)) / 10000 *
    ((s.we + 10) / 20) *
    Math.sqrt(s.rating) *
    ((s.adr + 100) / 200) *
    (1 - 3 / s.matches / 2)
  return Math.round(score * 100) / 100
}

/** 华为分各项的合法范围（计算器与表单共用，避免两处各写一套） */
export const HUAWEI_LIMITS = {
  ladderScore: { min: 0, max: 100_000, label: '天梯分' },
  rating: { min: 0, max: 10, label: 'Rating' },
  we: { min: 0, max: 100, label: 'WE' },
  adr: { min: 0, max: 500, label: 'ADR' },
  matches: { min: 1, max: 10_000, label: '场次' },
  winrate: { min: 0, max: 100, label: '胜率' },
} as const

/**
 * 各项的「合理范围」—— 超出只给软提示，不拦截提交。
 *
 * 阈值来自 2026-12-13 实测的完美天梯排名数据（S24/S25/S26 各前 500 名，共 1500 条）：
 *   天梯分 2575 ~ 4014 | WE 7.48 ~ 12.68 | ADR 55 ~ 128 | RATING PRO 0.79 ~ 1.76 | 胜率 40% ~ 95%
 * 取实测区间再向外放宽，留足余量 —— 目的是拦住「把总伤害当 ADR 填」这类量级错误，
 * 不是拿排行榜头部选手的分布去卡普通选手。
 *
 * ⚠ 故意不用它做硬校验：排行榜只覆盖前 1 万名（最低 2383 分），普通选手本来就在分布外，
 * 硬拦会把大量正常报名挡在门外。
 */
export const PLAUSIBLE_RANGES = {
  ladderScore: { min: 100, max: 4500, label: '天梯分' },
  rating: { min: 0.3, max: 3, label: 'Rating' },
  we: { min: 0, max: 25, label: 'WE' },
  adr: { min: 20, max: 200, label: 'ADR' },
  matches: { min: 1, max: 2000, label: '场次' },
  winrate: { min: 0, max: 100, label: '胜率' },
} as const

/** 单条软提示：field 对应 SeasonStats 的键，message 直接展示给选手 */
export interface PlausibilityWarning {
  field: keyof SeasonStats
  message: string
}

/**
 * 检查一组战绩数据是否有「一眼就不对」的项。
 * 只返回提示，永远不返回错误 —— 调用方不得据此拦截提交。
 *
 * 未填（null / undefined / NaN）的项直接跳过：必填校验是表单的事，
 * 这里只管「填了但填得不像话」。
 */
export function checkPlausibility(s: {
  [K in keyof SeasonStats]?: number | null
}): PlausibilityWarning[] {
  const out: PlausibilityWarning[] = []

  for (const k of Object.keys(PLAUSIBLE_RANGES) as (keyof SeasonStats)[]) {
    const raw = s[k]
    if (raw == null) continue
    const n = Number(raw)
    if (!Number.isFinite(n)) continue
    const range = PLAUSIBLE_RANGES[k]
    if (n < range.min || n > range.max) {
      out.push({
        field: k,
        message: `${range.label}填的是 ${n}，常见范围是 ${range.min} ~ ${range.max}，确认下是不是看错行了`,
      })
    }
  }

  // 量级错误：ADR 填成了总伤害 / 总回合数（真实 ADR 在 55~128，量级错误会到几千几万）
  if (s.adr != null && Number(s.adr) > 200) {
    out.push({
      field: 'adr',
      message: 'ADR 是「场均伤害」，不是总伤害。完美平台个人页显示的 ADR 一般在 50 ~ 130 之间',
    })
  }

  // 量级错误：胜率填成了小数（0.55 而不是 55）
  if (s.winrate != null && Number(s.winrate) > 0 && Number(s.winrate) <= 1) {
    out.push({
      field: 'winrate',
      message: `胜率要填百分数：${s.winrate} 应该是 ${Number(s.winrate) * 100}%（填 ${Number(
        (Number(s.winrate) * 100).toFixed(1),
      )}）`,
    })
  }

  // 量级错误：Rating 填成了百分制评分（Rating PRO 常见 0.8 ~ 1.8）
  if (s.rating != null && Number(s.rating) > 3) {
    out.push({
      field: 'rating',
      message: 'Rating 是 1.0 左右的比值（常见 0.8 ~ 1.8），不是百分制评分',
    })
  }

  // 场次与胜率自相矛盾：胜率不是 0/100 时，场次至少要够 1/(胜率) 才能成立
  if (s.matches != null && s.winrate != null) {
    const m = Number(s.matches)
    const w = Number(s.winrate)
    if (m > 0 && w > 0 && w < 100 && Number.isFinite(m) && Number.isFinite(w)) {
      const minMatches = 100 / w
      if (m < minMatches - 1e-9) {
        out.push({
          field: 'matches',
          message: `场次 ${m} 配不上 ${w}% 的胜率（至少要 ${Math.ceil(minMatches)} 场），核对下这两个数`,
        })
      }
    }
  }

  return out
}

/**
 * 带校验的华为分计算（对外可用）。
 * 返回 { ok, score, error }：不抛异常，非法输入给出可读原因而不是 -Infinity / NaN。
 *
 * 入参接受 null —— 表单未填的项就是 null，比 undefined 更贴合实际使用场景。
 *
 * 场次下限为 1 而非 0：公式含 3/场次，场次为 0 会除零。
 * 注：场次 1~2 时修正项 (1 - 3/场次/2) 为负，得分会是负数 —— 这是公式本身的性质，
 * 这里照实计算，不做额外「修正」，避免计算器与报名流程算出不同结果。
 */
export function safeCalcHuaweiScore(s: {
  [K in keyof SeasonStats]?: number | null
}): {
  ok: boolean
  score: number | null
  error: string | null
} {
  const keys = Object.keys(HUAWEI_LIMITS) as (keyof SeasonStats)[]
  for (const k of keys) {
    const lim = HUAWEI_LIMITS[k]
    const v = s[k]
    if (v == null || Number.isNaN(Number(v))) {
      return { ok: false, score: null, error: `请填写${lim.label}` }
    }
    const n = Number(v)
    if (!Number.isFinite(n)) {
      return { ok: false, score: null, error: `${lim.label}不是有效数字` }
    }
    if (n < lim.min || n > lim.max) {
      return { ok: false, score: null, error: `${lim.label}需在 ${lim.min} ~ ${lim.max} 之间` }
    }
  }

  const score = calcHuaweiScore(s as SeasonStats)
  if (!Number.isFinite(score)) {
    return { ok: false, score: null, error: '计算结果无效，请检查填写的数据' }
  }
  return { ok: true, score, error: null }
}

/** 个人选手注册申请：选择报名赛事，填写选手姓名与完美 ID，自选近 3 赛季最高段位与最高 Rating（可选），选择在职状态（在职需填驻地和工号），上传最近三个已结束赛季中最高分赛季的战绩截图与天梯走势图，提交后由管理员审核 */
export async function submitPlayerApplication(
  pwUsername: string,
  displayName: string,
  eventId: string,
  screenshots: string[],
  employment: {
    status: EmploymentStatus
    location: string | null
    employeeNo: string | null
  },
  rank?: string,
  highestRating?: number | null,
  steamId?: string | null,
  season?: SeasonStats,
): Promise<PlayerApplication | null> {
  if (!pwUsername.trim()) {
    throw new Error('请填写完美 ID')
  }
  if (!displayName.trim()) {
    throw new Error('请填写选手姓名')
  }
  if (!eventId) {
    throw new Error('请选择报名的赛事')
  }
  if (employment.status === 'employed' && !employment.location?.trim()) {
    throw new Error('在职状态请填写驻地')
  }
  if (employment.status === 'employed' && !employment.employeeNo?.trim()) {
    throw new Error('在职状态请填写工号')
  }
  const steamIdVal = steamId?.trim() || null
  if (steamIdVal && !isValidSteamId(steamIdVal)) {
    throw new Error('Steam64 位 ID 应为 17 位数字')
  }
  const rankVal = rank?.trim() || null
  const ratingVal = highestRating == null || Number.isNaN(highestRating) ? null : Number(highestRating)
  const huaweiScore = season ? calcHuaweiScore(season) : null
  if (!isSupabaseConfigured || !supabase) {
    const me = mockPlayers.find((p) => p.id === 'demo-player')
    const app: PlayerApplication = {
      id: `app-${Date.now()}`,
      profile_id: 'demo-player',
      event_id: eventId,
      pw_username: pwUsername,
      steam_id: steamIdVal,
      display_name: displayName.trim(),
      nickname: me?.nickname ?? null,
      highest_rank: rankVal,
      highest_rating: ratingVal,
      screenshots,
      employment_status: employment.status,
      location: employment.status === 'employed' ? employment.location?.trim() ?? null : null,
      employee_no: employment.status === 'employed' ? employment.employeeNo?.trim() ?? null : null,
      ladder_score: season?.ladderScore ?? null,
      season_rating: season?.rating ?? null,
      season_we: season?.we ?? null,
      season_adr: season?.adr ?? null,
      season_matches: season?.matches ?? null,
      season_winrate: season?.winrate ?? null,
      huawei_score: huaweiScore,
      status: 'pending',
      review_note: null,
      created_at: new Date().toISOString(),
      reviewed_at: null,
    }
    // 同人重复提交时替换旧的待审申请
    const idx = demoApplications.findIndex(
      (a) => a.profile_id === 'demo-player' && a.status === 'pending',
    )
    if (idx >= 0) demoApplications.splice(idx, 1, app)
    else demoApplications.push(app)
    return app
  }
  const { data: { user }, error: userErr } = await supabase.auth.getUser()
  if (userErr) console.warn('获取登录用户失败：', userErr.message)
  if (!user) {
    throw new Error('登录状态已失效，请重新登录后再提交')
  }
  // 经 security definer RPC 提交：同一选手+同一赛事已有待审申请时覆盖更新，不新增重复；
  // 仅当该选手该赛事此前已通过、且本次只补齐原先为空的字段（其余已填字段未变）时自动置为 approved。
  const { data, error: rpcErr } = await supabase.rpc('submit_player_application', {
    p_event_id: eventId,
    p_pw_username: pwUsername,
    p_display_name: displayName.trim(),
    p_steam_id: steamIdVal ?? null,
    p_highest_rank: rankVal,
    p_highest_rating: ratingVal,
    p_screenshots: screenshots as unknown as Record<string, unknown>,
    p_employment_status: employment.status,
    p_location: employment.status === 'employed' ? employment.location?.trim() ?? null : null,
    p_employee_no: employment.status === 'employed' ? employment.employeeNo?.trim() ?? null : null,
    p_ladder_score: season?.ladderScore ?? null,
    p_season_rating: season?.rating ?? null,
    p_season_we: season?.we ?? null,
    p_season_adr: season?.adr ?? null,
    p_season_matches: season?.matches ?? null,
    p_season_winrate: season?.winrate ?? null,
    p_huawei_score: huaweiScore,
  })
  if (rpcErr) {
    // 透出真实原因（多为表缺列/RLS/权限/函数未部署），便于定位与修复
    throw new Error(`提交失败：${rpcErr.message}`)
  }
  return (data as unknown as PlayerApplication) ?? null
}

/** 查询当前登录用户的全部报名申请（个人中心按赛季分类展示用，最新在前） */
export async function listMyPlayerApplications(): Promise<PlayerApplication[]> {
  if (!isSupabaseConfigured || !supabase) {
    return [...demoApplications].filter((a) => a.profile_id === 'demo-player').reverse()
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return []
  const { data } = await supabase
    .from('player_applications')
    .select('*')
    .eq('profile_id', user.id)
    .order('created_at', { ascending: false })
  return (data as PlayerApplication[]) ?? []
}

/** 查询当前登录用户在指定赛事的注册申请（最新一条）；不传 eventId 时返回全局最新一条 */
export async function listMyPlayerApplication(eventId?: string): Promise<PlayerApplication | null> {
  if (!isSupabaseConfigured || !supabase) {
    return [...demoApplications].reverse().find(
      (a) => a.profile_id === 'demo-player' && (!eventId || a.event_id === eventId),
    ) ?? null
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return null
  let query = supabase
    .from('player_applications')
    .select('*')
    .eq('profile_id', user.id)
  if (eventId) query = query.eq('event_id', eventId)
  const { data } = await query
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle()
  return (data as PlayerApplication) ?? null
}

/** 全部注册申请（后台审核用，最新在前；可按赛事过滤） */
export async function listPlayerApplications(eventId?: string): Promise<PlayerApplication[]> {
  if (!isSupabaseConfigured || !supabase) {
    const list = eventId ? demoApplications.filter((a) => a.event_id === eventId) : demoApplications
    return [...list].reverse()
  }
  let query = supabase.from('player_applications').select('*')
  if (eventId) query = query.eq('event_id', eventId)
  const { data } = await query.order('created_at', { ascending: false })
  return (data as PlayerApplication[]) ?? []
}

/** 审核个人注册申请：通过后写入选手资料（完美 ID / 昵称回填，角色置为 player）进入选手池；rank 为近 3 赛季最高段位、rating 为最高段位时的最高 Rating（管理员查看战绩截图后确认） */
export async function reviewPlayerApplication(
  id: string,
  status: ApplicationStatus,
  rank?: string,
  rating?: number | null,
) {
  const rankVal = rank?.trim() || null
  const ratingVal = rating == null || Number.isNaN(rating) ? null : Number(rating)
  if (!isSupabaseConfigured || !supabase) {
    const app = demoApplications.find((a) => a.id === id)
    if (!app) return
    app.status = status
    app.reviewed_at = new Date().toISOString()
    if (rankVal) {
      app.highest_rank = rankVal
      const me = mockPlayers.find((p) => p.id === app.profile_id)
      if (me) me.highest_rank = rankVal
    }
    if (ratingVal != null) {
      app.highest_rating = ratingVal
      const me = mockPlayers.find((p) => p.id === app.profile_id)
      if (me) me.highest_rating = ratingVal
    }
    // 演示模式站内信（真实环境由数据库触发器写入）
    demoPushNotification({
      user_id: app.profile_id,
      type: status === 'approved' ? 'application_approved' : 'application_rejected',
      title: status === 'approved' ? '报名审核通过' : '报名审核未通过',
      body: status === 'approved'
        ? '你提交的个人选手报名已通过审核，已进入选手池。队长创建战队时可在此选手池中选择你。'
        : '你提交的个人选手报名未通过审核。请检查报名信息与赛季截图是否符合要求，然后点击消息中的「重新填写报名」再次提交。',
      event_id: app.event_id,
      application_id: app.id,
    })
    if (status === 'approved') {
      const me = mockPlayers.find((p) => p.id === app.profile_id)
      if (me) {
        me.pw_username = app.pw_username
        me.nickname = app.display_name ?? me.nickname ?? app.pw_username
      }
      // 初始化个人数据：每名选手一行全 0 统计（演示模式写内存 mock，使其直接进入个人数据/排行）
      const stages = mockStages.filter((s) => !app.event_id || s.event_id === app.event_id)
      const first = [...stages].sort((a, b) => a.sort_order - b.sort_order)[0]
      if (first && !mockPlayerStats.some((x) => x.player_id === app.profile_id)) {
        mockPlayerStats.push({
          player_id: app.profile_id,
          player_name: app.display_name ?? me?.nickname ?? app.pw_username,
          pw_username: app.pw_username,
          team_id: null,
          team_name: '未入队',
          stage_id: first.id,
          stage_name: first.name,
          group_id: first.group_id ?? null,
          group_name: null,
          we: 0, rating_pro: 0, win_rate: 0, kd: 0, matches: 0, hs_rate: 0,
          kpr: 0, dpr: 0, adr: 0,
          total_kills: 0, total_deaths: 0, total_assists: 0, fpr: 0, awp_kpr: 0,
        })
      }
    }
    return
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return
  // 先更新申请审核状态（核心，保证审核一定生效）；管理员选定的段位/rating 一并记录到申请上
  const reviewPatch: Record<string, unknown> = {
    status,
    reviewed_at: new Date().toISOString(),
    reviewer_id: user.id,
  }
  if (rankVal) reviewPatch.highest_rank = rankVal
  // 审核确认的是「最高赛季 Rating」，只写 highest_rating；
  // 算华为分用的 season_rating 是报名时选手自填的独立值，审核不改动
  if (ratingVal != null) reviewPatch.highest_rating = ratingVal
  const { error } = await supabase
    .from('player_applications')
    .update(reviewPatch)
    .eq('id', id)
  if (error) throw error
  // 通过时回填选手资料（完美 ID / 昵称回填）；已有 admin/caster 角色不降级，仅 player/null 置为 player 进入选手池
  if (status === 'approved') {
    const { data, error: selErr } = await supabase
      .from('player_applications')
      .select('*')
      .eq('id', id)
      .single()
    if (selErr) throw selErr
    const app = data as PlayerApplication | null
    if (app) {
      const { data: prof } = await supabase
        .from('profiles')
        .select('role')
        .eq('id', app.profile_id)
        .maybeSingle()
      const keepRole = prof?.role === 'admin' || prof?.role === 'caster'
      const patch: Record<string, unknown> = {
        pw_username: app.pw_username,
        nickname: app.display_name ?? app.nickname ?? app.pw_username,
      }
      if (!keepRole) patch.role = 'player'
      // 段位 / rating / Steam64 ID 同步记录到选手信息表（profiles）
      if (rankVal) patch.highest_rank = rankVal
      if (ratingVal != null) patch.highest_rating = ratingVal
      if (app.steam_id) patch.steam_id = app.steam_id
      const { error: profErr } = await supabase
        .from('profiles')
        .update(patch)
        .eq('id', app.profile_id)
      if (profErr) {
        // 回填失败意味着选手不会进入选手池，必须显式报错，避免「已通过但池中查不到」
        throw new Error(
          `申请已通过，但选手资料回填失败（选手池将查不到该选手）：${profErr.message}。请确认已执行 grant update on public.profiles to authenticated 后重新审核。`,
        )
      }
      // 初始化个人数据：在其报名赛事的各阶段补全 0 值统计行，使其直接显示在「个人数据 / 个人排行」列表
      await ensurePlayerStats(app.profile_id, app.event_id)
    }
  } else if (rankVal || ratingVal != null) {
    // 拒绝时也记录段位/rating 到选手信息表（为客观信息，下次报名无需重新判定）
    const { data: appData } = await supabase
      .from('player_applications')
      .select('profile_id')
      .eq('id', id)
      .single()
    if (appData?.profile_id) {
      const patch: Record<string, unknown> = {}
      if (rankVal) patch.highest_rank = rankVal
      if (ratingVal != null) patch.highest_rating = ratingVal
      await supabase
        .from('profiles')
        .update(patch)
        .eq('id', appData.profile_id)
    }
  }
}

/** 审核通过后初始化个人数据：为该选手在其报名赛事的首个阶段补一行全 0 统计（每名选手仅一行，已存在则跳过） */
async function ensurePlayerStats(profileId: string, eventId: string | null) {
  if (!supabase) return
  const stages = await listStages(eventId ?? undefined)
  const first = [...stages].sort((a, b) => a.sort_order - b.sort_order)[0]
  if (!first) return
  const { error } = await supabase
    .from('player_stats')
    .upsert(
      {
        profile_id: profileId,
        stage_id: first.id,
        group_id: first.group_id ?? null,
        we: 0, rating_pro: 0, win_rate: 0, kd: 0, matches: 0, hs_rate: 0,
        kpr: 0, dpr: 0, adr: 0,
        total_kills: 0, total_deaths: 0, total_assists: 0, fpr: 0, awp_kpr: 0,
      },
      { onConflict: 'profile_id', ignoreDuplicates: true },
    )
  if (error) console.warn('选手个人数据初始化失败（不影响审核结果）：', error.message)
}

/** 选手池（仅完成个人注册审核通过的选手，可按完美 ID/姓名搜索；in_team 表示已加入战队，不可再选）
 *   eventId 用于按目标赛事过滤「已在同赛事他队正式入队」的选手（跨赛事可重复入队） */
export async function listPlayers(keyword?: string, eventId?: string | null): Promise<PlayerItem[]> {
  if (!isSupabaseConfigured || !supabase) {
    const kw = (keyword ?? '').trim().toLowerCase()
    return mockPlayers.filter(
      (p) =>
        !kw ||
        (p.pw_username ?? '').toLowerCase().includes(kw) ||
        (p.nickname ?? '').toLowerCase().includes(kw),
    )
  }
  let query = supabase
    .from('profiles')
    // 注意：steam_id 不在列级授权内（仅本人/管理员可见），此处不读取，避免权限错误
    .select('id, nickname, pw_username, highest_rank, highest_rating, team_members(team_id, status, event_id)')
    .in('role', ['player', 'caster', 'admin']) // 选手/解说/管理员均进入选手池（管理员本人也可参赛被选入战队）
    .not('pw_username', 'is', null) // 只有个人注册审核通过（回填完美 ID）的选手才进入选手池
  if (keyword) query = query.or(`pw_username.ilike.%${keyword}%,nickname.ilike.%${keyword}%`)
  const { data } = await query
  return ((data ?? []) as any[]).map((p) => {
    // 仅「正式队员」（active）且属于目标赛事视为已入队；替补可跨队，不影响正式入队判定
    const tm = (p.team_members ?? []) as Array<{ team_id: string; status: string; event_id: string | null }>
    const active = tm.filter((x) => x.status === 'active' && (!eventId || x.event_id === eventId))
    return {
      id: p.id,
      nickname: p.nickname,
      pw_username: p.pw_username,
      highest_rank: p.highest_rank ?? null,
      highest_rating: p.highest_rating ?? null,
      in_team: active.length > 0,
      team_id: active[0]?.team_id ?? null,
    }
  })
}

/**
 * 创建战队并登记队长（当前用户）：按赛事报名，队员由管理员在后台为战队选择。
 * 流程：前台选择赛事并提交战队信息 → 管理员在「战队报名审核」中为战队添加队员（≥5 人）→ 通过审核。
 */
export async function createTeam(
  name: string,
  tag: string,
  eventId: string,
): Promise<Team | null> {
  if (!isSupabaseConfigured || !supabase) {
    const team: Team = {
      id: `team-${Date.now()}`,
      name,
      tag,
      captain_id: 'demo-player',
      event_id: eventId,
      group_id: null, // 组别由管理员审核时分配
      status: 'pending',
      created_at: new Date().toISOString(),
    }
    mockTeams.push(team)
    const list = mockMembers[team.id] ?? (mockMembers[team.id] = [])
    const captain = mockPlayers.find((p) => p.id === 'demo-player')
    list.push({
      id: `m-${Date.now()}-captain`,
      team_id: team.id,
      profile_id: 'demo-player',
      nickname: captain?.nickname ?? '炎龙',
      pw_username: captain?.pw_username ?? null,
      is_captain: true,
      status: 'active',
    })
    return team
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return null
  const { data } = await supabase
    .from('teams')
    .insert({ name, tag, captain_id: user.id, event_id: eventId })
    .select('*')
    .single()
  const team = data as Team | null
  if (team) {
    // 报名前校验：同赛事已是其他战队正式队员则拒绝（防空名册残废队），并回滚刚创建的战队
    const { data: conflict } = await supabase
      .from('team_members')
      .select('team_id')
      .eq('profile_id', user.id)
      .eq('event_id', team.event_id)
      .eq('status', 'active')
      .limit(1)
    if (conflict && conflict.length > 0) {
      await supabase.from('teams').delete().eq('id', team.id)
      throw new Error('你在该赛事已是其他战队的正式队员，不能重复报名')
    }
    const { error } = await supabase
      .from('team_members')
      .insert({ team_id: team.id, profile_id: user.id, is_captain: true, status: 'active', event_id: team.event_id })
    if (error) {
      // 名册写入失败（如唯一索引兜底拦截）：回滚刚创建的战队，避免「报名成功但无队长」的残废队
      await supabase.from('teams').delete().eq('id', team.id)
      throw new Error(error.message)
    }
  }
  return team
}

/** 管理员为战队添加成员（后台选人；role=active 正式队员 / benched 替补）。
 *  约束：同一赛事内正式队员一人一队（数据库唯一索引）；替补可跨队（不受限）。
 *  同队内重复添加或违反正式队员约束时抛错。 */
export async function addTeamMember(
  teamId: string,
  profileId: string,
  role: 'active' | 'benched' = 'active',
): Promise<boolean> {
  if (!isSupabaseConfigured || !supabase) {
    const list = mockMembers[teamId] ?? (mockMembers[teamId] = [])
    if (list.some((m) => m.profile_id === profileId)) return false
    const p = mockPlayers.find((x) => x.id === profileId)
    list.push({
      id: `m-${Date.now()}-${profileId}`,
      team_id: teamId,
      profile_id: profileId,
      nickname: p?.nickname ?? null,
      pw_username: p?.pw_username ?? null,
      is_captain: false,
      status: role,
    })
    if (p && role === 'active') p.in_team = true
    return true
  }
  // 查战队所属赛事，随名册行冗余记录（正式队员按「赛事 + profile」唯一约束依赖此列）
  const { data: team } = await supabase
    .from('teams')
    .select('event_id')
    .eq('id', teamId)
    .maybeSingle()
  const { error } = await supabase.from('team_members').insert({
    team_id: teamId,
    profile_id: profileId,
    is_captain: false,
    status: role,
    event_id: team?.event_id ?? null,
  })
  if (error) throw new Error(error.message)
  return true
}

/** 管理员从战队移除队员（队长不可移除） */
export async function removeTeamMember(teamId: string, profileId: string): Promise<boolean> {
  if (!isSupabaseConfigured || !supabase) {
    const list = mockMembers[teamId] ?? []
    const idx = list.findIndex((m) => m.profile_id === profileId)
    if (idx >= 0 && !list[idx].is_captain) {
      list.splice(idx, 1)
      const p = mockPlayers.find((x) => x.id === profileId)
      if (p) p.in_team = false
      return true
    }
    return false
  }
  const { error } = await supabase
    .from('team_members')
    .delete()
    .eq('team_id', teamId)
    .eq('profile_id', profileId)
  return !error
}

/** 调整名册成员角色：队长 / 队员 / 替补。队长全队唯一，设置新队长时原队长自动降为队员 */
export async function updateTeamMemberRole(
  teamId: string,
  memberId: string,
  profileId: string,
  role: 'captain' | 'member' | 'bench',
): Promise<void> {
  if (!isSupabaseConfigured || !supabase) {
    const list = mockMembers[teamId] ?? []
    const m = list.find((x) => x.id === memberId)
    if (!m) return
    if (role === 'captain') {
      for (const o of list) if (o.is_captain) o.is_captain = false
      m.is_captain = true
      m.status = 'active'
      const t = mockTeams.find((x) => x.id === teamId)
      if (t) t.captain_id = profileId
    } else {
      m.is_captain = false
      m.status = role === 'bench' ? 'benched' : 'active'
    }
    return
  }
  if (role === 'captain') {
    // 该队现有队长降为队员，并同步 teams.captain_id（任一失败都必须显式报错，否则角色变了但约战权限不对应）
    const { error: downgradeErr } = await supabase
      .from('team_members')
      .update({ is_captain: false, status: 'active' })
      .eq('team_id', teamId)
      .eq('is_captain', true)
    if (downgradeErr) throw downgradeErr
    const { error: capErr } = await supabase
      .from('teams')
      .update({ captain_id: profileId })
      .eq('id', teamId)
    if (capErr) throw new Error(`战队队长同步失败：${capErr.message}`)
  }
  const patch =
    role === 'captain'
      ? { is_captain: true, status: 'active' }
      : role === 'bench'
        ? { is_captain: false, status: 'benched' }
        : { is_captain: false, status: 'active' }
  const { error } = await supabase
    .from('team_members')
    .update(patch)
    .eq('team_id', teamId)
    .eq('id', memberId)
  if (error) throw error
}

/** 管理员手动建队（数据录入页用）：直接以 approved 状态创建战队与名册 */
export async function createTeamByAdmin(input: {
  name: string
  tag: string
  eventId: string | null
  groupId: string | null
  captainId: string
  memberIds: string[]
}): Promise<Team | null> {
  if (!isSupabaseConfigured || !supabase) {
    const team: Team = {
      id: `team-${Date.now()}`,
      name: input.name,
      tag: input.tag,
      captain_id: input.captainId,
      event_id: input.eventId,
      group_id: input.groupId,
      status: 'approved',
      created_at: new Date().toISOString(),
    }
    mockTeams.push(team)
    const list = mockMembers[team.id] ?? (mockMembers[team.id] = [])
    const push = (pid: string, isCaptain: boolean) => {
      const p = mockPlayers.find((x) => x.id === pid)
      list.push({
        id: `m-${team.id}-${pid}`,
        team_id: team.id,
        profile_id: pid,
        nickname: p?.nickname ?? null,
        pw_username: p?.pw_username ?? null,
        is_captain: isCaptain,
        status: 'active',
      })
      if (p) p.in_team = true
    }
    push(input.captainId, true)
    for (const pid of input.memberIds) push(pid, false)
    return team
  }
  const { data } = await supabase
    .from('teams')
    .insert({
      name: input.name,
      tag: input.tag,
      captain_id: input.captainId,
      event_id: input.eventId,
      group_id: input.groupId,
      status: 'approved',
    })
    .select('*')
    .single()
  const team = data as Team | null
  if (team) {
    const members = [
      { team_id: team.id, profile_id: input.captainId, is_captain: true, status: 'active', event_id: team.event_id },
      ...input.memberIds.map((id) => ({
        team_id: team.id,
        profile_id: id,
        is_captain: false,
        status: 'active',
        event_id: team.event_id,
      })),
    ]
    await supabase.from('team_members').insert(members)
  }
  return team
}

/** 查询当前用户所在战队（队长或队员） */
export async function listMyTeams(): Promise<Team[]> {
  if (!isSupabaseConfigured || !supabase) {
    return mockTeams.filter((t) => t.captain_id === 'demo-player')
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return []
  const { data } = await supabase
    .from('team_members')
    .select('team:teams(*)')
    .eq('profile_id', user.id)
  return ((data ?? []) as any[]).map((r) => r.team as Team)
}

/** 查询战队名册（昵称/完美 ID 来自选手资料） */
export async function listMembers(teamId: string): Promise<TeamMember[]> {
  if (!isSupabaseConfigured || !supabase) {
    return mockMembers[teamId] ?? []
  }
  const { data } = await supabase
    .from('team_members')
    .select('*, profile:profiles(nickname, pw_username)')
    .eq('team_id', teamId)
  return ((data ?? []) as any[]).map((m) => ({
    id: m.id,
    team_id: m.team_id,
    profile_id: m.profile_id,
    nickname: m.profile?.nickname ?? null,
    pw_username: m.profile?.pw_username ?? null,
    is_captain: m.is_captain,
    status: m.status,
  }))
}
