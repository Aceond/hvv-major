<script setup lang="ts">
import { computed } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { useAuthStore } from '@/stores/auth'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()

const groups = [
  {
    label: '工作台',
    items: [{ label: '仪表盘', to: '/admin' }],
  },
  {
    label: '赛事运营',
    items: [
      { label: '赛事管理', to: '/admin/events' },
      { label: '往届冠军', to: '/admin/champions' },
      { label: '赛程管理', to: '/admin/matches' },
      { label: '数据录入', to: '/admin/stats' },
    ],
  },
  {
    label: '审核与成员',
    items: [
      { label: '账号审核', to: '/admin/accounts' },
      { label: '选手审核', to: '/admin/players' },
      { label: '选马分组', to: '/admin/draft' },
      { label: '战队审核', to: '/admin/teams' },
    ],
  },
  {
    label: '数据与设置',
    items: [
      { label: '华为分排行', to: '/admin/huawei-ranking' },
      { label: '竞猜管理', to: '/admin/bets' },
      { label: '站点设置', to: '/admin/settings' },
    ],
  },
]

const currentTitle = computed(() => {
  for (const group of groups) {
    const hit = group.items.find((item) => item.to === route.path)
    if (hit) return hit.label
  }
  return '赛事运营中心'
})

function isActive(to: string) {
  return to === '/admin' ? route.path === '/admin' : route.path.startsWith(to)
}

async function signOut() {
  await auth.signOut()
  router.push({ name: 'login' })
}
</script>

<template>
  <div class="admin-shell">
    <aside class="admin-sidebar">
      <div class="side-brand" @click="router.push({ name: 'admin-dashboard' })">
        <img src="/images/cs2-logo.png" alt="HVV Major" class="side-mark" />
        <span class="side-copy">
          <strong>赛事运营中心</strong>
          <small>HVV MAJOR</small>
        </span>
      </div>

      <nav class="side-nav">
        <div v-for="group in groups" :key="group.label" class="nav-group">
          <p class="group-label">{{ group.label }}</p>
          <button
            v-for="item in group.items"
            :key="item.to"
            type="button"
            class="nav-item"
            :class="{ active: isActive(item.to) }"
            @click="router.push(item.to)"
          >
            <span class="nav-dot" />
            {{ item.label }}
          </button>
        </div>
      </nav>

      <div class="side-foot">UI v2 · 本地预览</div>
    </aside>

    <div class="admin-body">
      <header class="admin-header">
        <div class="head-title">
          <small>管理后台</small>
          <strong>{{ currentTitle }}</strong>
        </div>
        <div class="head-actions">
          <button class="text-btn" type="button" @click="router.push({ name: 'home' })">返回前台</button>
          <span class="divider" />
          <span class="admin-user">{{ auth.user?.email || '管理员' }}</span>
          <button class="text-btn" type="button" @click="signOut">退出登录</button>
        </div>
      </header>

      <main class="admin-main">
        <router-view />
      </main>
    </div>
  </div>
</template>

<style scoped>
.admin-shell {
  display: flex;
  min-height: 100vh;
  background: var(--ui-bg);
}

.admin-sidebar {
  width: 232px;
  flex-shrink: 0;
  display: flex;
  flex-direction: column;
  background: var(--ui-surface);
  border-right: 1px solid var(--ui-border);
}

.side-brand {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 20px 18px;
  cursor: pointer;
}

.side-mark {
  display: block;
  width: 36px;
  height: 36px;
  object-fit: contain;
  flex-shrink: 0;
  filter: drop-shadow(0 0 8px rgba(255, 176, 32, 0.28));
}

.side-copy {
  display: flex;
  flex-direction: column;
  line-height: 1.25;
}

.side-copy strong {
  font-size: 14px;
  color: var(--ui-text);
}

.side-copy small {
  margin-top: 2px;
  font-size: 10px;
  letter-spacing: 0.12em;
  color: var(--ui-text-muted);
}

.side-nav {
  flex: 1;
  overflow-y: auto;
  padding: 4px 12px 16px;
}

.nav-group {
  margin-bottom: 18px;
}

.group-label {
  margin: 0 8px 8px;
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 0.1em;
  color: var(--ui-text-muted);
}

.nav-item {
  display: flex;
  align-items: center;
  gap: 10px;
  width: 100%;
  height: 40px;
  padding: 0 10px;
  border: 0;
  border-radius: 10px;
  background: transparent;
  color: var(--ui-text-soft);
  font-size: 13px;
  font-weight: 600;
  text-align: left;
  cursor: pointer;
}

.nav-item:hover {
  background: var(--ui-surface-2);
  color: var(--ui-primary);
}

.nav-item.active {
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
}

.nav-dot {
  width: 5px;
  height: 5px;
  border-radius: 50%;
  background: var(--ui-border-strong);
}

.nav-item.active .nav-dot {
  background: var(--ui-primary);
}

.side-foot {
  padding: 14px 18px;
  border-top: 1px solid var(--ui-border);
  color: var(--ui-text-muted);
  font-size: 11px;
}

.admin-body {
  flex: 1;
  min-width: 0;
  display: flex;
  flex-direction: column;
}

.admin-header {
  position: sticky;
  top: 0;
  z-index: 50;
  height: 64px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 28px;
  background: rgba(255, 255, 255, 0.9);
  backdrop-filter: blur(14px);
  border-bottom: 1px solid var(--ui-border);
}

.head-title {
  display: flex;
  flex-direction: column;
  line-height: 1.25;
}

.head-title small {
  color: var(--ui-text-muted);
  font-size: 11px;
}

.head-title strong {
  color: var(--ui-text);
  font-size: 16px;
}

.head-actions {
  display: flex;
  align-items: center;
  gap: 12px;
}

.text-btn {
  border: 0;
  background: transparent;
  color: var(--ui-text-muted);
  font-size: 13px;
  font-weight: 600;
  cursor: pointer;
}

.text-btn:hover {
  color: var(--ui-primary);
}

.divider {
  width: 1px;
  height: 16px;
  background: var(--ui-border);
}

.admin-user {
  font-size: 13px;
  font-weight: 600;
  color: var(--ui-text-soft);
}

.admin-main {
  flex: 1;
  padding: 26px 28px 48px;
}

@media (max-width: 900px) {
  .admin-shell {
    display: block;
  }

  .admin-sidebar {
    width: 100%;
    flex-direction: row;
    align-items: center;
    position: sticky;
    top: 0;
    z-index: 60;
    border-right: 0;
    border-bottom: 1px solid var(--ui-border);
  }

  .side-brand {
    padding: 10px 14px;
    flex-shrink: 0;
  }

  .side-copy,
  .side-foot,
  .group-label {
    display: none;
  }

  .side-nav {
    display: flex;
    flex: 1;
    overflow-x: auto;
    padding: 0 8px 0 0;
  }

  .nav-group {
    display: flex;
    margin: 0;
  }

  .nav-item {
    width: auto;
    white-space: nowrap;
    margin: 4px 2px;
  }

  .admin-header {
    height: 52px;
    padding: 0 14px;
  }

  .admin-main {
    padding: 18px 12px 36px;
  }
}
</style>
