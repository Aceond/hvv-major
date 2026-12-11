<script setup lang="ts">
// 选马制 · 阶段二/三：队长从同组选人 + 队友交换（仅队长可见）
// 「只能选同组」「首发 1-5 档各一人」「人数上限」「开赛后锁定」
// 「同档才能交换 / 身份对等 / 双方确认」全部由数据库函数强制校验。
import { computed, onMounted, ref, watch } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import type { EventItem, Group, Team } from '@/api/types'
import { listEvents } from '@/api/event'
import { listGroups } from '@/api/match'
import {
  cancelTrade,
  getDraftPool,
  getDraftRoster,
  listDraftTrades,
  listMyCaptainTeams,
  listTradeCandidates,
  MAX_ACTIVE,
  DEFAULT_BENCH_LIMIT,
  pickDraftPlayer,
  releaseDraftPlayer,
  requestTrade,
  respondTrade,
  TIERS,
  type DraftPoolPlayer,
  type DraftRosterMember,
  type DraftTrade,
  type TradeCandidate,
} from '@/api/draft'

const teams = ref<Team[]>([])
const events = ref<EventItem[]>([])
const groups = ref<Group[]>([])
const currentTeamId = ref('')
const pool = ref<DraftPoolPlayer[]>([])
const roster = ref<DraftRosterMember[]>([])
const trades = ref<DraftTrade[]>([])
const candidates = ref<TradeCandidate[]>([])
const loading = ref(false)
const acting = ref('')

/** 发起交换表单 */
const tradeVisible = ref(false)
const tradeSaving = ref(false)
const tradeMine = ref('')
const tradeTheirs = ref('')

const currentTeam = computed(() => teams.value.find((t) => t.id === currentTeamId.value) ?? null)
/** 当前队伍所属赛事（替补上限按赛事配置） */
const currentEvent = computed(
  () => events.value.find((e) => e.id === currentTeam.value?.event_id) ?? null,
)
/** 本赛事的替补上限：管理员在后台按赛事自定，0 = 不允许选替补 */
const benchLimit = computed(() => {
  const n = currentEvent.value?.bench_limit
  return typeof n === 'number' && n >= 0 ? n : DEFAULT_BENCH_LIMIT
})
const activeMembers = computed(() => roster.value.filter((m) => m.status === 'active'))
const benchMembers = computed(() => roster.value.filter((m) => m.status === 'benched'))
const activeFull = computed(() => activeMembers.value.length >= MAX_ACTIVE)
const benchFull = computed(() => benchLimit.value <= 0 || benchMembers.value.length >= benchLimit.value)

/** 首发已占用的档位 */
const takenTiers = computed(
  () => new Set(activeMembers.value.map((m) => m.tier).filter((t): t is number => !!t)),
)
/** 首发还缺哪些档位 */
const missingTiers = computed(() => TIERS.filter((t) => !takenTiers.value.has(t)))

/** 待我确认的交换 */
const incomingTrades = computed(() =>
  trades.value.filter((t) => t.status === 'pending' && t.is_incoming),
)
/** 我发起、等待对方确认的交换 */
const outgoingTrades = computed(() =>
  trades.value.filter((t) => t.status === 'pending' && !t.is_incoming),
)
/** 已结束的交换（只留最近几条） */
const historyTrades = computed(() => trades.value.filter((t) => t.status !== 'pending').slice(0, 8))

/** 有 pending 交换的选手（这些人不能再选 / 放 / 换） */
const pendingProfiles = computed(() => {
  const s = new Set<string>()
  for (const t of trades.value) {
    if (t.status !== 'pending') continue
    s.add(t.from_profile_id)
    s.add(t.to_profile_id)
  }
  return s
})

/** 我方可选的交换筹码：非队长成员 */
const myTradeable = computed(() => roster.value.filter((m) => !m.is_captain))

/** 对方候选按「与我所选筹码同档 + 同身份」过滤 */
const compatibleCandidates = computed(() => {
  const mine = myTradeable.value.find((m) => m.profile_id === tradeMine.value)
  if (!mine) return candidates.value
  return candidates.value.filter((c) => c.tier === mine.tier && c.status === mine.status)
})

function eventName(id: string | null) {
  return events.value.find((e) => e.id === id)?.name ?? '未关联赛事'
}

