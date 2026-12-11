<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ArrowDown, Bell, Menu } from '@element-plus/icons-vue'
import { useAuthStore } from '@/stores/auth'
import { isSupabaseConfigured } from '@/lib/supabase'
import { countUnreadNotifications } from '@/api/notifications'
import { listMyCaptainTeams } from '@/api/draft'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()

const menuOpen = ref(false)

/** 未过审 / 游客不能使用的功能统一收口 */
const canUseMemberPages = computed(
  () => auth.isLoggedIn && !auth.isGuest && !auth.reviewBlocked,
)

const primaryNav = [
  { label: '首页', to: '/' },
  { label: '赛事', to: '/events' },
  { label: '赛程', to: '/matches' },
  { label: '积分榜', to: '/standings' },
  { label: '数据排行', to: '/rankings' },
  { label: '论坛', to: '/forum' },
]

/** 当前用户是否担任某支队伍的队长（决定是否展示「选马」入口） */
const isCaptain = ref(false)

async function refreshCaptain() {
  if (!canUseMemberPages.value) {
    isCaptain.value = false
    return
  }
  try {
    isCaptain.value = (await listMyCaptainTeams()).length > 0
  } catch {
    isCaptain.value = false
  }
}

const signupNav = computed(() => {
  const items = [
    { label: '个人注册', to: '/player/register' },
    { label: '战队报名', to: '/register' },
    { label: '我的战队', to: '/my-team' },
  ]
  // 选马入口只给队长（管理员后台指定后才会出现）
  if (isCaptain.value) items.push({ label: '选马', to: '/draft' })
  return items
})
const moreNav = computed(() => {
  const items: { label: string; to: string }[] = []
  if (canUseMemberPages.value) {
    items.push({ label: '约战录入', to: '/booking' })
    items.push({ label: '竞猜', to: '/bet' })
    items.push({ label: '华为分计算器', to: '/huawei-calc' })
    items.push({ label: '消息中心', to: '/notifications' })
    items.push({ label: '个人中心', to: '/profile' })
  }
  if (auth.reviewBlocked) items.push({ label: '账号审核状态', to: '/review-status' })
  return items
})

const displayName = computed(() => auth.user?.email || '选手')
const avatarText = computed(() => displayName.value.slice(0, 1).toUpperCase())
const unreadCount = ref(0)

async function refreshUnread() {
  if (!auth.isLoggedIn || auth.isGuest) {
    unreadCount.value = 0
    return
  }
  try {
    unreadCount.value = await countUnreadNotifications()
  } catch {
    unreadCount.value = 0
  }
}

function isActive(to: string) {
  return to === '/' ? route.path === '/' : route.path.startsWith(to)
}

function go(path: string) {
  router.push(path)
  menuOpen.value = false
}

function goAdmin() {
  // 入口只对管理员渲染，这里只是兜底（角色被降级后残留的点击）
  if (!auth.isAdmin) return
  router.push({ name: 'admin-dashboard' })
}

async function signOut() {
  await auth.signOut()
  router.push({ name: 'login' })
  unreadCount.value = 0
}

onMounted(refreshUnread)
onMounted(refreshCaptain)
watch(() => route.fullPath, refreshUnread)
watch(() => auth.user?.id, refreshUnread)
watch(() => auth.user?.id, refreshCaptain)
</script>

