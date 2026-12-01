<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import type { ApplicationStatus, EventItem, PlayerApplication } from '@/api/types'
import { CS2_RANKS } from '@/api/types'
import { listEvents } from '@/api/event'
import {
  listPlayerApplications,
  reviewPlayerApplication,
  updatePlayerApplication,
  updatePlayerSteamId,
} from '@/api/admin'
import { formatDateTime } from '@/utils/format'
import { calcHuaweiScore } from '@/api/registration'

const rows = ref<PlayerApplication[]>([])
const events = ref<EventItem[]>([])
const loading = ref(false)
const filter = ref<'all' | ApplicationStatus>('all')
const currentEvent = ref('') // 赛事筛选：'' = 全部
/** 待审核行管理员选定的近 3 赛季最高段位（key = 申请 id） */
const rankDraft = ref<Record<string, string>>({})
/** 待审核行管理员确认的最高段位 Rating（key = 申请 id） */
const ratingDraft = ref<Record<string, number | null>>({})

/** 手动修改 Steam64 位 ID 弹窗 */
const steamEditVisible = ref(false)
const steamEditApp = ref<PlayerApplication | null>(null)
const steamEditValue = ref('')

function openSteamEdit(row: PlayerApplication) {
  steamEditApp.value = row
  steamEditValue.value = row.steam_id ?? ''
  steamEditVisible.value = true
}

/** 编辑选手申请资料（姓名 / 完美 ID / Steam64 / 段位 / Rating / 在职信息） */
const editVisible = ref(false)
const editSaving = ref(false)
const editRow = ref<PlayerApplication | null>(null)
const editForm = reactive({
  display_name: '',
  pw_username: '',
  steam_id: '',
  highest_rank: '',
  season_rating: null as number | null,
  employment_status: '' as '' | 'employed' | 'unemployed',
  location: '',
  employee_no: '',
})

function openEdit(row: PlayerApplication) {
  editRow.value = row
  editForm.display_name = row.display_name ?? ''
  editForm.pw_username = row.pw_username ?? ''
  editForm.steam_id = row.steam_id ?? ''
  editForm.highest_rank = row.highest_rank ?? ''
  // 老数据可能只有 highest_rating，回退取用避免编辑框空白
  editForm.season_rating = row.season_rating ?? row.highest_rating ?? null
  editForm.employment_status = (row.employment_status as '' | 'employed' | 'unemployed') || 'unemployed'
  editForm.location = row.location ?? ''
  editForm.employee_no = row.employee_no ?? ''
  editVisible.value = true
}

async function saveEdit() {
  const row = editRow.value
  if (!row) return
  editSaving.value = true
  try {
    const rating = editForm.season_rating
    // 管理员改了 Rating 就按新值重算华为分（其余各项取该报名行已有战绩），
    // 保证华为分排行榜与个人中心看到的是同一个数
    let huawei: number | null | undefined
    const canRecalc =
      rating != null && rating > 0 &&
      row.ladder_score != null &&
      row.season_we != null &&
      row.season_adr != null &&
      row.season_matches != null && row.season_matches >= 2 &&
      row.season_winrate != null
    if (canRecalc) {
      huawei = calcHuaweiScore({
        ladderScore: row.ladder_score!,
        rating,
        we: row.season_we!,
        adr: row.season_adr!,
        matches: row.season_matches!,
        winrate: row.season_winrate!,
      })
    }
    await updatePlayerApplication(row.id, row.profile_id, {
      display_name: editForm.display_name,
      pw_username: editForm.pw_username,
      steam_id: editForm.steam_id,
      highest_rank: editForm.highest_rank,
      highest_rating: rating,
      season_rating: rating,
      huawei_score: huawei,
      employment_status: editForm.employment_status,
      location: editForm.location,
      employee_no: editForm.employee_no,
    })
    ElMessage.success('选手资料已更新')
    editVisible.value = false
    load()
  } catch (e: any) {
    ElMessage.error(e?.message || '保存失败')
  } finally {
    editSaving.value = false
  }
}