function groupName(id: string | null) {
  return groups.value.find((g) => g.id === id)?.name ?? '未分组'
}

function memberName(m: DraftRosterMember) {
  return m.display_name || m.pw_username || '未知选手'
}

function tierLabel(tier: number | null) {
  return tier ? `${tier} 档` : '未分档'
}

function statusLabel(s: string) {
  return s === 'active' ? '首发' : '替补'
}

function tradeStatusLabel(s: DraftTrade['status']) {
  switch (s) {
    case 'accepted':
      return '已生效'
    case 'rejected':
      return '对方拒绝'
    case 'cancelled':
      return '已撤回'
    default:
      return '待确认'
  }
}

async function loadTeamData() {
  if (!currentTeamId.value) {
    pool.value = []
    roster.value = []
    trades.value = []
    candidates.value = []
    return
  }
  loading.value = true
  try {
    const [p, r, t, c] = await Promise.all([
      getDraftPool(currentTeamId.value),
      getDraftRoster(currentTeamId.value),
      listDraftTrades(currentTeamId.value),
      listTradeCandidates(currentTeamId.value),
    ])
    pool.value = p
    roster.value = r
    trades.value = t
    candidates.value = c
  } catch (e) {
    ElMessage.error((e as Error).message || '加载失败')
    pool.value = []
    roster.value = []
    trades.value = []
    candidates.value = []
  } finally {
    loading.value = false
  }
}

async function pick(p: DraftPoolPlayer, role: 'active' | 'benched') {
  if (!currentTeamId.value) return
  acting.value = `${p.profile_id}:${role}`
  try {
    await pickDraftPlayer(currentTeamId.value, p.profile_id, role)
    ElMessage.success(`已选入「${p.display_name || p.pw_username}」`)
    await loadTeamData()
  } catch (e) {
    ElMessage.error((e as Error).message || '选人失败')
  } finally {
    acting.value = ''
  }
}

async function release(m: DraftRosterMember) {
  if (!currentTeamId.value) return
  try {
    await ElMessageBox.confirm(
      `确认把「${memberName(m)}」放回选马池吗？放出后其他队长可以选走。`,
      '放回选马池',
      { type: 'warning', confirmButtonText: '放回', cancelButtonText: '取消' },
    )
  } catch {
    return
  }
  acting.value = `release:${m.profile_id}`
  try {
    await releaseDraftPlayer(currentTeamId.value, m.profile_id)
    ElMessage.success('已放回选马池')
    await loadTeamData()
  } catch (e) {
    ElMessage.error((e as Error).message || '移除失败')
  } finally {
    acting.value = ''
  }
}

function openTrade() {
  tradeMine.value = ''
  tradeTheirs.value = ''
  tradeVisible.value = true
}

function onMineChange() {
  // 换了筹码后，对方候选要重新按档位/身份过滤
  tradeTheirs.value = ''
}

async function submitTrade() {
  if (!currentTeamId.value) return
  if (!tradeMine.value || !tradeTheirs.value) {
    ElMessage.warning('请选择双方要交换的选手')
    return
  }
  const target = candidates.value.find((c) => c.profile_id === tradeTheirs.value)
  if (!target) {
    ElMessage.warning('请选择对方队伍的选手')
    return
  }
  tradeSaving.value = true
  try {
    await requestTrade(currentTeamId.value, tradeMine.value, target.team_id, target.profile_id)
    ElMessage.success('交换请求已发出，等待对方队长确认')
    tradeVisible.value = false
    await loadTeamData()
  } catch (e) {
    ElMessage.error((e as Error).message || '发起交换失败')
  } finally {
    tradeSaving.value = false
  }
}

async function respond(t: DraftTrade, accept: boolean) {
  if (accept) {
    try {
      await ElMessageBox.confirm(
        `确认用你队的「${t.to_name}」换「${t.from_team_name}」的「${t.from_name}」吗？\n双方都是 ${t.tier} 档，交换后各自档位结构不变。`,
        '确认交换',
        { type: 'warning', confirmButtonText: '同意交换', cancelButtonText: '取消' },
      )
    } catch {
      return
    }
  }
  acting.value = `trade:${t.id}`
  try {
    await respondTrade(t.id, accept)
    ElMessage.success(accept ? '交换已生效' : '已拒绝')
    await loadTeamData()
  } catch (e) {
    ElMessage.error((e as Error).message || '处理失败')
  } finally {
    acting.value = ''
  }
}