<template>
  <div class="app-shell">
    <header class="app-header">
      <div class="brand" @click="go('/')">
        <img src="/images/cs2-logo.png" alt="HVV Major" class="brand-mark" />
        <span class="brand-copy">
          <strong>HVV MAJOR</strong>
          <small>CS2 赛事平台</small>
        </span>
      </div>

      <span v-if="!isSupabaseConfigured" class="demo-tag">演示模式</span>

      <nav class="main-nav">
        <router-link
          v-for="item in primaryNav"
          :key="item.to"
          :to="item.to"
          class="nav-link"
          :class="{ active: isActive(item.to) }"
        >
          {{ item.label }}
        </router-link>

        <el-dropdown v-if="canUseMemberPages" trigger="hover">
          <span class="nav-link" :class="{ active: signupNav.some((i) => isActive(i.to)) }">
            报名
            <el-icon class="nav-caret"><ArrowDown /></el-icon>
          </span>
          <template #dropdown>
            <el-dropdown-menu>
              <el-dropdown-item v-for="item in signupNav" :key="item.to" @click="go(item.to)">
                {{ item.label }}
              </el-dropdown-item>
            </el-dropdown-menu>
          </template>
        </el-dropdown>

        <el-dropdown v-if="moreNav.length" trigger="hover">
          <span class="nav-link">
            我的
            <el-icon class="nav-caret"><ArrowDown /></el-icon>
          </span>
          <template #dropdown>
            <el-dropdown-menu>
              <el-dropdown-item v-for="item in moreNav" :key="item.to" @click="go(item.to)">
                {{ item.label }}
              </el-dropdown-item>
            </el-dropdown-menu>
          </template>
        </el-dropdown>
      </nav>

      <div class="header-actions">
        <button v-if="auth.isAdmin" class="header-link" type="button" @click="goAdmin">管理后台</button>

        <button
          v-if="auth.isLoggedIn && !auth.isGuest"
          class="bell-btn"
          type="button"
          :aria-label="`消息中心，${unreadCount} 条未读`"
          @click="go('/notifications')"
        >
          <el-icon :size="19"><Bell /></el-icon>
          <span v-if="unreadCount" class="bell-badge">{{ unreadCount > 99 ? '99+' : unreadCount }}</span>
        </button>

        <template v-if="auth.isLoggedIn">
          <el-dropdown trigger="click">
            <span class="user-chip">
              <span class="user-avatar">{{ avatarText }}</span>
              <span class="user-name">{{ displayName }}</span>
              <el-icon class="nav-caret"><ArrowDown /></el-icon>
            </span>
            <template #dropdown>
              <el-dropdown-menu>
                <el-dropdown-item v-if="canUseMemberPages" @click="go('/profile')">个人中心</el-dropdown-item>
                <el-dropdown-item v-if="canUseMemberPages" @click="go('/notifications')">
                  消息中心<span v-if="unreadCount">（{{ unreadCount }} 条未读）</span>
                </el-dropdown-item>
                <el-dropdown-item v-if="canUseMemberPages" @click="go('/my-team')">我的战队</el-dropdown-item>
                <el-dropdown-item v-if="auth.reviewBlocked" @click="go('/review-status')">账号审核状态</el-dropdown-item>
                <el-dropdown-item divided @click="signOut">退出登录</el-dropdown-item>
              </el-dropdown-menu>
            </template>
          </el-dropdown>
        </template>
        <button v-else class="primary-btn" type="button" @click="go('/login')">登录 / 注册</button>

        <button class="menu-toggle" type="button" aria-label="打开菜单" @click="menuOpen = true">
          <el-icon :size="20"><Menu /></el-icon>
        </button>
      </div>
    </header>

    <main class="app-main">
      <router-view />
    </main>

    <footer class="app-footer">
      <span class="footer-dot" />
      HVV Major · 报名 / 数据 / 比赛 三合一赛事平台
    </footer>

    <el-drawer v-model="menuOpen" direction="ltr" size="280px" :with-header="false" class="mobile-drawer">
      <div class="drawer-inner">
        <div class="drawer-brand" @click="go('/')">
          <img src="/images/cs2-logo.png" alt="HVV Major" class="brand-mark" />
          <span class="brand-copy"><strong>HVV MAJOR</strong><small>CS2 赛事平台</small></span>
        </div>
        <p class="drawer-label">浏览</p>
        <button
          v-for="item in primaryNav"
          :key="item.to"
          class="drawer-item"
          :class="{ active: isActive(item.to) }"
          type="button"
          @click="go(item.to)"
        >
          {{ item.label }}
        </button>
        <template v-if="canUseMemberPages">
          <p class="drawer-label">报名与参赛</p>
          <button
            v-for="item in signupNav"
            :key="item.to"
            class="drawer-item"
            :class="{ active: isActive(item.to) }"
            type="button"
            @click="go(item.to)"
          >
            {{ item.label }}
          </button>
          <button
            v-for="item in moreNav"
            :key="item.to"
            class="drawer-item"
            :class="{ active: isActive(item.to) }"
            type="button"
            @click="go(item.to)"
          >
            {{ item.label }}
          </button>
        </template>
        <template v-if="auth.reviewBlocked">
          <p class="drawer-label">账号</p>
          <button class="drawer-item" type="button" @click="go('/review-status')">账号审核状态</button>
        </template>
        <template v-if="auth.isAdmin">
          <p class="drawer-label">管理</p>
          <button class="drawer-item" type="button" @click="goAdmin">管理后台</button>
        </template>
      </div>
    </el-drawer>
  </div>
</template>

<style scoped>
.app-shell {
  min-height: 100vh;
  display: flex;
  flex-direction: column;
}

.app-header {
  position: sticky;
  top: 0;
  z-index: 100;
  height: 68px;
  display: flex;
  align-items: center;
  gap: 22px;
  padding: 0 32px;
  background: rgba(255, 255, 255, 0.9);
  backdrop-filter: blur(16px);
  border-bottom: 1px solid var(--ui-border);
}

.brand {
  display: flex;
  align-items: center;
  gap: 10px;
  flex-shrink: 0;
  cursor: pointer;
}

.brand-mark {
  display: block;
  width: 38px;
  height: 38px;
  object-fit: contain;
  flex-shrink: 0;
  filter: drop-shadow(0 0 8px rgba(255, 176, 32, 0.28));
}

