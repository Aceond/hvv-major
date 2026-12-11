// 选马制（分组后由队长选人）—— 后台数据访问层
// 阶段一：管理员为通过审核的个人选手指定组别，并在组内指定队长（自动建队）。
// 阶段二：队长从同组选人。
// 阶段三：组内 1-5 档 + 队友交换（同组同档、身份对等、双方队长确认）。
import { supabase, isSupabaseConfigured } from '@/lib/supabase'
import type { Group, PlayerApplication, Team } from './types'

/** 档位取值范围（与数据库 check 约束一致） */
export const TIERS = [1, 2, 3, 4, 5] as const

/** 某赛事已通过审核、进入选马池的选手（含组别与队长状态） */
export interface DraftPlayer {
  /** 报名行 id（操作对象） */
  application_id: string
  profile_id: string
  event_id: string | null
  display_name: string | null
  pw_username: string
  steam_id: string | null
  huawei_score: number | null
  highest_rank: string | null
  /** 管理员指定的组别（未分组为 null） */
  group_id: string | null
  /** 档位 1-5（未分档为 null） */
  tier: number | null
  /** 已作为队长创建的队伍 id（未指定为 null） */
  captain_team_id: string | null
  captain_team_name: string | null
  /** 已加入的其他队伍（作为队员）id；非空时不能再被指定为队长 */
  joined_team_id: string | null
  joined_team_name: string | null
}

/** 某赛事已通过审核、进入选马池的选手（含组别与队长状态） */
export async function listDraftPlayers(eventId: string): Promise<DraftPlayer[]> {
  if (!isSupabaseConfigured || !supabase) return []

  const { data: apps, error: appErr } = await supabase
    .from('player_applications')
    .select('*')
    .eq('event_id', eventId)
    .eq('status', 'approved')
    .order('huawei_score', { ascending: false, nullsFirst: false })
  if (appErr) throw new Error(`加载选马池失败：${appErr.message}`)

  // 该赛事下的全部战队（用于判定谁是队长 / 谁已入队）
  const { data: teams, error: teamErr } = await supabase
    .from('teams')
    .select('id, name, captain_id, event_id')
    .eq('event_id', eventId)
  if (teamErr) throw new Error(`加载战队失败：${teamErr.message}`)
  const teamMap = new Map((teams ?? []).map((t: any) => [t.id as string, t]))

  // 该赛事下的名册（判定「已作为队员入队」）
  const { data: members, error: memErr } = await supabase
    .from('team_members')
    .select('team_id, profile_id, is_captain, status, event_id')
    .eq('event_id', eventId)
  if (memErr) throw new Error(`加载名册失败：${memErr.message}`)

  const captainByProfile = new Map<string, any>()
  const joinedByProfile = new Map<string, any>()
  for (const m of (members ?? []) as any[]) {
    if (m.status !== 'active') continue // 替补不算占用名额
    const team = teamMap.get(m.team_id)
    if (!team) continue
    if (m.is_captain) captainByProfile.set(m.profile_id, team)
    else joinedByProfile.set(m.profile_id, team)
  }
  // 兜底：teams.captain_id 与名册不同步时也认作队长
  for (const t of (teams ?? []) as any[]) {
    if (t.captain_id && !captainByProfile.has(t.captain_id)) captainByProfile.set(t.captain_id, t)
  }

  return ((apps ?? []) as PlayerApplication[]).map((a) => {
    const capTeam = captainByProfile.get(a.profile_id) ?? null
    const joinTeam = joinedByProfile.get(a.profile_id) ?? null
    return {
      application_id: a.id,
      profile_id: a.profile_id,
      event_id: a.event_id,
      display_name: a.display_name,
      pw_username: a.pw_username,
      steam_id: a.steam_id ?? null,
      huawei_score: a.huawei_score ?? null,
      highest_rank: a.highest_rank ?? null,
      group_id: (a as any).group_id ?? null,
      tier: (a as any).tier ?? null,
      captain_team_id: capTeam?.id ?? null,
      captain_team_name: capTeam?.name ?? null,
      joined_team_id: joinTeam?.id ?? null,
      joined_team_name: joinTeam?.name ?? null,
    }
  })
}

/** 为选手指定组别（null = 移出分组） */
export async function setPlayerGroup(applicationId: string, groupId: string | null): Promise<void> {
  if (!isSupabaseConfigured || !supabase) return
  const { error } = await supabase
    .from('player_applications')
    .update({ group_id: groupId })
    .eq('id', applicationId)
  if (error) throw new Error(`设置组别失败：${error.message}`)
}