async function cancel(t: DraftTrade) {
  acting.value = `trade:${t.id}`
  try {
    await cancelTrade(t.id)
    ElMessage.success('已撤回')
    await loadTeamData()
  } catch (e) {
    ElMessage.error((e as Error).message || '撤回失败')
  } finally {
    acting.value = ''
  }
}

onMounted(async () => {
  const [myTeams, evts, grps] = await Promise.all([
    listMyCaptainTeams(),
    listEvents(),
    listGroups(),
  ])
  teams.value = myTeams
  events.value = evts
  groups.value = grps
  if (myTeams.length > 0) {
    currentTeamId.value = myTeams[0].id
  }
})

watch(currentTeamId, loadTeamData)
</script>

<template>
  <div class="draft-page">
    <header class="page-head">
      <h1>选马</h1>
      <p>
        从你所在组别的待选池中挑选队员。首发 {{ MAX_ACTIVE }} 人（含队长），必须
        <strong>1-5 档各一人</strong>；替补 {{ benchLimit }} 人，不限档位。
      </p>
    </header>

    <!-- 非队长：明确告知而不是空白页 -->
    <div v-if="!loading && teams.length === 0" class="empty-card">
      <h2>你还不是任何队伍的队长</h2>
      <p>管理员在后台指定队长后，你会在这里看到所属组别的待选选手。</p>
    </div>

    <template v-else>
      <div class="toolbar">
        <el-select v-model="currentTeamId" placeholder="选择队伍" style="width: 280px">
          <el-option
            v-for="t in teams"
            :key="t.id"
            :label="`${t.name} · ${eventName(t.event_id)} · ${groupName(t.group_id)}`"
            :value="t.id"
          />
        </el-select>

        <div v-if="currentTeam" class="quota">
          <span class="quota-chip" :class="{ full: activeFull }">
            首发 {{ activeMembers.length }} / {{ MAX_ACTIVE }}
          </span>
          <span class="quota-chip" :class="{ full: benchFull }">
            替补 {{ benchMembers.length }} / {{ benchLimit }}
          </span>
          <span class="quota-tip">{{ groupName(currentTeam.group_id) }} · 仅可选择同组选手</span>
        </div>
      </div>

      <!-- 档位进度 -->
      <div v-if="currentTeam" class="tier-bar">
        <span class="tier-bar-label">首发档位</span>
        <span
          v-for="t in TIERS"
          :key="t"
          class="tier-chip"
          :class="{ ok: takenTiers.has(t) }"
        >
          {{ t }} 档 {{ takenTiers.has(t) ? '✓' : '缺' }}
        </span>
        <span v-if="missingTiers.length > 0" class="tier-tip">
          还缺 {{ missingTiers.join('、') }} 档
        </span>
        <span v-else class="tier-tip ok">首发档位已齐</span>
      </div>

      <div v-loading="loading" class="draft-grid">
        <!-- 左：同组待选池 -->
        <section class="panel">
          <h2>本组待选选手 <small>{{ pool.length }} 人</small></h2>
          <el-table :data="pool" stripe empty-text="本组已无待选选手">
            <el-table-column prop="display_name" label="选手" min-width="110">
              <template #default="{ row }">
                <span class="pw-name">{{ row.display_name || '-' }}</span>
              </template>
            </el-table-column>
            <el-table-column prop="pw_username" label="完美 ID" min-width="130" />
            <el-table-column label="档位" width="90" align="center">
              <template #default="{ row }">
                <el-tag v-if="row.tier" size="small" :type="row.tier_taken ? 'info' : 'warning'">
                  {{ row.tier }} 档
                </el-tag>
                <span v-else class="muted">未分档</span>
              </template>
            </el-table-column>
            <el-table-column label="华为分" width="100" align="center">
              <template #default="{ row }">
                <span class="huawei">{{ row.huawei_score ?? '-' }}</span>
              </template>
            </el-table-column>
            <el-table-column label="段位" width="110" align="center">
              <template #default="{ row }">
                <span :class="{ muted: !row.highest_rank }">{{ row.highest_rank || '未记录' }}</span>
              </template>
            </el-table-column>
            <el-table-column label="操作" width="200" align="center">
              <template #default="{ row }">
                <el-button
                  size="small"
                  type="primary"
                  :disabled="activeFull || !row.tier || row.tier_taken || pendingProfiles.has(row.profile_id)"
                  :title="
                    !row.tier
                      ? '未分档选手不能当首发'
                      : row.tier_taken
                        ? `你的首发已有 ${row.tier} 档队员`
                        : pendingProfiles.has(row.profile_id)
                          ? '该选手有未处理的交换请求'
                          : ''
                  "
                  :loading="acting === `${row.profile_id}:active`"
                  @click="pick(row, 'active')"
                >
                  选为首发
                </el-button>
                <el-button
                  size="small"
                  plain
                  :disabled="benchFull || pendingProfiles.has(row.profile_id)"
                  :title="pendingProfiles.has(row.profile_id) ? '该选手有未处理的交换请求' : ''"
                  :loading="acting === `${row.profile_id}:benched`"
                  @click="pick(row, 'benched')"
                >
                  替补
                </el-button>
              </template>
            </el-table-column>
          </el-table>
        </section>

        <!-- 右：我的队伍 -->
        <section class="panel">
          <h2>我的队伍 <small>{{ currentTeam?.name }}</small></h2>

          <p class="roster-label">首发（{{ activeMembers.length }} / {{ MAX_ACTIVE }}）</p>
          <ul class="roster">
            <li v-for="m in activeMembers" :key="m.member_id">
              <span class="r-name">{{ memberName(m) }}</span>
              <el-tag size="small" effect="plain">{{ tierLabel(m.tier) }}</el-tag>
              <el-tag v-if="m.is_captain" size="small" type="warning" effect="dark">队长</el-tag>
              <el-button
                v-else
                size="small"
                type="danger"
                link
                :disabled="pendingProfiles.has(m.profile_id)"
                :title="pendingProfiles.has(m.profile_id) ? '该选手有未处理的交换请求' : ''"
                :loading="acting === `release:${m.profile_id}`"
                @click="release(m)"
              >
                放回池子
              </el-button>
            </li>
            <li v-if="activeMembers.length === 0" class="r-empty">暂无首发</li>
          </ul>

          <p class="roster-label">替补（{{ benchMembers.length }} / {{ benchLimit }}）</p>
          <ul class="roster">
            <li v-for="m in benchMembers" :key="m.member_id">
              <span class="r-name">{{ memberName(m) }}</span>
              <el-tag size="small" effect="plain" type="info">{{ tierLabel(m.tier) }}</el-tag>
              <el-button
                size="small"
                type="danger"
                link
                :disabled="pendingProfiles.has(m.profile_id)"
                :title="pendingProfiles.has(m.profile_id) ? '该选手有未处理的交换请求' : ''"
                :loading="acting === `release:${m.profile_id}`"
                @click="release(m)"
              >
                放回池子
              </el-button>
            </li>
            <li v-if="benchMembers.length === 0" class="r-empty">暂无替补</li>
          </ul>

          <p class="roster-tip">队伍开赛（已有完赛记录）后阵容锁定，不能再放人或交换。</p>
        </section>
      </div>

      <!-- 交换 -->
      <section class="panel trade-panel">
        <div class="trade-head">
          <h2>队友交换</h2>
          <el-button
            size="small"
            type="primary"
            plain
            :disabled="myTradeable.length === 0"
            :title="myTradeable.length === 0 ? '你的队伍还没有可交换的队员' : ''"
            @click="openTrade"
          >
            发起交换
          </el-button>
        </div>
        <p class="trade-rule">
          规则：双方队长商量后由一方发起、另一方确认。<strong>只能同组同档交换</strong>；
          正式换正式、替补换替补；<strong>队长不能被交换</strong>；双方队伍都未开赛。
        </p>

        <!-- 待我确认 -->
        <template v-if="incomingTrades.length > 0">
          <p class="roster-label">待你确认（{{ incomingTrades.length }}）</p>
          <ul class="roster">
            <li v-for="t in incomingTrades" :key="t.id" class="trade-item">
              <span class="r-name">
                「{{ t.from_team_name }}」的 <b>{{ t.from_name }}</b>
                <span class="arrow">⇄</span>
                你队的 <b>{{ t.to_name }}</b>
                <el-tag size="small" class="ml">{{ t.tier }} 档</el-tag>
              </span>
              <el-button
                size="small"
                type="primary"
                :loading="acting === `trade:${t.id}`"
                @click="respond(t, true)"
              >
                同意
              </el-button>
              <el-button
                size="small"
                type="danger"
                plain
                :loading="acting === `trade:${t.id}`"
                @click="respond(t, false)"
              >
                拒绝
              </el-button>
            </li>
          </ul>
        </template>

        <!-- 我发起的 -->
        <template v-if="outgoingTrades.length > 0">
          <p class="roster-label">等待对方确认（{{ outgoingTrades.length }}）</p>
          <ul class="roster">
            <li v-for="t in outgoingTrades" :key="t.id" class="trade-item">
              <span class="r-name">
                你队的 <b>{{ t.from_name }}</b>
                <span class="arrow">⇄</span>
                「{{ t.to_team_name }}」的 <b>{{ t.to_name }}</b>
                <el-tag size="small" class="ml">{{ t.tier }} 档</el-tag>
              </span>
              <el-button
                size="small"
                type="warning"
                plain
                :loading="acting === `trade:${t.id}`"
                @click="cancel(t)"
              >
                撤回
              </el-button>
            </li>
          </ul>
        </template>

        <p v-if="incomingTrades.length === 0 && outgoingTrades.length === 0" class="r-empty">
          当前没有进行中的交换
        </p>

        <!-- 历史 -->
        <template v-if="historyTrades.length > 0">
          <p class="roster-label">最近记录</p>
          <ul class="roster history">
            <li v-for="t in historyTrades" :key="t.id" class="trade-item">
              <span class="r-name">
                {{ t.from_name }}（{{ t.from_team_name }}）
                <span class="arrow">⇄</span>
                {{ t.to_name }}（{{ t.to_team_name }}）
              </span>
              <el-tag
                size="small"
                :type="t.status === 'accepted' ? 'success' : 'info'"
                effect="plain"
              >
                {{ tradeStatusLabel(t.status) }}
              </el-tag>
            </li>
          </ul>
        </template>
      </section>
    </template>

    <!-- 发起交换弹窗 -->
    <el-dialog v-model="tradeVisible" title="发起队友交换" width="520px">
      <el-form label-width="100px">
        <el-form-item label="我方选手">
          <el-select
            v-model="tradeMine"
            placeholder="选择你要换出的队员"
            style="width: 100%"
            @change="onMineChange"
          >
            <el-option
              v-for="m in myTradeable"
              :key="m.profile_id"
              :label="`${memberName(m)} · ${tierLabel(m.tier)} · ${statusLabel(m.status)}`"
              :value="m.profile_id"
            />
          </el-select>
        </el-form-item>
        <el-form-item label="对方选手">
          <el-select
            v-model="tradeTheirs"
            placeholder="选择对方队伍要换入的队员"
            style="width: 100%"
            :disabled="!tradeMine"
          >
            <el-option
              v-for="c in compatibleCandidates"
              :key="c.profile_id"
              :label="`${c.display_name || c.pw_username} · ${c.team_name} · ${tierLabel(c.tier)} · ${statusLabel(c.status)}`"
              :value="c.profile_id"
            />
          </el-select>
          <div class="form-tip">
            <template v-if="!tradeMine">先选我方选手，这里只会列出<strong>同档位、同身份</strong>的对方队员</template>
            <template v-else-if="compatibleCandidates.length === 0">
              同组其他队伍里没有与该选手同档位且同身份（首发/替补）的可交换队员
            </template>
            <template v-else>已按同档位、同身份自动过滤</template>
          </div>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="tradeVisible = false">取消</el-button>
        <el-button type="primary" :loading="tradeSaving" @click="submitTrade">
          发出请求
        </el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.draft-page {
  max-width: 1280px;
  margin: 0 auto;
  padding: 28px 24px 48px;
}

