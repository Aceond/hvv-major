<script setup lang="ts">
import { computed, onMounted, reactive, ref, watch } from 'vue'
import { ElMessage } from 'element-plus'
import type { EventItem, PlayerApplication } from '@/api/types'
import { listEvents } from '@/api/event'
import { listPlayerApplications, updateHuaweiScore } from '@/api/admin'
import { calcHuaweiScore } from '@/api/registration'

const applications = ref<PlayerApplication[]>([])
const events = ref<EventItem[]>([])
const loading = ref(false)
const currentEvent = ref('') // 赛事筛选：'' = 全部

const editVisible = ref(false)
const editSaving = ref(false)
const editTarget = ref<PlayerApplication | null>(null)
const autoCalc = ref(true)
const editForm = reactive({
  ladder_score: null as number | null,
  season_rating: null as number | null,
  season_we: null as number | null,
  season_adr: null as number | null,
  season_matches: null as number | null,
  season_winrate: null as number | null,
  huawei_score: null as number | null,
})

/** 按当前表单数据实时预览公式结果（场次为 0 时不计算） */
const calcPreview = computed(() => {
  const l = editForm.ladder_score
  const r = editForm.season_rating
  const m = editForm.season_matches
  if (l == null || r == null || !m || m <= 0) return null
  return calcHuaweiScore({
    ladderScore: l,
    rating: r,
    we: editForm.season_we ?? 0,
    adr: editForm.season_adr ?? 0,
    matches: m,
    winrate: editForm.season_winrate ?? 0,
  })
})

watch(
  () => [editForm.ladder_score, editForm.season_rating, editForm.season_we, editForm.season_adr, editForm.season_matches],
  () => {
    if (autoCalc.value && calcPreview.value != null) editForm.huawei_score = calcPreview.value
  },
)

function openEdit(row: PlayerApplication) {
  editTarget.value = row
  autoCalc.value = true
  editForm.ladder_score = row.ladder_score ?? null
  editForm.season_rating = row.season_rating ?? null
  editForm.season_we = row.season_we ?? null
  editForm.season_adr = row.season_adr ?? null
  editForm.season_matches = row.season_matches ?? null
  editForm.season_winrate = row.season_winrate ?? null
  editForm.huawei_score = row.huawei_score ?? calcPreview.value ?? null
  editVisible.value = true
}

async function saveEdit() {
  const row = editTarget.value
  if (!row) return
  const hasStats =
    editForm.ladder_score != null || editForm.season_rating != null || editForm.season_we != null ||
    editForm.season_adr != null || editForm.season_matches != null || editForm.season_winrate != null
  if (hasStats && (editForm.season_matches == null || editForm.season_matches <= 0)) {
    ElMessage.warning('场次必须大于 0，否则无法计算华为分')
    return
  }
  if (hasStats && (editForm.season_rating == null || editForm.season_rating < 0)) {
    ElMessage.warning('赛季 Rating 不能为空或负数')
    return
  }
  if (editForm.huawei_score == null) {
    ElMessage.warning('请填写修正后的华为分')
    return
  }
  const patch = {
    ladder_score: editForm.ladder_score,
    season_rating: editForm.season_rating,
    season_we: editForm.season_we,
    season_adr: editForm.season_adr,
    season_matches: editForm.season_matches,
    season_winrate: editForm.season_winrate,
    huawei_score: editForm.huawei_score,
  }
  editSaving.value = true
  try {
    await updateHuaweiScore(row.id, patch)
    Object.assign(row, patch)
    editVisible.value = false
    ElMessage.success('华为分已修正')
  } catch (e) {
    ElMessage.error((e as Error).message || '保存失败')
  } finally {
    editSaving.value = false
  }
}

/** 排行榜：仅已通过审核、且已算出华为分的选手，按华为分降序 */
const ranking = computed(() =>
  applications.value
    .filter((a) => a.status === 'approved' && a.huawei_score != null)
    .sort((a, b) => (b.huawei_score ?? 0) - (a.huawei_score ?? 0)),
)

function eventName(eventId: string | null) {
  return events.value.find((e) => e.id === eventId)?.name ?? '-'
}

async function load() {
  loading.value = true
  try {
    applications.value = await listPlayerApplications(currentEvent.value || undefined)
    events.value = await listEvents()
  } finally {
    loading.value = false
  }
}

onMounted(load)
</script>