/** 批量指定组别（一次给多名选手分到同一组） */
export async function setPlayerGroupBatch(
  applicationIds: string[],
  groupId: string | null,
): Promise<void> {
  if (!isSupabaseConfigured || !supabase) return
  if (applicationIds.length === 0) return
  const { error } = await supabase
    .from('player_applications')
    .update({ group_id: groupId })
    .in('id', applicationIds)
  if (error) throw new Error(`批量设置组别失败：${error.message}`)
}

/** 为选手指定档位（1-5；null = 清除档位） */
export async function setPlayerTier(applicationId: string, tier: number | null): Promise<void> {
  if (!isSupabaseConfigured || !supabase) return
  if (tier !== null && !(tier >= 1 && tier <= 5)) throw new Error('档位只能是 1-5')
  const { error } = await supabase
    .from('player_applications')
    .update({ tier })
    .eq('id', applicationId)
  if (error) throw new Error(`设置档位失败：${error.message}`)
}

/** 批量指定档位 */
export async function setPlayerTierBatch(
  applicationIds: string[],
  tier: number | null,
): Promise<void> {
  if (!isSupabaseConfigured || !supabase) return
  if (applicationIds.length === 0) return
  if (tier !== null && !(tier >= 1 && tier <= 5)) throw new Error('档位只能是 1-5')
  const { error } = await supabase
    .from('player_applications')
    .update({ tier })
    .in('id', applicationIds)
  if (error) throw new Error(`批量设置档位失败：${error.message}`)
}

/**
 * 按华为分在组内自动分档（均分 5 档，覆盖已有档位）。
 * 返回受影响人数。仅管理员可调用（数据库函数内校验）。
 */
export async function autoTier(eventId: string, groupId: string): Promise<number> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { data, error } = await supabase.rpc('draft_auto_tier', {
    p_event_id: eventId,
    p_group_id: groupId,
  })
  if (error) throw new Error(error.message || '自动分档失败')
  return (data as number) ?? 0
}

/** 生成不重名的默认队名（「XX 的队伍」，撞名自动加序号） */
async function uniqueTeamName(base: string): Promise<string> {
  if (!supabase) return base
  const { data } = await supabase.from('teams').select('name')
  const taken = new Set(((data ?? []) as any[]).map((t) => t.name as string))
  if (!taken.has(base)) return base
  for (let i = 2; i < 200; i++) {
    const candidate = `${base} ${i}`
    if (!taken.has(candidate)) return candidate
  }
  return `${base} ${Date.now()}`
}

/**
 * 指定队长并自动建队。
 * 前置：选手已通过审核、已分组、且未在其他队伍中（未入队、非队长）。
 * 建出的队伍 status=approved（管理员直接建，无需再审核），队长自动入名册。
 */
export async function designateCaptain(input: {
  applicationId: string
  /** 自定义队名；不传则用「{选手名} 的队伍」 */
  teamName?: string
  teamTag?: string
}): Promise<Team> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库，无法指定队长')

  const { data: app, error: appErr } = await supabase
    .from('player_applications')
    .select('*')
    .eq('id', input.applicationId)
    .single()
  if (appErr || !app) throw new Error(`读取报名信息失败：${appErr?.message ?? '记录不存在'}`)
  const a = app as PlayerApplication & { group_id?: string | null }

  if (a.status !== 'approved') throw new Error('只能指定已通过审核的选手为队长')
  if (!a.event_id) throw new Error('该选手没有关联赛事，无法建队')
  if (!a.group_id) throw new Error('请先为该选手指定组别，再指定队长')
  // 队长本人占一个首发档位；未分档会让「首发 1-5 档各一人」这条规则算错
  if (!(a as any).tier) throw new Error('请先为该选手指定档位（1-5），再指定队长')

  // 是否已是队长 / 已入队（避免违反「同赛事正式队员一人一队」唯一索引）
  const { data: existing } = await supabase
    .from('team_members')
    .select('team_id, is_captain, status')
    .eq('profile_id', a.profile_id)
    .eq('event_id', a.event_id)
    .eq('status', 'active')
  if ((existing ?? []).length > 0) {
    const asCaptain = (existing ?? []).some((m: any) => m.is_captain)
    throw new Error(asCaptain ? '该选手已经是队长了' : '该选手已加入其他队伍，不能再被指定为队长')
  }

  const baseName =
    input.teamName?.trim() || `${a.display_name?.trim() || a.pw_username} 的队伍`
  const name = await uniqueTeamName(baseName)

  const { data: team, error: teamErr } = await supabase
    .from('teams')
    .insert({
      name,
      tag: input.teamTag?.trim() || null,
      captain_id: a.profile_id,
      event_id: a.event_id,
      group_id: a.group_id,
      status: 'approved',
    })
    .select('*')
    .single()
  if (teamErr || !team) throw new Error(`建队失败：${teamErr?.message ?? '未知错误'}`)

  const { error: memErr } = await supabase.from('team_members').insert({
    team_id: (team as any).id,
    profile_id: a.profile_id,
    is_captain: true,
    status: 'active',
    event_id: a.event_id,
  })
  if (memErr) {
    // 名册写入失败必须回滚队伍，否则留下「有队无队长」的空壳
    await supabase.from('teams').delete().eq('id', (team as any).id)
    throw new Error(`队长入队失败（已回滚建队）：${memErr.message}`)
  }

  return team as Team
}