.page-head h1 {
  margin: 0 0 6px;
  font-size: 26px;
  font-weight: 800;
  color: var(--ui-text);
}

.page-head p {
  margin: 0 0 22px;
  color: var(--ui-text-muted);
  font-size: 14px;
}

.page-head strong {
  color: var(--ui-primary);
}

.empty-card {
  padding: 48px 24px;
  border: 1px solid var(--ui-border);
  border-radius: 14px;
  background: var(--ui-surface);
  text-align: center;
}

.empty-card h2 {
  margin: 0 0 8px;
  font-size: 18px;
  color: var(--ui-text);
}

.empty-card p {
  margin: 0;
  color: var(--ui-text-muted);
  font-size: 14px;
}

.toolbar {
  display: flex;
  align-items: center;
  gap: 16px;
  margin-bottom: 14px;
  flex-wrap: wrap;
}

.quota {
  display: flex;
  align-items: center;
  gap: 10px;
  flex-wrap: wrap;
}

.quota-chip {
  padding: 5px 12px;
  border-radius: 8px;
  background: var(--ui-surface-2);
  color: var(--ui-text);
  font-size: 13px;
  font-weight: 700;
}

.quota-chip.full {
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
}

.quota-tip {
  font-size: 12px;
  color: var(--ui-text-muted);
}