async function saveSteamEdit() {
  const app = steamEditApp.value
  if (!app) return
  const val = steamEditValue.value.trim()
  if (val && !/^\d{17}$/.test(val)) {
    ElMessage.warning('Steam64 位 ID 应为 17 位数字')
    return
  }
  try {
    await updatePlayerSteamId(app.profile_id, val || null, app.id)
    app.steam_id = val || null
    ElMessage.success('Steam64 位 ID 已更新')
    steamEditVisible.value = false
  } catch (e: any) {
    ElMessage.error(e?.message || '更新失败')
  }
}

const filteredRows = computed(() =>
  rows.value.filter((a) =>
    (filter.value === 'all' ? true : a.status === filter.value) &&
    (!currentEvent.value || a.event_id === currentEvent.value),
  ),
)

const counts = computed(() => {
  const inEvent = rows.value.filter((a) => !currentEvent.value || a.event_id === currentEvent.value)
  return {
    all: inEvent.length,
    pending: inEvent.filter((a) => a.status === 'pending').length,
    approved: inEvent.filter((a) => a.status === 'approved').length,
    rejected: inEvent.filter((a) => a.status === 'rejected').length,
  }
})

async function load() {
  loading.value = true
  try {
    rows.value = await listPlayerApplications(currentEvent.value || undefined)
    events.value = await listEvents()
    // 重置段位/rating 草稿（以已记录值回显）
    rankDraft.value = Object.fromEntries(
      rows.value.filter((a) => a.status === 'pending' && a.highest_rank).map((a) => [a.id, a.highest_rank as string]),
    )
    ratingDraft.value = Object.fromEntries(
      rows.value
        .filter((a) => a.status === 'pending' && (a.season_rating ?? a.highest_rating) != null)
        .map((a) => [a.id, (a.season_rating ?? a.highest_rating) as number]),
    )
  } finally {
    loading.value = false
  }
}

function eventName(eventId: string | null) {
  return events.value.find((e) => e.id === eventId)?.name ?? '-'
}

async function decide(app: PlayerApplication, status: ApplicationStatus) {
  const action = status === 'approved' ? '通过' : '拒绝'
  const label = `${app.display_name || '未填写姓名'}（${app.pw_username}）`
  const rank = rankDraft.value[app.id]
  const rating = ratingDraft.value[app.id]
  const confirmLines = [
    `确认${action}「${label}」的个人注册申请吗？通过后将进入选手池。`,
  ]
  if (rank) confirmLines.push(`近 3 赛季最高段位：${rank}`)
  if (rating != null && !Number.isNaN(rating)) confirmLines.push(`最高段位 Rating：${rating}`)
  try {
    await ElMessageBox.confirm(
      confirmLines.join('\n'),
      '审核确认',
      { type: 'warning', confirmButtonText: action, cancelButtonText: '取消' },
    )
  } catch {
    return
  }
  try {
    await reviewPlayerApplication(app.id, status, rank, rating)
  } catch (e: any) {
    ElMessage.error(e.message || '审核操作失败，请检查数据库权限')
    return
  }
  ElMessage.success(`已${action}「${label}」`)
  load()
}

onMounted(load)
</script>

