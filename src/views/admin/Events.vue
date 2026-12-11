<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import type { EventItem, EventStatus } from '@/api/types'
import { EVENT_STATUS_LABEL } from '@/api/types'
import { createEvent, deleteEvent, listEvents, resolveEventChampions, updateEvent } from '@/api/event'

const rows = ref<EventItem[]>([])
const loading = ref(false)

const dialogVisible = ref(false)
const saving = ref(false)
const editingId = ref<string | null>(null)
/** 编辑前该赛事的旧状态（用于判断是否「刚变为 ended」以触发冠军自动判定） */
const oldStatus = ref<EventStatus | null>(null)

const form = reactive({
  name: '',
  edition: null as number | null,
  status: 'signup' as EventStatus,
  signup_start: '',
  signup_end: '',
  start_at: '',
  end_at: '',
  description: '',
  team_mode: 'draft' as 'draft' | 'open',
  bench_limit: 3,
})

function statusType(s: EventStatus) {
  return s === 'signup' ? 'success' : s === 'running' ? 'warning' : 'info'
}

async function load() {
  loading.value = true
  try {
    rows.value = await listEvents()
  } finally {
    loading.value = false
  }
}

function resetForm() {
  Object.assign(form, {
    name: '',
    edition: null,
    status: 'signup',
    signup_start: '',
    signup_end: '',
    start_at: '',
    end_at: '',
    description: '',
    team_mode: 'draft',
    bench_limit: 3,
  })
}

function openCreate() {
  editingId.value = null
  resetForm()
  dialogVisible.value = true
}

function openEdit(e: EventItem) {
  editingId.value = e.id
  oldStatus.value = e.status
  Object.assign(form, {
    name: e.name,
    edition: e.edition,
    status: e.status,
    signup_start: e.signup_start ?? '',
    signup_end: e.signup_end ?? '',
    start_at: e.start_at ?? '',
    end_at: e.end_at ?? '',
    description: e.description ?? '',
    team_mode: e.team_mode === 'open' ? 'open' : 'draft',
    bench_limit: typeof e.bench_limit === 'number' ? e.bench_limit : 3,
  })
  dialogVisible.value = true
}

async function save() {
  if (!form.name) {
    ElMessage.warning('请填写赛事名称')
    return
  }
  saving.value = true
  try {
    const payload = {
      name: form.name,
      edition: form.edition,
      status: form.status,
      signup_start: form.signup_start || null,
      signup_end: form.signup_end || null,
      start_at: form.start_at || null,
      end_at: form.end_at || null,
      description: form.description || null,
      team_mode: form.team_mode,
      bench_limit: Math.max(0, Math.min(20, Math.trunc(form.bench_limit ?? 0))),
    }
    if (editingId.value) {
      await updateEvent(editingId.value, payload)
      ElMessage.success('赛事已更新')
      // 联动：赛事从非「已结束」变为「已结束」时，自动按各组总决赛胜者判定冠军，
      // 使首页「冠军展播」无需再去「往届冠军」页手动点一次。
      const becameEnded = oldStatus.value !== 'ended' && form.status === 'ended'
      if (becameEnded) {
        try {
          const n = await resolveEventChampions(editingId.value)
          if (n > 0) ElMessage.success(`已自动判定 ${n} 个组别的冠军`)
        } catch (e: any) {
          ElMessage.warning(e?.message || '冠军自动判定未完成，可在「往届冠军」页手动判定')
        }
      }
    } else {
      const created = await createEvent(payload)
      if (!created) {
        ElMessage.error('发布失败')
        return
      }
      ElMessage.success(`已发布赛事「${created.name}」`)
    }
    dialogVisible.value = false
    await load()
  } finally {
    saving.value = false
  }
}

/** 删除赛事：级联清理该赛事报名/战队/赛程/冠军记录 */
async function removeEvent(row: EventItem) {
  try {
    await ElMessageBox.confirm(
      `确认删除赛事「${row.name}」？将同时删除该赛事的报名、战队、赛程与冠军记录，且不可恢复。`,
      '删除赛事',
      { type: 'warning', confirmButtonText: '确认删除', cancelButtonText: '取消' },
    )
  } catch {
    return
  }
  try {
    await deleteEvent(row.id)
    ElMessage.success('赛事已删除')
    await load()
  } catch (e: any) {
    ElMessage.error(e?.message || '删除失败')
  }
}

onMounted(load)
</script>

