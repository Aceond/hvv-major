<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { CircleCheck, CircleClose, InfoFilled, Delete } from '@element-plus/icons-vue'
import {
  listNotifications,
  markNotificationRead,
  markAllNotificationsRead,
  type NotificationItem,
  type NotificationType,
} from '@/api/notifications'
import { formatDateTime } from '@/utils/format'

const router = useRouter()
const items = ref<NotificationItem[]>([])
const loading = ref(false)
const filter = ref<'all' | 'unread'>('all')

const unreadCount = computed(() => items.value.filter((n) => !n.is_read).length)
const visibleItems = computed(() =>
  filter.value === 'all' ? items.value : items.value.filter((n) => !n.is_read),
)

function iconOf(type: NotificationType) {
  return type === 'application_approved' ? CircleCheck : type === 'application_rejected' ? CircleClose : InfoFilled
}

function toneOf(type: NotificationType) {
  return type === 'application_approved' ? 'success' : type === 'application_rejected' ? 'danger' : 'info'
}

async function load() {
  loading.value = true
  try {
    items.value = await listNotifications()
  } catch (e: any) {
    ElMessage.error(e?.message || '消息加载失败')
  } finally {
    loading.value = false
  }
}

/** 点击消息：标记已读；被拒消息提供「重新填写报名」，通过消息跳个人中心 */
async function open(n: NotificationItem) {
  if (!n.is_read) {
    try {
      await markNotificationRead(n.id)
      n.is_read = true
    } catch {
      // 已读标记失败不影响跳转
    }
  }
  if (n.type === 'application_approved') router.push({ name: 'profile' })
  else if (n.type === 'application_rejected') {
    router.push({ name: 'player-register', query: n.event_id ? { event: n.event_id } : {} })
  }
}

async function readAll() {
  try {
    await markAllNotificationsRead()
    items.value.forEach((n) => { n.is_read = true })
    ElMessage.success('已全部标记为已读')
  } catch (e: any) {
    ElMessage.error(e?.message || '操作失败')
  }
}

onMounted(load)
</script>

<template>
  <div class="page-container notifications-page">
    <div class="page-head">
      <div>
        <h2 class="title">消息中心</h2>
        <p class="sub">审核结果会在这里通知你，未读消息 {{ unreadCount }} 条</p>
      </div>
      <el-button v-if="unreadCount" text :icon="Delete" @click="readAll">全部标为已读</el-button>
    </div>

    <div class="toolbar">
      <el-radio-group v-model="filter">
        <el-radio-button value="all">全部消息</el-radio-button>
        <el-radio-button value="unread">未读（{{ unreadCount }}）</el-radio-button>
      </el-radio-group>
    </div>

    <div v-loading="loading" class="list">
      <template v-if="visibleItems.length">
        <div
          v-for="n in visibleItems"
          :key="n.id"
          class="msg-card"
          :class="{ unread: !n.is_read }"
          @click="open(n)"
        >
          <div class="msg-icon" :class="`tone-${toneOf(n.type)}`">
            <el-icon :size="22"><component :is="iconOf(n.type)" /></el-icon>
          </div>
          <div class="msg-body">
            <div class="msg-top">
              <span class="msg-title">{{ n.title }}</span>
              <span v-if="!n.is_read" class="unread-dot" />
            </div>
            <p class="msg-text">{{ n.body }}</p>
            <div class="msg-foot">
              <span class="msg-time">{{ formatDateTime(n.created_at) }}</span>
              <span v-if="n.type === 'application_rejected'" class="msg-action">重新填写报名 →</span>
              <span v-else-if="n.type === 'application_approved'" class="msg-action">查看个人中心 →</span>
            </div>
          </div>
        </div>
      </template>
      <el-empty v-else description="暂无消息" :image-size="90" />
    </div>
  </div>
</template>

<style scoped>
.notifications-page {
  max-width: 860px;
  margin: 0 auto;
}

.page-head {
  display: flex;
  align-items: flex-start;
  justify-content: space-between;
  gap: 16px;
}

.title {
  margin: 0 0 6px;
  font-size: 24px;
  letter-spacing: 0.06em;
}

.sub {
  margin: 0;
  color: var(--ui-text-muted);
  font-size: 13px;
}

.toolbar {
  margin: 18px 0 16px;
}

.list {
  min-height: 180px;
  display: flex;
  flex-direction: column;
  gap: 12px;
}

.msg-card {
  display: flex;
  gap: 14px;
  align-items: flex-start;
  padding: 16px 18px;
  border: 1px solid var(--ui-border);
  background: var(--ui-surface);
  cursor: pointer;
  transition: border-color 0.18s, transform 0.18s;
}

.msg-card:hover {
  border-color: var(--ui-primary);
  transform: translateY(-1px);
}

.msg-card.unread {
  border-left: 3px solid var(--ui-primary);
  background: var(--ui-surface-2);
}

.msg-icon {
  flex: 0 0 auto;
  width: 40px;
  height: 40px;
  display: flex;
  align-items: center;
  justify-content: center;
  border-radius: 10px;
}

.tone-success {
  color: #2fa36b;
  background: rgba(47, 163, 107, 0.12);
}

.tone-danger {
  color: #e05252;
  background: rgba(224, 82, 82, 0.12);
}

.tone-info {
  color: var(--ui-primary);
  background: var(--ui-primary-soft);
}

.msg-body {
  flex: 1;
  min-width: 0;
}

.msg-top {
  display: flex;
  align-items: center;
  gap: 8px;
}

.msg-title {
  font-size: 15px;
  font-weight: 700;
  color: var(--ui-text);
}

.unread-dot {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--ui-primary);
}

.msg-text {
  margin: 6px 0 10px;
  font-size: 13px;
  line-height: 1.7;
  color: var(--ui-text-soft);
}

.msg-foot {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  font-size: 12px;
}

.msg-time {
  color: var(--ui-text-muted);
}

.msg-action {
  color: var(--ui-primary);
  font-weight: 700;
}

@media (max-width: 768px) {
  .msg-card {
    padding: 14px;
  }
}
</style>