<template>
  <div>
    <h2>华为分排行榜</h2>

    <div class="filters-bar">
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
      <span class="rank-tip">共 {{ ranking.length }} 名选手</span>
    </div>

    <el-table v-loading="loading" :data="ranking" stripe empty-text="暂无已通过审核的选手">
      <el-table-column label="排名" width="80" align="center">
        <template #default="{ $index }">
          <span :class="['rank-badge', { top1: $index === 0, top2: $index === 1, top3: $index === 2 }]">
            {{ $index + 1 }}
          </span>
        </template>
      </el-table-column>
      <el-table-column prop="display_name" label="选手姓名" min-width="110">
        <template #default="{ row }">
          <span class="pw-name">{{ row.display_name || '-' }}</span>
        </template>
      </el-table-column>
      <el-table-column prop="pw_username" label="完美 ID" min-width="130">
        <template #default="{ row }">{{ row.pw_username }}</template>
      </el-table-column>
      <el-table-column label="赛事" min-width="130">
        <template #default="{ row }">
          <el-tag size="small" effect="plain">{{ eventName(row.event_id) }}</el-tag>
        </template>
      </el-table-column>
      <el-table-column label="天梯分" width="90" align="center">
        <template #default="{ row }">{{ row.ladder_score ?? '-' }}</template>
      </el-table-column>
      <el-table-column label="Rating" width="90" align="center">
        <template #default="{ row }">{{ row.season_rating ?? row.highest_rating ?? '-' }}</template>
      </el-table-column>
      <el-table-column label="WE" width="80" align="center">
        <template #default="{ row }">{{ row.season_we ?? '-' }}</template>
      </el-table-column>
      <el-table-column label="ADR" width="80" align="center">
        <template #default="{ row }">{{ row.season_adr ?? '-' }}</template>
      </el-table-column>
      <el-table-column label="场次" width="80" align="center">
        <template #default="{ row }">{{ row.season_matches ?? '-' }}</template>
      </el-table-column>
      <el-table-column label="胜率" width="90" align="center">
        <template #default="{ row }">{{ row.season_winrate != null ? `${row.season_winrate}%` : '-' }}</template>
      </el-table-column>
      <el-table-column label="华为分" width="120" align="center">
        <template #default="{ row }">
          <span class="huawei">{{ row.huawei_score }}</span>
        </template>
      </el-table-column>
      <el-table-column label="操作" width="90" align="center" fixed="right">
        <template #default="{ row }">
          <el-button size="small" type="warning" plain @click="openEdit(row)">修正</el-button>
        </template>
      </el-table-column>
    </el-table>

    <!-- 管理员修正赛季数据与华为分 -->
    <el-dialog v-model="editVisible" title="修正赛季数据与华为分" width="560px">
      <div v-if="editTarget" class="edit-head">
        <b>{{ editTarget.display_name || '-' }}</b>
        <span>· {{ editTarget.pw_username }} · {{ eventName(editTarget.event_id) }}</span>
      </div>
      <el-form label-width="110px">
        <el-form-item label="天梯分">
          <el-input-number v-model="editForm.ladder_score" :min="0" :max="100000" :precision="2" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="赛季 Rating">
          <el-input-number v-model="editForm.season_rating" :min="0" :max="10" :precision="2" :step="0.1" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="WE">
          <el-input-number v-model="editForm.season_we" :min="-100" :max="100" :precision="2" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="ADR">
          <el-input-number v-model="editForm.season_adr" :min="0" :max="300" :precision="2" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="场次">
          <el-input-number v-model="editForm.season_matches" :min="1" :precision="0" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="胜率 (%)">
          <el-input-number v-model="editForm.season_winrate" :min="0" :max="100" :precision="2" controls-position="right" style="width: 100%" />
        </el-form-item>
        <el-form-item label="公式预览">
          <div class="preview-line">
            <b>{{ calcPreview ?? '—' }}</b>
            <el-button v-if="!autoCalc && calcPreview != null" size="small" link type="primary" @click="editForm.huawei_score = calcPreview; autoCalc = true">
              使用公式值
            </el-button>
          </div>
        </el-form-item>
        <el-form-item label="修正后华为分">
          <el-input-number v-model="editForm.huawei_score" :min="0" :precision="2" controls-position="right" style="width: 100%" @input="autoCalc = false" />
          <div class="form-tip">默认随上方数据自动重算；如需覆盖，直接改这个值即可</div>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="editVisible = false">取消</el-button>
        <el-button type="primary" :loading="editSaving" @click="saveEdit">保存修正</el-button>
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

.rank-tip {
  color: var(--cs2-text-muted);
  font-size: 13px;
}

.rank-badge {
  display: inline-block;
  min-width: 26px;
  height: 26px;
  line-height: 26px;
  border-radius: 6px;
  font-weight: 700;
  color: var(--cs2-text);
  background: var(--cs2-panel-2);
}

.rank-badge.top1 {
  background: #f7ba2a;
  color: #fff;
}

.rank-badge.top2 {
  background: #c0c4cc;
  color: #fff;
}

.rank-badge.top3 {
  background: #cd7f32;
  color: #fff;
}

.pw-name {
  font-weight: 700;
  color: var(--cs2-accent);
}

.huawei {
  font-weight: 800;
  font-size: 15px;
  color: var(--cs2-accent);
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

.preview-line {
  display: flex;
  align-items: center;
  gap: 12px;
}

.preview-line b {
  font-size: 20px;
  color: var(--cs2-accent);
}

.form-tip {
  margin-top: 4px;
  font-size: 12px;
  color: var(--cs2-text-muted);
  line-height: 1.5;
}
</style>