<template>
  <div>
    <h2>个人选手审核</h2>

    <div class="filters-bar">
      <el-radio-group v-model="filter">
        <el-radio-button value="all">全部（{{ counts.all }}）</el-radio-button>
        <el-radio-button value="pending">待审核（{{ counts.pending }}）</el-radio-button>
        <el-radio-button value="approved">已通过（{{ counts.approved }}）</el-radio-button>
        <el-radio-button value="rejected">已拒绝（{{ counts.rejected }}）</el-radio-button>
      </el-radio-group>

      <el-select
        v-model="currentEvent"
        placeholder="全部赛事"
        clearable
        class="event-filter"
        @change="load"
      >
        <el-option
          v-for="e in events"
          :key="e.id"
          :label="`${e.name}${e.edition ? `（第 ${e.edition} 届）` : ''}`"
          :value="e.id"
        />
      </el-select>
    </div>

    <el-table v-loading="loading" :data="filteredRows" stripe empty-text="暂无个人注册申请">
      <el-table-column prop="display_name" label="选手姓名" min-width="110">
        <template #default="{ row }">
          <span class="pw-name">{{ row.display_name || '-' }}</span>
        </template>
      </el-table-column>
      <el-table-column prop="pw_username" label="完美 ID" min-width="140">
        <template #default="{ row }">
          <span class="pw-name">{{ row.pw_username }}</span>
        </template>
      </el-table-column>
      <el-table-column label="Steam64 ID" min-width="180">
        <template #default="{ row }">
          <span :class="{ 'no-rank': !row.steam_id }">{{ row.steam_id || '未填写' }}</span>
          <el-button link type="primary" size="small" @click="openSteamEdit(row)">修改</el-button>
        </template>
      </el-table-column>
      <el-table-column label="报名赛事" min-width="130">
        <template #default="{ row }">
          <el-tag size="small" effect="plain">{{ eventName(row.event_id) }}</el-tag>
        </template>
      </el-table-column>
      <el-table-column label="在职状态" min-width="140">
        <template #default="{ row }">
          <template v-if="row.employment_status === 'employed'">
            <el-tag size="small" type="success" effect="plain">在职</el-tag>
            <div class="emp-sub">{{ row.location }} · 工号 {{ row.employee_no }}</div>
          </template>
          <el-tag v-else size="small" type="info" effect="plain">离职</el-tag>
        </template>
      </el-table-column>
      <el-table-column label="赛季截图" min-width="260">
        <template #default="{ row }">
          <div class="shots">
            <el-image
              v-for="(s, i) in row.screenshots"
              :key="i"
              :src="s"
              :preview-src-list="row.screenshots"
              :initial-index="i"
              fit="cover"
              preview-teleported
              class="shot"
            />
            <span v-if="row.screenshots.length === 0" class="no-shot">未上传</span>
          </div>
        </template>
      </el-table-column>
      <el-table-column label="近3赛季最高段位" min-width="150">
        <template #default="{ row }">
          <el-select
            v-if="row.status === 'pending'"
            v-model="rankDraft[row.id]"
            placeholder="查看战绩后选择"
            clearable
            size="small"
            style="width: 130px"
          >
            <el-option v-for="r in CS2_RANKS" :key="r" :label="r" :value="r" />
          </el-select>
          <el-tag v-else-if="row.highest_rank" size="small" type="warning" effect="plain">
            {{ row.highest_rank }}
          </el-tag>
          <span v-else class="no-rank">未记录</span>
        </template>
      </el-table-column>
      <el-table-column label="赛季 Rating" min-width="140">
        <template #default="{ row }">
          <el-input-number
            v-if="row.status === 'pending'"
            v-model="ratingDraft[row.id]"
            :min="0"
            :max="10"
            :precision="2"
            :step="0.1"
            size="small"
            controls-position="right"
            placeholder="赛季 Rating"
            style="width: 120px"
          />
          <el-tag v-else-if="(row.season_rating ?? row.highest_rating) != null" size="small" type="warning" effect="plain">
            {{ row.season_rating ?? row.highest_rating }}
          </el-tag>
          <span v-else class="no-rank">未记录</span>
        </template>
      </el-table-column>
      <el-table-column label="状态" width="90">
        <template #default="{ row }">
          <el-tag
            :type="row.status === 'approved' ? 'success' : row.status === 'rejected' ? 'danger' : 'warning'"
          >
            {{ row.status === 'approved' ? '已通过' : row.status === 'rejected' ? '已拒绝' : '待审核' }}
          </el-tag>
        </template>
      </el-table-column>
      <el-table-column label="提交时间" min-width="140">
        <template #default="{ row }">{{ formatDateTime(row.created_at) }}</template>
      </el-table-column>
      <el-table-column label="操作" width="200">
        <template #default="{ row }">
          <el-button size="small" @click="openEdit(row)">编辑</el-button>
          <template v-if="row.status === 'pending'">
            <el-button size="small" type="success" @click="decide(row, 'approved')">通过</el-button>
            <el-button size="small" type="danger" @click="decide(row, 'rejected')">拒绝</el-button>
          </template>
          <span v-else class="done-text">已处理</span>
        </template>
      </el-table-column>
    </el-table>

    <!-- 手动修改 Steam64 位 ID -->
    <el-dialog v-model="steamEditVisible" title="手动修改 Steam64 位 ID" width="420px">
      <el-form label-width="100px">
        <el-form-item label="Steam64 ID">
          <el-input v-model="steamEditValue" maxlength="17" placeholder="17 位数字，如 76561198000000000" />
          <div class="form-tip">Steam 个人资料页 URL 中 /profiles/ 后面的 17 位数字；留空则清除</div>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="steamEditVisible = false">取消</el-button>
        <el-button type="primary" @click="saveSteamEdit">保存</el-button>
      </template>
    </el-dialog>

    <!-- 编辑选手申请资料 -->
    <el-dialog v-model="editVisible" title="编辑选手资料" width="520px">
      <el-form label-width="110px">
        <el-form-item label="选手姓名">
          <el-input v-model="editForm.display_name" maxlength="30" placeholder="选手真实姓名" />
        </el-form-item>
        <el-form-item label="完美 ID">
          <el-input v-model="editForm.pw_username" maxlength="30" placeholder="完美对战平台用户名" />
        </el-form-item>
        <el-form-item label="Steam64 ID">
          <el-input v-model="editForm.steam_id" maxlength="17" placeholder="17 位数字，如 76561198000000000" />
          <div class="form-tip">Steam 个人资料页 URL 中 /profiles/ 后面的 17 位数字；留空可清除</div>
        </el-form-item>
        <el-form-item label="近3赛季最高段位">
          <el-select v-model="editForm.highest_rank" placeholder="选择段位" clearable style="width: 100%">
            <el-option v-for="r in CS2_RANKS" :key="r" :label="r" :value="r" />
          </el-select>
        </el-form-item>
        <el-form-item label="赛季 Rating">
          <el-input-number
            v-model="editForm.season_rating"
            :min="0"
            :max="10"
            :precision="2"
            :step="0.1"
            controls-position="right"
            placeholder="赛季 Rating"
            style="width: 100%"
          />
          <div class="form-tip">修改后会自动按该赛季战绩重算华为分</div>
        </el-form-item>
        <el-form-item label="在职状态">
          <el-radio-group v-model="editForm.employment_status">
            <el-radio value="employed">在职</el-radio>
            <el-radio value="unemployed">离职</el-radio>
          </el-radio-group>
        </el-form-item>
        <template v-if="editForm.employment_status === 'employed'">
          <el-form-item label="驻地">
            <el-input v-model="editForm.location" maxlength="50" placeholder="驻地（在职时必填）" />
          </el-form-item>
          <el-form-item label="工号">
            <el-input v-model="editForm.employee_no" maxlength="30" placeholder="工号（在职时必填）" />
          </el-form-item>
        </template>
      </el-form>
      <template #footer>
        <el-button @click="editVisible = false">取消</el-button>
        <el-button type="primary" :loading="editSaving" @click="saveEdit">保存</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.filters-bar {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-bottom: 16px;
  flex-wrap: wrap;
}

.event-filter {
  width: 220px;
  flex-shrink: 0;
}

.done-text {
  color: #c0c4cc;
}

.pw-name {
  font-weight: 700;
  color: var(--cs2-accent);
}

.emp-sub {
  font-size: 12px;
  color: var(--cs2-text-muted);
  line-height: 1.5;
}

.shots {
  display: flex;
  gap: 8px;
  flex-wrap: wrap;
}

.shot {
  width: 56px;
  height: 56px;
  border-radius: 4px;
  border: 1px solid var(--cs2-border);
  cursor: zoom-in;
}

.no-shot {
  color: var(--cs2-text-muted);
  font-size: 12px;
}

.no-rank {
  color: var(--cs2-text-muted);
  font-size: 12px;
}
</style>
