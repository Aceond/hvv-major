<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { listMatches, listStages, listTeams } from '@/api/admin'
import { listEvents } from '@/api/event'
import { listPlayerApplications } from '@/api/registration'
import type { EventItem, Match, PlayerApplication, Stage, Team } from '@/api/types'

const events = ref<EventItem[]>([])
const teams = ref<Team[]>([])
const matches = ref<Match[]>([])
const stages = ref<Stage[]>([])
const apps = ref<PlayerApplication[]>([])
const loading = ref(false)

// 空字符串 = 全部赛事汇总
const selectedEventId = ref('')

/**
 * 单个赛季的统计。
 * matches 没有 event_id，只能通过 stage_id 归到赛事下面的阶段再归属赛季。
 */
function statsOf(eventId: string) {
  const evStages = stages.value.filter((s) => s.event_id === eventId)
  const stageIds = new Set(evStages.map((s) => s.id))
  const evMatches = matches.value.filter((m) => stageIds.has(m.stage_id))
  const evTeams = teams.value.filter((t) => t.event_id === eventId)
  const evApps = apps.value.filter((a) => a.event_id === eventId)
  return {
    teams: evTeams.filter((t) => t.status !== 'rejected').length,
    pending: evTeams.filter((t) => t.status === 'pending').length,
    completed: evMatches.filter((m) => m.status === 'completed').length,
    stages: evStages.length,
    apps: evApps.length,
    pendingApps: evApps.filter((a) => a.status === 'pending').length,
  }
}

/** 各赛季概览（一个赛季一行） */
const seasonRows = computed(() =>
  events.value.map((e) => ({ event: e, ...statsOf(e.id) })),
)

/** 顶部卡片数据：选中赛季则只看该赛季，否则全站汇总 */
const stats = computed(() => {
  if (selectedEventId.value) return statsOf(selectedEventId.value)
  return {
    teams: teams.value.filter((t) => t.status !== 'rejected').length,
    pending: teams.value.filter((t) => t.status === 'pending').length,
    completed: matches.value.filter((m) => m.status === 'completed').length,
    stages: stages.value.length,
    apps: apps.value.length,
    pendingApps: apps.value.filter((a) => a.status === 'pending').length,
  }
})

const currentEvent = computed(
  () => events.value.find((e) => e.id === selectedEventId.value) ?? null,
)

const scopeLabel = computed(() => currentEvent.value?.name ?? '全部赛事')

onMounted(async () => {
  loading.value = true
  try {
    const [ev, t, m, s, a] = await Promise.all([
      listEvents(),
      listTeams(),
      listMatches(),
      listStages(),
      listPlayerApplications(),
    ])
    events.value = ev
    teams.value = t
    matches.value = m
    stages.value = s
    apps.value = a
  } finally {
    loading.value = false
  }
})
</script>

<template>
  <div v-loading="loading">
    <div class="head">
      <h2>仪表盘</h2>
      <div class="scope-picker">
        <span class="scope-label">统计范围</span>
        <el-select v-model="selectedEventId" placeholder="全部赛事" style="width: 220px">
          <el-option label="全部赛事（汇总）" value="" />
          <el-option v-for="e in events" :key="e.id" :label="e.name" :value="e.id" />
        </el-select>
      </div>
    </div>

    <el-row :gutter="16">
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">战队总数</p>
          <p class="stat-value">{{ stats.teams }}</p>
        </el-card>
      </el-col>
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">待审核战队</p>
          <p class="stat-value warning">{{ stats.pending }}</p>
        </el-card>
      </el-col>
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">已完成场次</p>
          <p class="stat-value">{{ stats.completed }}</p>
        </el-card>
      </el-col>
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">赛事阶段</p>
          <p class="stat-value success">{{ stats.stages }}</p>
        </el-card>
      </el-col>
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">选手报名</p>
          <p class="stat-value">{{ stats.apps }}</p>
        </el-card>
      </el-col>
      <el-col :xs="12" :sm="8" :md="4">
        <el-card class="stat-card">
          <p class="stat-label">待审报名</p>
          <p class="stat-value warning">{{ stats.pendingApps }}</p>
        </el-card>
      </el-col>
    </el-row>

    <el-card class="table-card">
      <template #header>
        <div class="card-head">
          <span class="card-title">各赛季概览</span>
          <span class="card-sub">当前范围：{{ scopeLabel }}</span>
        </div>
      </template>
      <el-table :data="seasonRows" stripe empty-text="暂无赛事">
        <el-table-column label="赛季" min-width="170">
          <template #default="{ row }">
            <span class="season-name">{{ row.event.name }}</span>
            <el-tag size="small" effect="plain" class="event-status">{{ row.event.status }}</el-tag>
          </template>
        </el-table-column>
        <el-table-column prop="teams" label="战队" width="80" align="right" />
        <el-table-column label="待审战队" width="100" align="right">
          <template #default="{ row }">
            <span :class="{ 'warn-text': row.pending > 0 }">{{ row.pending }}</span>
          </template>
        </el-table-column>
        <el-table-column prop="stages" label="阶段" width="80" align="right" />
        <el-table-column prop="completed" label="已完成场次" width="110" align="right" />
        <el-table-column prop="apps" label="报名" width="80" align="right" />
        <el-table-column label="待审报名" width="100" align="right">
          <template #default="{ row }">
            <span :class="{ 'warn-text': row.pendingApps > 0 }">{{ row.pendingApps }}</span>
          </template>
        </el-table-column>
      </el-table>
    </el-card>

    <el-alert
      type="info"
      :closable="false"
      title="数据接入说明"
      description="比赛结果与队伍/个人数据均由管理员在后台手动录入（赛程管理 → 录入比分；数据录入 → 维护统计）。上方统计随「统计范围」切换，表格按赛季分行对比。"
      class="tip"
    />
  </div>
</template>

<style scoped>
.head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  flex-wrap: wrap;
  margin-bottom: 4px;
}

.head h2 {
  margin: 0;
}

.scope-picker {
  display: flex;
  align-items: center;
  gap: 8px;
}

.scope-label {
  font-size: 13px;
  color: var(--cs2-text-muted);
}

.stat-card {
  text-align: center;
  margin-bottom: 16px;
}

.stat-label {
  color: var(--cs2-text-muted);
  margin: 0 0 8px;
  font-size: 13px;
}

.stat-value {
  font-size: 28px;
  font-weight: 700;
  margin: 0;
  color: var(--cs2-accent);
}

.warning {
  color: #e6a23c;
}

.success {
  color: #67c23a;
}

.table-card {
  margin-bottom: 16px;
}

.card-head {
  display: flex;
  align-items: baseline;
  gap: 10px;
  flex-wrap: wrap;
}

.card-title {
  font-weight: 700;
  letter-spacing: 1px;
}

.card-sub {
  font-size: 12px;
  color: var(--cs2-text-muted);
}

.season-name {
  font-weight: 600;
  color: var(--cs2-text);
}

.event-status {
  margin-left: 8px;
}

.warn-text {
  color: #e6a23c;
  font-weight: 700;
}

.tip {
  margin-top: 4px;
}
</style>