.tier-bar {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-bottom: 18px;
  padding: 10px 14px;
  border: 1px solid var(--ui-border);
  border-radius: 12px;
  background: var(--ui-surface);
  flex-wrap: wrap;
}

.tier-bar-label {
  font-size: 13px;
  font-weight: 700;
  color: var(--ui-text-soft);
}

.tier-chip {
  padding: 4px 10px;
  border-radius: 8px;
  border: 1px dashed var(--ui-border);
  color: var(--ui-text-muted);
  font-size: 12px;
  font-weight: 700;
}

.tier-chip.ok {
  border-style: solid;
  border-color: transparent;
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
}

.tier-tip {
  margin-left: auto;
  font-size: 12px;
  color: var(--ui-text-muted);
}

.tier-tip.ok {
  color: var(--ui-primary);
  font-weight: 700;
}

.draft-grid {
  display: grid;
  grid-template-columns: minmax(0, 1.9fr) minmax(0, 1fr);
  gap: 18px;
  align-items: start;
}

.panel {
  padding: 18px;
  border: 1px solid var(--ui-border);
  border-radius: 14px;
  background: var(--ui-surface);
}

.panel h2 {
  margin: 0 0 14px;
  font-size: 16px;
  font-weight: 800;
  color: var(--ui-text);
}

