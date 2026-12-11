<script setup lang="ts">
// 选马制 · 阶段一/三：选手分组 + 分档 + 指定队长（自动建队）
// 阶段二（队长从同组选人）与交换在前台 DraftPick.vue。
import { computed, onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import type { EventItem, Group } from '@/api/types'
import { listEvents } from '@/api/event'
import {
  autoTier,
  designateCaptain,
  listDraftGroups,
  listDraftPlayers,
  revokeCaptain,
  setPlayerGroup,
  setPlayerGroupBatch,
  setPlayerTier,
  setPlayerTierBatch,
  TIERS,
  type DraftPlayer,
} from '@/api/draft'

const events = ref<EventItem[]>([])
const groups = ref<Group[]>([])
const players = ref<DraftPlayer[]>([])
const loading = ref(false)
const currentEvent = ref('')
/** 当前赛事显示名：组别与档位都是每届独立，弹窗/提示里必须点明是哪一届 */
const currentEventName = computed(() => {
  const e = events.value.find((x) => x.id === currentEvent.value)
  if (!e) return '未选择赛事'
  return e.edition ? `${e.name}（第 ${e.edition} 届）` : e.name
})
const groupFilter = ref('') // '' = 全部；'none' = 未分组
const tierFilter = ref<number | '' | 'none'>('') // '' = 全部；'none' = 未分档
const selected = ref<DraftPlayer[]>([])

/** 指定队长弹窗 */
const captainVisible = ref(false)
const captainSaving = ref(false)
const captainTarget = ref<DraftPlayer | null>(null)
const captainForm = reactive({ teamName: '', teamTag: '' })

/** 批量分组 */
const batchGroup = ref<string>('')
const batchSaving = ref(false)

/** 批量分档 */
const batchTier = ref<number | null>(null)
const tierSaving = ref(false)

/** 自动分档（按华为分在组内均分 5 档） */
const autoTierSaving = ref(false)

function groupName(id: string | null) {
  return groups.value.find((g) => g.id === id)?.name ?? '未分组'
}

const filtered = computed(() =>
  players.value.filter((p) => {
    if (groupFilter.value === 'none' && p.group_id) return false
    if (groupFilter.value && groupFilter.value !== 'none' && p.group_id !== groupFilter.value) return false
    if (tierFilter.value === 'none' && p.tier) return false
    if (tierFilter.value !== '' && tierFilter.value !== 'none' && p.tier !== tierFilter.value) return false
    return true
  }),
)

/** 各组人数 / 队长数统计 */
const stats = computed(() => {
  const base = { total: players.value.length, ungrouped: 0, captains: 0, untiered: 0 }
  const perGroup = groups.value.map((g) => ({
    id: g.id,
    name: g.name,
    players: 0,
    captains: 0,
  }))
  for (const p of players.value) {
    if (p.captain_team_id) base.captains++
    if (!p.tier) base.untiered++
    if (!p.group_id) {
      base.ungrouped++
      continue
    }
    const hit = perGroup.find((g) => g.id === p.group_id)
    if (hit) {
      hit.players++
      if (p.captain_team_id) hit.captains++
    }
  }
  return { base, perGroup }
})

/** 当前筛选组别下各档人数（用于展示分档是否均衡） */
const tierStats = computed(() => {
  const scope = players.value.filter((p) => {
    if (groupFilter.value === 'none') return !p.group_id
    if (groupFilter.value) return p.group_id === groupFilter.value
    return true
  })
  return TIERS.map((t) => ({
    tier: t,
    count: scope.filter((p) => p.tier === t).length,
  }))
})

async function load() {
  if (!currentEvent.value) {
    players.value = []
    return
  }
  loading.value = true
  try {
    players.value = await listDraftPlayers(currentEvent.value)
    selected.value = []
  } catch (e) {
    ElMessage.error((e as Error).message || '加载失败')
  } finally {
    loading.value = false
  }
}

/**
 * 切换赛事：档位/组别都是「某人在某届赛事」的属性，跨赛事互不相干。
 * 所以换赛事时必须把筛选和批量目标清空，否则会带着上一届的条件看新赛事，
 * 误以为「这届没人」，甚至把上一届的组别批量套到这届选手身上。
 */
async function onEventChange() {
  groupFilter.value = ''
  tierFilter.value = ''
  batchGroup.value = ''
  batchTier.value = null
  await load()
}

/** 单人改组（行内下拉） */
async function changeGroup(row: DraftPlayer, groupId: string | null) {
  const prev = row.group_id
  try {
    await setPlayerGroup(row.application_id, groupId)
    row.group_id = groupId
    ElMessage.success(`已分到「${groupName(groupId)}」`)
  } catch (e) {
    row.group_id = prev // 失败回滚下拉显示
    ElMessage.error((e as Error).message || '设置组别失败')
  }
}

/** 批量分组：把勾选选手分到同一组 */
async function applyBatch() {
  if (selected.value.length === 0) {
    ElMessage.warning('请先勾选选手')
    return
  }
  const target = batchGroup.value === 'none' ? null : batchGroup.value
  if (!target && batchGroup.value !== 'none') {
    ElMessage.warning('请选择目标组别')
    return
  }
  batchSaving.value = true
  try {
    const ids = selected.value.map((p) => p.application_id)
    await setPlayerGroupBatch(ids, target)
    for (const p of selected.value) p.group_id = target
    ElMessage.success(`已把 ${currentEventName.value} 的 ${ids.length} 名选手分到「${groupName(target)}」`)
    selected.value = []
  } catch (e) {
    ElMessage.error((e as Error).message || '批量分组失败')
  } finally {
    batchSaving.value = false
  }
}

/** 单人改档（行内下拉） */
async function changeTier(row: DraftPlayer, tier: number | null) {
  const prev = row.tier
  try {
    await setPlayerTier(row.application_id, tier)
    row.tier = tier
    ElMessage.success(tier ? `已设为 ${tier} 档` : '已清除档位')
  } catch (e) {
    row.tier = prev // 失败回滚下拉显示
    ElMessage.error((e as Error).message || '设置档位失败')
  }
}

/** 批量分档：把勾选选手设为同一档 */
async function applyTierBatch() {
  if (selected.value.length === 0) {
    ElMessage.warning('请先勾选选手')
    return
  }
  if (batchTier.value === null) {
    ElMessage.warning('请选择目标档位')
    return
  }
  tierSaving.value = true
  try {
    const ids = selected.value.map((p) => p.application_id)
    await setPlayerTierBatch(ids, batchTier.value)
    for (const p of selected.value) p.tier = batchTier.value
    ElMessage.success(`已把 ${currentEventName.value} 的 ${ids.length} 名选手设为 ${batchTier.value} 档`)
    selected.value = []
  } catch (e) {
    ElMessage.error((e as Error).message || '批量分档失败')
  } finally {
    tierSaving.value = false
  }
}

/** 按华为分自动分档：对当前筛选的组别执行（组内按华为分降序均分 5 档） */
async function runAutoTier() {
  const gid = groupFilter.value
  if (!gid || gid === 'none') {
    ElMessage.warning('请先在上方选中一个具体组别，再执行自动分档')
    return
  }
  const gname = groupName(gid)
  try {
    await ElMessageBox.confirm(
      `赛事：${currentEventName.value}\n组别：${gname}\n\n` +
        `将按华为分从高到低，把该组选手均分为 1-5 档。\n` +
        `该组已有档位会被覆盖，之后可再手动调整。\n\n` +
        `只影响本赛事的选手，其他赛事的档位不受影响。`,
      '按华为分自动分档',
      { type: 'warning', confirmButtonText: '开始分档', cancelButtonText: '取消' },
    )
  } catch {
    return
  }
  autoTierSaving.value = true
  try {
    const n = await autoTier(currentEvent.value, gid)
    ElMessage.success(`已为「${currentEventName.value} · ${gname}」${n} 名选手自动分档`)
    await load()
  } catch (e) {
    ElMessage.error((e as Error).message || '自动分档失败')
  } finally {
    autoTierSaving.value = false
  }
}

function openCaptain(row: DraftPlayer) {
  captainTarget.value = row
  captainForm.teamName = `${row.display_name?.trim() || row.pw_username} 的队伍`
  captainForm.teamTag = ''
  captainVisible.value = true
}

async function confirmCaptain() {
  const row = captainTarget.value
  if (!row) return
  captainSaving.value = true
  try {
    const team = await designateCaptain({
      applicationId: row.application_id,
      teamName: captainForm.teamName,
      teamTag: captainForm.teamTag,
    })
    ElMessage.success(`已指定为队长，队伍「${team.name}」已创建`)
    captainVisible.value = false
    await load()
  } catch (e) {
    ElMessage.error((e as Error).message || '指定队长失败')
  } finally {
    captainSaving.value = false
  }
}

async function handleRevoke(row: DraftPlayer) {
  if (!row.captain_team_id) return
  try {
    await ElMessageBox.confirm(
      `确认撤销「${row.display_name || row.pw_username}」的队长身份吗？\n队伍「${row.captain_team_name}」及其名册会被删除，选手回到选马池。`,
      '撤销队长',
      { type: 'warning', confirmButtonText: '撤销', cancelButtonText: '取消' },
    )
  } catch {
    return
  }
  try {
    await revokeCaptain(row.captain_team_id)
    ElMessage.success('已撤销队长')
    await load()
  } catch (e) {
    ElMessage.error((e as Error).message || '撤销失败')
  }
}

onMounted(async () => {
  events.value = await listEvents()
  groups.value = await listDraftGroups()
  // 默认选中最新一届（列表已按届数倒序）
  const signup = events.value.find((e) => e.status === 'signup') ?? events.value[0]
  if (signup) {
    currentEvent.value = signup.id
    await load()
  }
})
</script>

<template>
  <div>
    <h2>选马分组</h2>
    <p class="page-tip">
      流程：选手通过审核 → 指定组别 → 指定档位（1-5）→ 组内指定队长（自动建队）→ 队长从同组选人。
      只显示该赛事<strong>已通过审核</strong>的个人选手。<br />
      档位规则：每支队伍<strong>首发必须 1-5 档各一人</strong>（队长本人占一档），替补不限档位。<br />
      <strong>组别与档位都是「每届赛事独立」的</strong>：同一名选手在 M11 和 M12 可以是不同组、不同档，
      改这里的任何数据都不会影响其他赛事。
    </p>

    <div class="filters-bar">
      <el-select
        v-model="currentEvent"
        placeholder="选择赛事"
        class="event-filter"
        @change="onEventChange"
      >
        <el-option
          v-for="e in events"
          :key="e.id"
          :label="`${e.name}${e.edition ? `（第 ${e.edition} 届）` : ''}`"
          :value="e.id"
        />
      </el-select>

      <el-radio-group v-model="groupFilter">
        <el-radio-button value="">全部（{{ stats.base.total }}）</el-radio-button>
        <el-radio-button v-for="g in groups" :key="g.id" :value="g.id">
          {{ g.name }}（{{ stats.perGroup.find((x) => x.id === g.id)?.players ?? 0 }}）
        </el-radio-button>
        <el-radio-button value="none">未分组（{{ stats.base.ungrouped }}）</el-radio-button>
      </el-radio-group>

      <span class="stat-chip">已指定队长 {{ stats.base.captains }} 人</span>
      <span class="stat-chip" :class="{ warn: stats.base.untiered > 0 }">
        未分档 {{ stats.base.untiered }} 人
      </span>
    </div>

    <!-- 档位筛选 + 分布 -->
    <div class="filters-bar">
      <el-radio-group v-model="tierFilter" size="small">
        <el-radio-button value="">全部档位</el-radio-button>
        <el-radio-button v-for="t in tierStats" :key="t.tier" :value="t.tier">
          {{ t.tier }} 档（{{ t.count }}）
        </el-radio-button>
        <el-radio-button value="none">未分档</el-radio-button>
      </el-radio-group>

      <el-button
        size="small"
        type="warning"
        plain
        :loading="autoTierSaving"
        :disabled="!groupFilter || groupFilter === 'none'"
        :title="!groupFilter || groupFilter === 'none' ? '先在上方选中一个具体组别' : ''"
        @click="runAutoTier"
      >
        按华为分自动分档
      </el-button>
      <span class="batch-tip">自动分档会覆盖该组已有档位，之后可手动微调</span>
    </div>

    <!-- 批量分组 / 批量分档 -->
    <div class="batch-bar">
      <span class="batch-label">已勾选 {{ selected.length }} 人</span>
      <el-select v-model="batchGroup" placeholder="目标组别" clearable style="width: 140px">
        <el-option v-for="g in groups" :key="g.id" :label="g.name" :value="g.id" />
        <el-option label="移出分组" value="none" />
      </el-select>
      <el-button
        type="primary"
        plain
        :loading="batchSaving"
        :disabled="selected.length === 0"
        @click="applyBatch"
      >
        批量分组
      </el-button>

      <el-divider direction="vertical" />

      <el-select v-model="batchTier" placeholder="目标档位" clearable style="width: 120px">
        <el-option v-for="t in TIERS" :key="t" :label="`${t} 档`" :value="t" />
      </el-select>
      <el-button
        type="primary"
        plain
        :loading="tierSaving"
        :disabled="selected.length === 0"
        @click="applyTierBatch"
      >
        批量分档
      </el-button>
      <span class="batch-tip">先在表格左侧勾选选手，再选组别 / 档位点对应按钮</span>
    </div>

    <el-table
      v-loading="loading"
      :data="filtered"
      stripe
      empty-text="该赛事暂无已通过审核的选手"
      @selection-change="(rows: DraftPlayer[]) => (selected = rows)"
    >
      <el-table-column type="selection" width="46" />

      <el-table-column prop="display_name" label="选手姓名" min-width="110">
        <template #default="{ row }">
          <span class="pw-name">{{ row.display_name || '-' }}</span>
        </template>
      </el-table-column>

      <el-table-column prop="pw_username" label="完美 ID" min-width="140">
        <template #default="{ row }">{{ row.pw_username }}</template>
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

      <el-table-column label="组别" width="150">
        <template #default="{ row }">
          <el-select
            :model-value="row.group_id"
            placeholder="未分组"
            clearable
            size="small"
            style="width: 130px"
            @update:model-value="(v: string | null) => changeGroup(row, v ?? null)"
          >
            <el-option v-for="g in groups" :key="g.id" :label="g.name" :value="g.id" />
          </el-select>
        </template>
      </el-table-column>

      <el-table-column label="档位" width="120" align="center">
        <template #default="{ row }">
          <el-select
            :model-value="row.tier"
            placeholder="未分档"
            clearable
            size="small"
            style="width: 100px"
            @update:model-value="(v: number | null) => changeTier(row, v ?? null)"
          >
            <el-option v-for="t in TIERS" :key="t" :label="`${t} 档`" :value="t" />
          </el-select>
        </template>
      </el-table-column>

      <el-table-column label="身份" min-width="170">
        <template #default="{ row }">
          <template v-if="row.captain_team_id">
            <el-tag type="warning" effect="dark" size="small">队长</el-tag>
            <span class="team-sub">{{ row.captain_team_name }}</span>
          </template>
          <template v-else-if="row.joined_team_id">
            <el-tag type="info" effect="plain" size="small">已入队</el-tag>
            <span class="team-sub">{{ row.joined_team_name }}</span>
          </template>
          <el-tag v-else type="success" effect="plain" size="small">待选</el-tag>
        </template>
      </el-table-column>

      <el-table-column label="操作" width="150" align="center" fixed="right">
        <template #default="{ row }">
          <el-button
            v-if="!row.captain_team_id"
            size="small"
            type="primary"
            :disabled="!row.group_id || !row.tier || !!row.joined_team_id"
            :title="
              !row.group_id
                ? '先指定组别'
                : !row.tier
                  ? '先指定档位（队长占一个首发档位）'
                  : row.joined_team_id
                    ? '该选手已入队'
                    : ''
            "
            @click="openCaptain(row)"
          >
            指定队长
          </el-button>
          <el-button v-else size="small" type="danger" plain @click="handleRevoke(row)">
            撤销队长
          </el-button>
        </template>
      </el-table-column>
    </el-table>

    <!-- 指定队长 -->
    <el-dialog v-model="captainVisible" title="指定队长" width="460px">
      <div v-if="captainTarget" class="edit-head">
        <b>{{ captainTarget.display_name || '-' }}</b>
        <span>
          · {{ captainTarget.pw_username }} · {{ groupName(captainTarget.group_id) }} ·
          {{ captainTarget.tier ? `${captainTarget.tier} 档` : '未分档' }}
        </span>
      </div>
      <el-form label-width="90px">
        <el-form-item label="队伍名称">
          <el-input v-model="captainForm.teamName" maxlength="40" placeholder="如：炎龙战队" />
          <div class="form-tip">留空则默认「{选手名} 的队伍」；重名会自动加序号</div>
        </el-form-item>
        <el-form-item label="队标缩写">
          <el-input v-model="captainForm.teamTag" maxlength="6" placeholder="如：NV（可留空）" />
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="captainVisible = false">取消</el-button>
        <el-button type="primary" :loading="captainSaving" @click="confirmCaptain">
          确认并建队
        </el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.page-tip {
  margin: 0 0 16px;
  font-size: 13px;
  color: var(--cs2-text-muted);
  line-height: 1.6;
}

.page-tip strong {
  color: var(--cs2-accent);
}

.filters-bar {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-bottom: 12px;
  flex-wrap: wrap;
}

.event-filter {
  width: 220px;
  flex-shrink: 0;
}

.stat-chip {
  padding: 4px 10px;
  border-radius: 6px;
  font-size: 13px;
  color: var(--cs2-accent);
  background: var(--cs2-panel-2);
}

.stat-chip.warn {
  color: #e6a23c;
}

.batch-bar {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-bottom: 14px;
  padding: 10px 12px;
  border: 1px solid var(--cs2-border);
  border-radius: 8px;
  background: var(--cs2-panel-2);
  flex-wrap: wrap;
}

.batch-label {
  font-size: 13px;
  font-weight: 700;
  color: var(--cs2-accent);
}

.batch-tip {
  font-size: 12px;
  color: var(--cs2-text-muted);
}

.pw-name {
  font-weight: 700;
  color: var(--cs2-accent);
}

.huawei {
  font-weight: 800;
  color: var(--cs2-accent);
}

.muted {
  color: var(--cs2-text-muted);
  font-size: 12px;
}

.team-sub {
  margin-left: 6px;
  font-size: 12px;
  color: var(--cs2-text-muted);
}

.edit-head {
  display: flex;
  align-items: baseline;
  gap: 8px;
  margin-bottom: 18px;
  padding-bottom: 12px;
  border-bottom: 1px solid var(--cs2-border);
  font-size: 13px;
}

.edit-head b {
  color: var(--cs2-accent);
  font-size: 15px;
}

.edit-head span {
  color: var(--cs2-text-muted);
}

.form-tip {
  margin-top: 4px;
  font-size: 12px;
  color: var(--cs2-text-muted);
  line-height: 1.5;
}
</style>
