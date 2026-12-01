<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import type { EventItem, PlayerApplication } from '@/api/types'
import { listEvents } from '@/api/event'
import { listPlayerApplications } from '@/api/admin'

const applications = ref<PlayerApplication[]>([])
const events = ref<EventItem[]>([])
const loading = ref(false)
const currentEvent = ref('') // 赛事筛选：'' = 全部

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
    </el-table>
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
</style>