<template>
  <div>
    <div class="head">
      <h2>赛事管理</h2>
      <el-button type="primary" @click="openCreate">发布赛事</el-button>
    </div>

    <el-alert
      type="info"
      :closable="false"
      class="tip"
      title="系列赛事"
      description="HVV Major 一届一届持续举办（当前第十一届）。发布新赛事后，选手在「个人注册」中按赛事报名，报名中的赛事会展示在前台「赛事」入口。往届冠军在左侧「往届冠军」入口按组别录入。"
    />

    <el-table v-loading="loading" :data="rows" stripe empty-text="暂无赛事">
      <el-table-column label="赛事" min-width="180">
        <template #default="{ row }">
          <span class="ev-name">{{ row.name }}</span>
          <el-tag v-if="row.edition" size="small" effect="plain">第 {{ row.edition }} 届</el-tag>
        </template>
      </el-table-column>
      <el-table-column label="状态" width="110">
        <template #default="{ row }">
          <el-tag :type="statusType(row.status)" effect="plain">
            {{ EVENT_STATUS_LABEL[row.status as EventStatus] }}
          </el-tag>
        </template>
      </el-table-column>
      <el-table-column label="队伍制度" width="150">
        <template #default="{ row }">
          <el-tag :type="row.team_mode === 'open' ? 'warning' : 'primary'" effect="plain">
            {{ row.team_mode === 'open' ? '自建队报名' : '选马制' }}
          </el-tag>
          <span v-if="row.team_mode !== 'open'" class="bench-hint">替补 {{ row.bench_limit ?? 3 }} 人</span>
        </template>
      </el-table-column>
      <el-table-column label="报名时间" min-width="170">
        <template #default="{ row }">
          {{ row.signup_start ? row.signup_start.slice(0, 10) : '-' }}
          ~ {{ row.signup_end ? row.signup_end.slice(0, 10) : '-' }}
        </template>
      </el-table-column>
      <el-table-column label="比赛时间" min-width="170">
        <template #default="{ row }">
          {{ row.start_at ? row.start_at.slice(0, 10) : '-' }}
          {{ row.end_at ? `~ ${row.end_at.slice(0, 10)}` : '' }}
        </template>
      </el-table-column>
      <el-table-column prop="description" label="简介" min-width="220" show-overflow-tooltip />
      <el-table-column label="操作" width="140">
        <template #default="{ row }">
          <el-button link type="primary" @click="openEdit(row)">编辑</el-button>
          <el-button link type="danger" @click="removeEvent(row)">删除</el-button>
        </template>
      </el-table-column>
    </el-table>

    <!-- 发布/编辑赛事对话框 -->
    <el-dialog
      v-model="dialogVisible"
      :title="editingId ? '编辑赛事' : '发布赛事'"
      width="560px"
    >
      <el-form :model="form" label-width="100px">
        <el-form-item label="赛事名称">
          <el-input v-model="form.name" placeholder="如 HVV MAJOR 12" />
        </el-form-item>
        <el-form-item label="届数">
          <el-input-number v-model="form.edition" :min="1" placeholder="如 12" style="width: 160px" />
          <span class="hint">第几届，用于排序与展示</span>
        </el-form-item>
        <el-form-item label="状态">
          <el-select v-model="form.status" style="width: 160px">
            <el-option label="报名中" value="signup" />
            <el-option label="进行中" value="running" />
            <el-option label="已结束" value="ended" />
          </el-select>
          <span class="hint">「报名中」的赛事才会出现在个人注册的选择列表中</span>
        </el-form-item>
        <el-form-item label="报名时间">
          <div class="range">
            <el-date-picker
              v-model="form.signup_start"
              type="datetime"
              format="YYYY-MM-DD HH:mm"
              value-format="YYYY-MM-DD HH:mm"
              placeholder="报名开始"
            />
            <span>~</span>
            <el-date-picker
              v-model="form.signup_end"
              type="datetime"
              format="YYYY-MM-DD HH:mm"
              value-format="YYYY-MM-DD HH:mm"
              placeholder="报名截止"
            />
          </div>
        </el-form-item>
        <el-form-item label="比赛时间">
          <div class="range">
            <el-date-picker
              v-model="form.start_at"
              type="datetime"
              format="YYYY-MM-DD HH:mm"
              value-format="YYYY-MM-DD HH:mm"
              placeholder="开赛"
            />
            <span>~</span>
            <el-date-picker
              v-model="form.end_at"
              type="datetime"
              format="YYYY-MM-DD HH:mm"
              value-format="YYYY-MM-DD HH:mm"
              placeholder="结束"
            />
          </div>
        </el-form-item>
        <el-form-item label="赛事简介">
          <el-input v-model="form.description" type="textarea" :rows="3" placeholder="赛事说明" />
        </el-form-item>
        <el-form-item label="队伍制度">
          <el-radio-group v-model="form.team_mode">
            <el-radio value="draft">选马制</el-radio>
            <el-radio value="open">自建队报名</el-radio>
          </el-radio-group>
          <span class="hint">
            选马制：管理员分组分档、指定队长建队，队长在前台选人；选手不能自己建队。<br />
            自建队报名：选手自己填队名报名，管理员在「战队报名审核」里配人。
          </span>
        </el-form-item>
        <el-form-item v-if="form.team_mode === 'draft'" label="替补上限">
          <el-input-number v-model="form.bench_limit" :min="0" :max="20" style="width: 160px" />
          <span class="hint">每支队伍最多可选几名替补（0 = 不允许选替补）。首发固定 5 人（1-5 档各一人）。</span>
        </el-form-item>
      </el-form>
      <template #footer>
        <el-button @click="dialogVisible = false">取消</el-button>
        <el-button type="primary" :loading="saving" @click="save">保存</el-button>
      </template>
    </el-dialog>
  </div>
</template>

<style scoped>
.head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  margin-bottom: 16px;
}

.head h2 {
  margin: 0;
}

.tip {
  margin-bottom: 16px;
}

.ev-name {
  font-weight: 700;
  color: var(--cs2-accent);
  margin-right: 8px;
}

.range {
  display: flex;
  align-items: center;
  gap: 8px;
  width: 100%;
}

.hint {
  display: block;
  font-size: 12px;
  color: var(--cs2-text-muted);
  line-height: 1.6;
  margin-left: 8px;
}

.bench-hint {
  margin-left: 6px;
  font-size: 12px;
  color: var(--cs2-text-muted);
}
</style>