.panel h2 small {
  margin-left: 8px;
  font-size: 12px;
  font-weight: 600;
  color: var(--ui-text-muted);
}

.pw-name {
  font-weight: 700;
  color: var(--ui-primary);
}

.huawei {
  font-weight: 800;
  color: var(--ui-primary);
}

.muted {
  color: var(--ui-text-muted);
  font-size: 12px;
}

.roster-label {
  margin: 16px 0 8px;
  font-size: 13px;
  font-weight: 700;
  color: var(--ui-text-soft);
}

.roster-label:first-of-type {
  margin-top: 0;
}

.roster {
  margin: 0;
  padding: 0;
  list-style: none;
  border: 1px solid var(--ui-border);
  border-radius: 10px;
  overflow: hidden;
}

.roster li {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 10px 12px;
  border-bottom: 1px solid var(--ui-border);
}

.roster li:last-child {
  border-bottom: 0;
}

.r-name {
  flex: 1;
  min-width: 0;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: 14px;
  font-weight: 600;
  color: var(--ui-text);
}

.r-empty {
  color: var(--ui-text-muted);
  font-size: 13px;
}

.roster-tip {
  margin: 14px 0 0;
  font-size: 12px;
  color: var(--ui-text-muted);
  line-height: 1.6;
}

.trade-panel {
  margin-top: 18px;
}

.trade-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
}

.trade-head h2 {
  margin: 0;
}

.trade-rule {
  margin: 10px 0 4px;
  font-size: 13px;
  color: var(--ui-text-muted);
  line-height: 1.7;
}

.trade-rule strong {
  color: var(--ui-primary);
}

.trade-item .arrow {
  margin: 0 6px;
  color: var(--ui-text-muted);
}

.trade-item .ml {
  margin-left: 8px;
}

.roster.history li {
  color: var(--ui-text-muted);
}

.form-tip {
  margin-top: 6px;
  font-size: 12px;
  color: var(--ui-text-muted);
  line-height: 1.6;
}

.form-tip strong {
  color: var(--ui-primary);
}

@media (max-width: 1024px) {
  .draft-grid {
    grid-template-columns: minmax(0, 1fr);
  }
}
</style>