/**
 * 撤销队长：删除其队伍（名册级联删除），选手回到选马池。
 * 若队伍已产生比赛记录（matches 引用）则拒绝，避免外键报错与赛程数据丢失。
 */
export async function revokeCaptain(teamId: string): Promise<void> {
  if (!isSupabaseConfigured || !supabase) return

  const { data: team } = await supabase.from('teams').select('id, name').eq('id', teamId).maybeSingle()
  if (!team) throw new Error('队伍不存在或已被删除')

  // 队内已有其他队员时拒绝：撤销队长会连带删除整支队伍，不能静默把队员踢出
  const { data: roster } = await supabase
    .from('team_members')
    .select('profile_id, is_captain')
    .eq('team_id', teamId)
  const others = (roster ?? []).filter((m: any) => !m.is_captain)
  if (others.length > 0) {
    throw new Error(`该队伍已有 ${others.length} 名队员，请先清空名册再撤销队长`)
  }

  const { data: matches } = await supabase
    .from('matches')
    .select('id')
    .or(`team_a_id.eq.${teamId},team_b_id.eq.${teamId},winner_id.eq.${teamId}`)
    .limit(1)
  if ((matches ?? []).length > 0) {
    throw new Error('该队伍已排入赛程，不能撤销队长（请先删除相关比赛）')
  }

  // 名册随 teams 级联删除；此处显式删一次，兼容未配置 cascade 的旧库
  await supabase.from('team_members').delete().eq('team_id', teamId)
  const { error } = await supabase.from('teams').delete().eq('id', teamId)
  if (error) throw new Error(`撤销队长失败：${error.message}`)
}

/** 组别列表（复用赛事模块的读取） */
export async function listDraftGroups(): Promise<Group[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data } = await supabase.from('groups').select('*').order('sort_order')
  return (data as Group[]) ?? []
}

// ============================================================
// 阶段二：队长从前台选同组选手
// 选人/放人一律走 security definer RPC（draft_pick / draft_release），
// 「只能选同组」由数据库强制校验，前端拦不住直接调 API 的情况。
// ============================================================

/** 本队名册中的一名成员（含档位） */
export interface DraftRosterMember {
  member_id: string
  profile_id: string
  display_name: string | null
  pw_username: string | null
  is_captain: boolean
  status: 'active' | 'benched'
  tier: number | null
}

/** 我这支队伍的名册（含档位；队长专用） */
export async function getDraftRoster(teamId: string): Promise<DraftRosterMember[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data, error } = await supabase.rpc('draft_roster', { p_team_id: teamId })
  if (error) throw new Error(error.message || '加载名册失败')
  return (data as DraftRosterMember[]) ?? []
}

/** 候选池中的一名选手 */
export interface DraftPoolPlayer {
  application_id: string
  profile_id: string
  display_name: string | null
  pw_username: string
  huawei_score: number | null
  highest_rank: string | null
  /** 档位 1-5（未分档为 null，不能选为首发） */
  tier: number | null
  /** 本队首发（含队长）已占用该档位：首发需 1-5 档各一人 */
  tier_taken: boolean
  /** 已被其他队伍选为替补（替补可跨队，仍可选） */
  benched_elsewhere: boolean
}

/** 正式队员人数上限（与数据库函数保持一致；首发需 1-5 档各一人） */
export const MAX_ACTIVE = 5
/** 替补上限的兜底值：实际以赛事表的 bench_limit 为准（管理员在后台按赛事自定） */
export const DEFAULT_BENCH_LIMIT = 3