.brand-copy {
  display: flex;
  flex-direction: column;
  line-height: 1.2;
}

.brand-copy strong {
  font-size: 15px;
  font-weight: 800;
  letter-spacing: 0.04em;
  color: var(--ui-text);
}

.brand-copy small {
  margin-top: 2px;
  font-size: 11px;
  color: var(--ui-text-muted);
}

.demo-tag {
  padding: 3px 9px;
  border-radius: 999px;
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
  font-size: 11px;
  font-weight: 700;
}

.main-nav {
  display: flex;
  align-items: center;
  gap: 4px;
  flex: 1;
  min-width: 0;
}

.nav-link {
  display: inline-flex;
  align-items: center;
  gap: 3px;
  height: 36px;
  padding: 0 13px;
  border-radius: 9px;
  color: var(--ui-text-soft);
  font-size: 14px;
  font-weight: 600;
  white-space: nowrap;
  cursor: pointer;
  transition: background 0.18s, color 0.18s;
}

.nav-link:hover {
  background: var(--ui-surface-2);
  color: var(--ui-primary);
}

.nav-link.active {
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
}

.nav-caret {
  font-size: 11px;
  opacity: 0.75;
}

.header-actions {
  display: flex;
  align-items: center;
  gap: 12px;
  flex-shrink: 0;
}

.header-link {
  border: 0;
  background: transparent;
  color: var(--ui-text-muted);
  font-size: 13px;
  font-weight: 600;
  cursor: pointer;
}

.header-link:hover {
  color: var(--ui-primary);
}

.bell-btn {
  position: relative;
  width: 36px;
  height: 36px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border: 1px solid var(--ui-border);
  background: transparent;
  color: var(--ui-text-soft);
  cursor: pointer;
}

.bell-btn:hover {
  color: var(--ui-primary);
  border-color: var(--ui-primary);
}

.bell-badge {
  position: absolute;
  top: -6px;
  right: -6px;
  min-width: 17px;
  height: 17px;
  padding: 0 4px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  border-radius: 9px;
  background: #e05252;
  color: #fff;
  font-size: 10px;
  font-weight: 700;
  line-height: 1;
}

.primary-btn {
  height: 36px;
  padding: 0 18px;
  border: 0;
  border-radius: 10px;
  background: var(--ui-primary);
  color: #fff;
  font-size: 13px;
  font-weight: 700;
  cursor: pointer;
  box-shadow: 0 5px 14px rgba(53, 104, 245, 0.22);
}

.primary-btn:hover {
  background: var(--ui-primary-hover);
}

.user-chip {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  height: 36px;
  padding: 0 10px 0 4px;
  border: 1px solid var(--ui-border);
  border-radius: 999px;
  background: var(--ui-surface);
  cursor: pointer;
}

.user-avatar {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 28px;
  height: 28px;
  border-radius: 50%;
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
  font-size: 13px;
  font-weight: 800;
}

.user-name {
  max-width: 110px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  font-size: 13px;
  font-weight: 600;
  color: var(--ui-text);
}

.menu-toggle {
  display: none;
  align-items: center;
  justify-content: center;
  width: 36px;
  height: 36px;
  border: 1px solid var(--ui-border);
  border-radius: 10px;
  background: var(--ui-surface);
  color: var(--ui-text-soft);
  cursor: pointer;
}

.app-main {
  flex: 1;
}

.app-footer {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  height: 52px;
  border-top: 1px solid var(--ui-border);
  color: var(--ui-text-muted);
  font-size: 12px;
}

.footer-dot {
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--ui-primary);
}

.drawer-inner {
  display: flex;
  flex-direction: column;
  height: 100%;
  padding: 8px 4px;
}

.drawer-brand {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 6px 10px 18px;
  border-bottom: 1px solid var(--ui-border);
  cursor: pointer;
}

.drawer-label {
  margin: 18px 10px 8px;
  color: var(--ui-text-muted);
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 0.1em;
}

.drawer-item {
  height: 42px;
  padding: 0 12px;
  border: 0;
  border-radius: 10px;
  background: transparent;
  color: var(--ui-text-soft);
  font-size: 14px;
  font-weight: 600;
  text-align: left;
  cursor: pointer;
}

.drawer-item:hover {
  background: var(--ui-surface-2);
}

.drawer-item.active {
  background: var(--ui-primary-soft);
  color: var(--ui-primary);
}

@media (max-width: 1080px) {
  .main-nav {
    display: none;
  }

  .menu-toggle {
    display: inline-flex;
  }
}

@media (max-width: 640px) {
  .app-header {
    height: 60px;
    padding: 0 14px;
    gap: 10px;
  }

  .brand-copy small,
  .header-link,
  .user-name {
    display: none;
  }

  .user-chip {
    padding-right: 4px;
  }
}
</style>