/** 我担任队长的战队（选马页只对这些队伍开放） */
export async function listMyCaptainTeams(): Promise<Team[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return []
  const { data, error } = await supabase
    .from('teams')
    .select('*')
    .eq('captain_id', user.id)
    .order('created_at', { ascending: false })
  if (error) throw new Error(`加载队伍失败：${error.message}`)
  return (data as Team[]) ?? []
}

/** 某队队长可见的同组待选选手 */
export async function getDraftPool(teamId: string): Promise<DraftPoolPlayer[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data, error } = await supabase.rpc('draft_pool', { p_team_id: teamId })
  if (error) throw new Error(error.message || '加载选马池失败')
  return (data as DraftPoolPlayer[]) ?? []
}

/** 选人：把同组选手选入本队（active 正式队员 / benched 替补） */
export async function pickDraftPlayer(
  teamId: string,
  profileId: string,
  role: 'active' | 'benched',
): Promise<void> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { error } = await supabase.rpc('draft_pick', {
    p_team_id: teamId,
    p_profile_id: profileId,
    p_role: role,
  })
  if (error) throw new Error(error.message || '选人失败')
}

/** 放人：把已选选手放回选马池（队伍开赛后锁定） */
export async function releaseDraftPlayer(teamId: string, profileId: string): Promise<void> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { error } = await supabase.rpc('draft_release', {
    p_team_id: teamId,
    p_profile_id: profileId,
  })
  if (error) throw new Error(error.message || '移除失败')
}

// ============================================================
// 阶段三：队友交换
// 规则由数据库函数强制：同组同档、身份对等（正式换正式 / 替补换替补）、
// 队长不可被交换、双方队伍均未开赛、发起方队长发起 + 对方队长确认。
// ============================================================

/** 可交换对象（同组其他队伍的队员，不含队长与未分档选手） */
export interface TradeCandidate {
  team_id: string
  team_name: string
  profile_id: string
  display_name: string | null
  pw_username: string
  tier: number | null
  status: 'active' | 'benched'
}

/** 一条交换请求 */
export interface DraftTrade {
  id: string
  event_id: string
  from_team_id: string
  from_team_name: string
  from_profile_id: string
  from_name: string | null
  to_team_id: string
  to_team_name: string
  to_profile_id: string
  to_name: string | null
  tier: number
  status: 'pending' | 'accepted' | 'rejected' | 'cancelled'
  created_at: string
  resolved_at: string | null
  /** true = 对方发给我、等我确认；false = 我发起的 */
  is_incoming: boolean
}

/** 同组其他队伍中可交换的队员 */
export async function listTradeCandidates(teamId: string): Promise<TradeCandidate[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data, error } = await supabase.rpc('draft_trade_candidates', { p_team_id: teamId })
  if (error) throw new Error(error.message || '加载可交换对象失败')
  return (data as TradeCandidate[]) ?? []
}

/** 我这支队伍相关的交换请求（待处理在前） */
export async function listDraftTrades(teamId: string): Promise<DraftTrade[]> {
  if (!isSupabaseConfigured || !supabase) return []
  const { data, error } = await supabase.rpc('draft_trades', { p_team_id: teamId })
  if (error) throw new Error(error.message || '加载交换记录失败')
  return (data as DraftTrade[]) ?? []
}

/** 发起交换：用我队选手换对方队伍选手 */
export async function requestTrade(
  fromTeamId: string,
  fromProfileId: string,
  toTeamId: string,
  toProfileId: string,
): Promise<string> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { data, error } = await supabase.rpc('draft_trade_request', {
    p_from_team_id: fromTeamId,
    p_from_profile_id: fromProfileId,
    p_to_team_id: toTeamId,
    p_to_profile_id: toProfileId,
  })
  if (error) throw new Error(error.message || '发起交换失败')
  return data as string
}

/** 确认 / 拒绝交换（仅被请求方队长可调用） */
export async function respondTrade(tradeId: string, accept: boolean): Promise<void> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { error } = await supabase.rpc('draft_trade_respond', {
    p_trade_id: tradeId,
    p_accept: accept,
  })
  if (error) throw new Error(error.message || '处理交换失败')
}

/** 撤回自己发起的交换 */
export async function cancelTrade(tradeId: string): Promise<void> {
  if (!isSupabaseConfigured || !supabase) throw new Error('未配置数据库')
  const { error } = await supabase.rpc('draft_trade_cancel', { p_trade_id: tradeId })
  if (error) throw new Error(error.message || '撤回失败')
}
