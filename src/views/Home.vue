<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { MATCH_STATUS_LABEL } from '@/api/types'
import type { EventChampion, EventItem, Match } from '@/api/types'
import { listThisWeekMatches, thisWeekRange } from '@/api/match'
import { listEventChampions, listEvents } from '@/api/event'
import { getSiteConfig, DEFAULT_SITE_CONFIG } from '@/api/config'
import type { SiteConfig } from '@/api/config'

const router = useRouter()

const features = [
  {
    title: '个人选手注册',
    desc: '先注册个人信息（昵称 + 完美 ID）进入选手池',
    to: 'player-register',
    tag: 'PLAYER',
  },
  {
    title: '战队报名',
    desc: '队长创建战队，从已注册选手中挑选队员（≥5 人），管理员审核',
    to: 'register',
    tag: 'TEAM',
  },
  {
    title: '赛程与分组',
    desc: '传奇组 / 大师组 / 挑战组独立赛程，对阵与比分一目了然',
    to: 'matches',
    tag: 'SCHEDULE',
  },
  {
    title: '数据排行',
    desc: '个人与队伍数据排行，支持按组别、阶段筛选',
    to: 'rankings',
    tag: 'RANKING',
  },
]

const config = ref<SiteConfig>({ ...DEFAULT_SITE_CONFIG })
const weekMatches = ref<Match[]>([])
const weekLabel = ref('')

type CarouselItem =
  | { kind: 'banner'; event: EventItem }
  | { kind: 'champion'; event: EventItem; champion: EventChampion }

/** 冠军展播轮播项：当前赛事 banner + 历届各组别冠军海报（有图才展示） */
const carousel = ref<CarouselItem[]>([])

/** hero 大标题拆分：首个单词正常色，其余部分高亮（如 "HVV" + "MAJOR 11"） */
const heroTitleParts = computed(() => config.value.brand_title.split(' ').filter(Boolean))

/** 罗马数字 → 阿拉伯数字（I/II/III/IV/V/VI/VII/VIII/IX/X/XI/XII…；非法组合返回 0） */
function romanToInt(s: string): number {
  const map: Record<string, number> = { I: 1, V: 5, X: 10, L: 50, C: 100, D: 500, M: 1000 }
  let total = 0
  for (let i = 0; i < s.length; i++) {
    const cur = map[s[i]]
    const next = map[s[i + 1]]
    if (!cur) return 0
    if (next && next > cur) total -= cur
    else total += cur
  }
  return total
}

/**
 * 数据库里最新一届的届数。
 * 标题里没写届数时（配置读不到、或管理员只填了品牌名）用它兜底，
 * 保证 HUD 角标和实际正在进行的赛事一致，而不是显示一个假的届数。
 */
const latestEdition = ref<number | null>(null)

/** HUD 角标赛季信息：优先从标题末段提取届数，其次用数据库最新届数 */
const editionLabel = computed(() => {
  const last = heroTitleParts.value[heroTitleParts.value.length - 1] ?? ''
  const num = last.replace(/\D/g, '')
  if (num) return `SEASON ${num}`
  // 无阿拉伯数字时尝试罗马数字（仅当整段都是罗马数字字符才转换，避免误判普通单词）
  if (/^[IVXLCDMivxlcdm]+$/.test(last)) {
    const n = romanToInt(last.toUpperCase())
    if (n > 0) return `SEASON ${n}`
  }
  // 标题里没届数：用赛事列表里最新一届（比写死年份靠谱）
  if (latestEdition.value) return `SEASON ${latestEdition.value}`
  return 'SEASON'
})

function matchStatusType(status: Match['status']) {
  return status === 'completed' ? 'success' : status === 'cancelled' ? 'danger' : 'warning'
}

const pad = (n: number) => String(n).padStart(2, '0')

function parseScheduled(s: string | null): Date | null {
  if (!s) return null
  const d = new Date(s.replace(' ', 'T'))
  return isNaN(d.getTime()) ? null : d
}

function formatDate(s: string | null) {
  const d = parseScheduled(s)
  return d ? `${pad(d.getMonth() + 1)}.${pad(d.getDate())}` : '-'
}

function formatTime(s: string | null) {
  const d = parseScheduled(s)
  return d ? `${pad(d.getHours())}:${pad(d.getMinutes())}` : '-'
}

onMounted(async () => {
  // ⚠ 三个请求必须各自独立兜底，不能用 Promise.all：
  // Promise.all 只要有一个 reject 整个就 reject，后面的赋值一行都不会执行，
  // 首页会永远停在代码里写死的默认标题「HVV MAJOR 11」——届数看着就错了。
  // 实测本周赛程查询要 2.5s，弱网/内网下它超时就会把站点标题一起拖死。
  const [cfg, matches, evs] = await Promise.all([
    getSiteConfig().catch(() => ({ ...DEFAULT_SITE_CONFIG })),
    listThisWeekMatches().catch(() => [] as Match[]),
    listEvents().catch(() => [] as EventItem[]),
  ])
  config.value = cfg
  weekMatches.value = matches
  // 列表按届数倒序，第一条即最新一届
  latestEdition.value = evs[0]?.edition ?? null
  try {
    await buildCarousel(evs)
  } catch {
    /* 轮播失败不影响标题与赛程展示 */
  }
  const { start, end } = thisWeekRange()
  weekLabel.value = `${start.slice(5).replace('-', '.')} - ${end.slice(5).replace('-', '.')}`
})

/** 组装冠军轮播：当前赛事 banner（有图时）+ 历届各组别冠军海报（有图才展示，独立成片） */
async function buildCarousel(evs: EventItem[]) {
  const items: CarouselItem[] = []
  const current = evs.find((e) => e.status !== 'ended')
  if (current) {
    // 数据库没配 banner_url 时用本地兜底图，保证赛事 banner 始终可见
    items.push({
      kind: 'banner',
      event: { ...current, banner_url: current.banner_url || '/images/event-banner.png' },
    })
  }
  const ended = evs.filter((e) => e.status === 'ended')
  // 各届冠军数据并行加载，同时保持赛事原有顺序，避免慢 API 逐届串行阻塞首屏
  const championGroups = await Promise.all(
    ended.map(async (event) => ({ event, champions: await listEventChampions(event.id) })),
  )
  for (const { event, champions } of championGroups) {
    for (const c of champions) {
      if (c.image) items.push({ kind: 'champion', event, champion: c })
    }
  }
  carousel.value = items
}
</script>

<template>
  <div class="page-container home">
    <section class="hero">
      <div class="hero-hud hero-hud-tl">{{ editionLabel }}</div>
      <div class="hero-hud hero-hud-tr">COUNTER-STRIKE 2</div>

      <div class="hero-bgword" aria-hidden="true">CS2</div>

      <div class="hero-crosshair" aria-hidden="true">
        <svg viewBox="0 0 120 120" fill="none">
          <circle cx="60" cy="60" r="46" stroke="currentColor" stroke-width="1.5" />
          <circle cx="60" cy="60" r="30" stroke="currentColor" stroke-width="1" />
          <circle cx="60" cy="60" r="6" fill="currentColor" />
          <g stroke="currentColor" stroke-width="2" stroke-linecap="round">
            <line x1="60" y1="8" x2="60" y2="22" />
            <line x1="60" y1="98" x2="60" y2="112" />
            <line x1="8" y1="60" x2="22" y2="60" />
            <line x1="98" y1="60" x2="112" y2="60" />
          </g>
          <g stroke="currentColor" stroke-width="1" opacity="0.6">
            <line x1="60" y1="0" x2="60" y2="5" />
            <line x1="60" y1="115" x2="60" y2="120" />
            <line x1="0" y1="60" x2="5" y2="60" />
            <line x1="115" y1="60" x2="120" y2="60" />
          </g>
        </svg>
      </div>

      <div class="hero-overline">
        <span class="hero-line" />
        {{ config.brand_overline }}
        <span class="hero-line" />
      </div>
      <h1 class="hero-title">
        <template v-if="heroTitleParts.length > 1">
          {{ heroTitleParts[0] }}
          <span class="hero-accent">{{ heroTitleParts.slice(1).join(' ') }}</span>
        </template>
        <span v-else class="hero-accent">{{ heroTitleParts[0] }}</span>
      </h1>
      <p class="hero-slogan">{{ config.brand_slogan }}</p>
      <div class="cta">
        <el-button class="cta-primary" size="large" @click="router.push({ name: 'player-register' })">
          立即报名
        </el-button>
        <el-button class="cta-ghost" size="large" @click="router.push({ name: 'standings' })">
          查看积分榜
        </el-button>
      </div>
      <div class="hero-corner hero-corner-tl" />
      <div class="hero-corner hero-corner-br" />
    </section>

    <!-- 冠军展播轮播：当前赛事 banner + 最近三届冠军 -->
    <section v-if="carousel.length" class="champion-carousel">
      <div class="carousel-head">
        <span class="carousel-title">CHAMPIONS</span>
        <span class="carousel-sub">冠军展播 · 历届荣耀</span>
      </div>
      <el-carousel height="220px" :interval="5000" arrow="hover">
        <el-carousel-item v-for="(item, idx) in carousel" :key="idx">
          <!-- 当前赛事 banner -->
          <div v-if="item.kind === 'banner'" class="slide banner-slide" @click="router.push({ name: 'events' })">
            <img :src="item.event.banner_url ?? undefined" :alt="item.event.name" class="banner-img" />
            <div class="banner-mask">
              <div class="slide-overline">CURRENT EVENT</div>
              <div class="slide-title">{{ item.event.name }}</div>
              <div class="slide-sub">{{ item.event.description }}</div>
            </div>
          </div>
          <!-- 历届组别冠军海报 -->
          <div v-else class="slide champ-slide" @click="router.push({ name: 'events' })">
            <img
              :src="item.champion.image ?? undefined"
              :alt="item.champion.team_name ?? item.event.name"
              class="champ-poster-img"
            />
            <div class="champ-poster-mask">
              <div class="champ-overline">CHAMPION · 第 {{ item.event.edition }} 届</div>
              <div class="champ-poster-group">{{ item.champion.group_name }}</div>
              <div class="champ-poster-team">🏆 {{ item.champion.team_name }}</div>
              <el-tag v-if="item.champion.team_tag" size="small" effect="plain" class="champ-tag">
                {{ item.champion.team_tag }}
              </el-tag>
            </div>
          </div>
        </el-carousel-item>
      </el-carousel>
    </section>

    <el-row :gutter="16" class="features">
      <el-col v-for="f in features" :key="f.title" :xs="24" :sm="12" :md="6">
        <div class="feature-card" @click="router.push({ name: f.to as never })">
          <span class="feature-tag">{{ f.tag }}</span>
          <h3>{{ f.title }}</h3>
          <p>{{ f.desc }}</p>
          <span class="feature-arrow">→</span>
        </div>
      </el-col>
    </el-row>

    <section class="week-matches">
      <div class="week-header">
        <div class="week-title">
          <span class="notice-icon">!</span>
          最近比赛
        </div>
        <span class="week-sub">本周赛程 {{ weekLabel }}</span>
        <el-button
          class="week-more"
          text
          size="small"
          @click="router.push({ name: 'matches' })"
        >
          查看全部 →
        </el-button>
      </div>

      <div v-if="weekMatches.length === 0" class="week-empty">本周暂无比赛</div>
      <div v-else class="match-list">
        <div
          v-for="m in weekMatches"
          :key="m.id"
          class="match-row"
          @click="router.push({ name: 'matches' })"
        >
          <div class="match-time">
            <span class="match-date">{{ formatDate(m.scheduled_at) }}</span>
            <span class="match-clock">{{ formatTime(m.scheduled_at) }}</span>
          </div>
          <div class="match-info">
            <el-tag size="small" effect="plain">{{ m.group_name ?? '跨组' }}</el-tag>
            <span class="match-stage">{{ m.stage_name }}{{ m.stage_name && m.group_name ? ' · ' + m.group_name : '' }}</span>
          </div>
          <div class="matchup">
            <span class="team" :class="{ win: m.status === 'completed' && m.team_a_score > m.team_b_score }">
              {{ m.team_a_name }}
            </span>
            <span class="score">
              {{ m.status === 'scheduled' ? 'VS' : `${m.team_a_score} : ${m.team_b_score}` }}
            </span>
            <span class="team" :class="{ win: m.status === 'completed' && m.team_b_score > m.team_a_score }">
              {{ m.team_b_name }}
            </span>
          </div>
          <el-tag :type="matchStatusType(m.status)" size="small">
            {{ MATCH_STATUS_LABEL[m.status] }}
          </el-tag>
        </div>
      </div>
    </section>

    <section class="notice">
      <div class="notice-title">
        <span class="notice-icon">!</span>
        赛事公告
      </div>
      <p>{{ config.notice }}</p>
    </section>
  </div>
</template>

<style scoped>
.home {
  padding-top: 12px;
}

.hero {
  position: relative;
  text-align: center;
  padding: 72px 16px 48px;
  margin-bottom: 32px;
  background:
    linear-gradient(180deg, rgba(255, 176, 32, 0.05), transparent 70%),
    linear-gradient(160deg, var(--cs2-panel-2), var(--cs2-panel) 55%, var(--cs2-bg-soft));
  border: 1px solid var(--cs2-border);
  clip-path: polygon(0 0, 100% 0, 100% calc(100% - 26px), calc(100% - 26px) 100%, 0 100%);
  overflow: hidden;
}

/* 战术网格背景（中心放射淡出） */
.hero::before {
  content: '';
  position: absolute;
  inset: 0;
  background-image:
    linear-gradient(rgba(255, 176, 32, 0.06) 1px, transparent 1px),
    linear-gradient(90deg, rgba(255, 176, 32, 0.06) 1px, transparent 1px);
  background-size: 44px 44px;
  -webkit-mask-image: radial-gradient(circle at 50% 42%, #000 20%, transparent 78%);
  mask-image: radial-gradient(circle at 50% 42%, #000 20%, transparent 78%);
  pointer-events: none;
}

/* HUD 角标 */
.hero-hud {
  position: absolute;
  top: 20px;
  z-index: 1;
  display: flex;
  align-items: center;
  gap: 10px;
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 3px;
  color: rgba(255, 176, 32, 0.7);
  pointer-events: none;
  white-space: nowrap;
}

.hero-hud::before {
  content: '';
  width: 30px;
  height: 1px;
  background: linear-gradient(90deg, transparent, var(--cs2-accent));
}

.hero-hud-tl {
  left: 78px;
}

.hero-hud-tr {
  right: 78px;
}

.hero-hud-tr::before {
  display: none;
}

.hero-hud-tr::after {
  content: '';
  width: 30px;
  height: 1px;
  background: linear-gradient(90deg, var(--cs2-accent), transparent);
}

/* 右侧雷达准星装饰 */
.hero-crosshair {
  position: absolute;
  top: 50%;
  right: 5%;
  transform: translateY(-50%) rotate(45deg);
  width: 220px;
  height: 220px;
  color: var(--cs2-accent);
  opacity: 0.13;
  pointer-events: none;
  animation: crosshair-pulse 6s cubic-bezier(0.45, 0, 0.55, 1) infinite;
  will-change: transform, opacity;
}

.hero-crosshair svg {
  width: 100%;
  height: 100%;
}

/* 巨型 CS2 描边水印（CS 海报风格背景字样） */
.hero-bgword {
  position: absolute;
  right: 3%;
  bottom: -26px;
  font-size: clamp(120px, 22vw, 260px);
  font-weight: 900;
  letter-spacing: 10px;
  line-height: 1;
  color: transparent;
  -webkit-text-stroke: 1px rgba(255, 176, 32, 0.1);
  pointer-events: none;
  user-select: none;
  white-space: nowrap;
}

@keyframes crosshair-pulse {
  0%,
  100% {
    opacity: 0.1;
    transform: translateY(-50%) rotate(45deg) scale(1);
  }
  50% {
    opacity: 0.18;
    transform: translateY(-50%) rotate(45deg) scale(1.03);
  }
}

.hero-overline {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 14px;
  font-size: 12px;
  letter-spacing: 3px;
  color: var(--cs2-text-muted);
  margin-bottom: 20px;
}

.hero-line {
  width: 48px;
  height: 1px;
  background: linear-gradient(90deg, transparent, var(--cs2-accent), transparent);
}

.hero-title {
  position: relative;
  display: inline-block;
  margin: 0 0 16px;
  font-size: 56px;
  font-weight: 800;
  letter-spacing: 6px;
  color: var(--cs2-text);
}

/* 标题金属扫光（transform 驱动，GPU 加速更顺滑） */
.hero-title::after {
  content: '';
  position: absolute;
  top: -8%;
  bottom: -8%;
  left: 0;
  width: 55%;
  background: linear-gradient(100deg, transparent, rgba(255, 176, 32, 0.2), transparent);
  transform: translateX(-140%) skewX(-14deg);
  animation: hero-sheen 5.5s cubic-bezier(0.4, 0, 0.2, 1) infinite;
  pointer-events: none;
  will-change: transform;
}

@keyframes hero-sheen {
  0%,
  62% {
    transform: translateX(-140%) skewX(-14deg);
  }
  100% {
    transform: translateX(300%) skewX(-14deg);
  }
}

.hero-accent {
  color: var(--cs2-accent);
  text-shadow: 0 0 24px rgba(255, 176, 32, 0.35);
}

.hero-slogan {
  margin: 0 0 32px;
  font-size: 17px;
  letter-spacing: 2px;
  color: var(--cs2-text-muted);
}

@media (prefers-reduced-motion: reduce) {
  .hero-title::after,
  .hero-crosshair {
    animation: none;
  }
}

@media (max-width: 768px) {
  .hero-hud,
  .hero-crosshair,
  .hero-bgword {
    display: none;
  }

  .hero-title {
    font-size: 36px;
    letter-spacing: 3px;
  }
}

@media (max-width: 768px) {
  .hero {
    padding: 56px 12px 40px;
  }

  .hero-overline {
    font-size: 10px;
    letter-spacing: 2px;
    gap: 8px;
    flex-wrap: wrap;
  }

  .hero-title {
    font-size: clamp(28px, 9vw, 40px);
    letter-spacing: 2px;
    width: 100%;
  }

  .hero-slogan {
    font-size: 14px;
    letter-spacing: 1px;
  }

  .cta {
    flex-direction: column;
    align-items: center;
    gap: 10px;
  }

  .cta .el-button {
    width: 100%;
    max-width: 300px;
    margin-left: 0 !important;
  }

  .week-matches {
    padding: 14px 12px 6px;
  }

  .week-header {
    flex-wrap: wrap;
    gap: 6px;
  }

  /* 最近比赛行：对阵整行置顶，其余信息换行排列 */
  .match-row {
    flex-wrap: wrap;
    gap: 6px 10px;
    padding: 10px;
  }

  .matchup {
    order: -1;
    width: 100%;
    flex-basis: 100%;
    justify-content: space-between;
  }

  .match-info {
    min-width: 0;
    flex: 1;
  }
}

.cta {
  display: flex;
  justify-content: center;
  gap: 14px;
}

.cta-primary {
  --el-button-bg-color: var(--cs2-accent);
  --el-button-border-color: var(--cs2-accent);
  --el-button-text-color: #14100a;
  --el-button-hover-bg-color: #ffc64d;
  --el-button-hover-border-color: #ffc64d;
  font-weight: 800;
  letter-spacing: 2px;
  clip-path: polygon(0 0, calc(100% - 10px) 0, 100% 10px, 100% 100%, 10px 100%, 0 calc(100% - 10px));
}

.cta-ghost {
  --el-button-bg-color: transparent;
  --el-button-border-color: var(--cs2-border-strong);
  --el-button-text-color: var(--cs2-text);
  --el-button-hover-bg-color: var(--cs2-accent-soft);
  --el-button-hover-border-color: var(--cs2-accent);
  --el-button-hover-text-color: var(--cs2-accent);
  font-weight: 700;
  letter-spacing: 2px;
}

.hero-corner {
  position: absolute;
  width: 46px;
  height: 46px;
  border-color: var(--cs2-accent);
  opacity: 0.35;
}

.hero-corner-tl {
  top: 18px;
  left: 18px;
  border-top: 2px solid;
  border-left: 2px solid;
}

.hero-corner-br {
  right: 18px;
  bottom: 18px;
  border-right: 2px solid;
  border-bottom: 2px solid;
}

.features {
  margin-bottom: 8px;
}

/* 冠军展播轮播 */
.champion-carousel {
  margin: 24px 0 18px;
  padding: 18px 22px 6px;
  background: var(--cs2-panel);
  border: 1px solid var(--cs2-border);
  overflow: hidden;
  position: relative;
}

.carousel-head {
  display: flex;
  align-items: baseline;
  gap: 12px;
  margin-bottom: 14px;
}

.carousel-title {
  font-size: 18px;
  font-weight: 800;
  letter-spacing: 4px;
  color: var(--cs2-accent);
}

.carousel-sub {
  font-size: 12px;
  letter-spacing: 1px;
  color: var(--cs2-text-muted);
}

.slide {
  height: 100%;
  border-radius: 6px;
  overflow: hidden;
  cursor: pointer;
  border: 1px solid var(--cs2-border);
}

/* 当前赛事 banner */
.banner-slide {
  position: relative;
}

.banner-img {
  width: 100%;
  height: 100%;
  object-fit: cover;
  display: block;
}

.banner-mask {
  position: absolute;
  inset: 0;
  display: flex;
  flex-direction: column;
  justify-content: center;
  padding: 24px 36px;
  background: linear-gradient(90deg, rgba(10, 10, 14, 0.86) 8%, rgba(10, 10, 14, 0.45) 55%, transparent);
}

.slide-overline {
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 3px;
  color: var(--cs2-accent);
  margin-bottom: 8px;
}

.slide-title {
  font-size: 28px;
  font-weight: 800;
  letter-spacing: 2px;
  color: #fff;
}

.slide-sub {
  margin-top: 8px;
  font-size: 13px;
  color: rgba(255, 255, 255, 0.72);
  max-width: 520px;
  overflow: hidden;
  text-overflow: ellipsis;
  display: -webkit-box;
  -webkit-line-clamp: 2;
  -webkit-box-orient: vertical;
}

/* 历届组别冠军海报 */
.champ-slide {
  position: relative;
  background: linear-gradient(120deg, var(--cs2-panel-2), var(--cs2-panel));
}

.champ-poster-img {
  width: 100%;
  height: 100%;
  object-fit: cover;
  display: block;
}

.champ-poster-mask {
  position: absolute;
  inset: 0;
  display: flex;
  flex-direction: column;
  justify-content: center;
  padding: 24px 36px;
  background: linear-gradient(90deg, rgba(10, 10, 14, 0.86) 8%, rgba(10, 10, 14, 0.4) 55%, transparent);
}

.champ-overline {
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 3px;
  color: var(--cs2-accent);
  opacity: 0.9;
  margin-bottom: 8px;
}

.champ-poster-group {
  font-size: 13px;
  font-weight: 700;
  letter-spacing: 2px;
  color: rgba(255, 255, 255, 0.72);
  margin-bottom: 6px;
}

.champ-poster-team {
  font-size: 30px;
  font-weight: 800;
  letter-spacing: 1px;
  color: var(--cs2-accent);
  text-shadow: 0 0 22px rgba(255, 176, 32, 0.4);
}

.champ-tag {
  margin-top: 8px;
  align-self: flex-start;
}

@media (max-width: 768px) {
  .champion-carousel {
    padding: 14px 12px;
  }

  .champ-poster-mask {
    padding: 16px 20px;
  }

  .champ-poster-team {
    font-size: 22px;
  }

  .slide-title {
    font-size: 22px;
  }

  .banner-mask {
    padding: 16px 20px;
  }
}

.feature-card {
  position: relative;
  cursor: pointer;
  height: 168px;
  padding: 22px 20px 16px;
  margin-bottom: 16px;
  background: linear-gradient(180deg, var(--cs2-panel-2), var(--cs2-panel));
  border: 1px solid var(--cs2-border);
  clip-path: polygon(0 0, calc(100% - 12px) 0, 100% 12px, 100% 100%, 0 100%);
  transition:
    border-color 0.25s cubic-bezier(0.22, 1, 0.36, 1),
    transform 0.3s cubic-bezier(0.22, 1, 0.36, 1);
}

.feature-card:hover {
  border-color: var(--cs2-accent);
  transform: translateY(-4px);
}

.feature-card:hover .feature-arrow {
  color: var(--cs2-accent);
  transform: translateX(4px);
}

.feature-tag {
  font-size: 11px;
  font-weight: 700;
  letter-spacing: 2px;
  color: var(--cs2-accent);
  opacity: 0.85;
}

.feature-card h3 {
  margin: 10px 0 8px;
  font-size: 17px;
  color: var(--cs2-text);
}

.feature-card p {
  margin: 0;
  font-size: 13px;
  line-height: 1.7;
  color: var(--cs2-text-muted);
}

.feature-arrow {
  position: absolute;
  right: 16px;
  bottom: 14px;
  font-size: 18px;
  color: var(--cs2-text-muted);
  transition: color 0.2s, transform 0.2s;
}

/* 最近比赛（本周赛程） */
.week-matches {
  margin-top: 24px;
  padding: 18px 22px 8px;
  background: var(--cs2-panel);
  border: 1px solid var(--cs2-border);
}

.week-header {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-bottom: 14px;
}

.week-title {
  display: flex;
  align-items: center;
  gap: 8px;
  font-weight: 700;
  letter-spacing: 1px;
  color: var(--cs2-text);
}

.week-sub {
  font-size: 12px;
  letter-spacing: 1px;
  color: var(--cs2-text-muted);
}

.week-more {
  margin-left: auto;
  color: var(--cs2-accent);
}

.notice-icon {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 18px;
  height: 18px;
  background: var(--cs2-accent);
  color: #14100a;
  font-size: 12px;
  font-weight: 800;
  clip-path: polygon(0 0, 100% 0, 100% calc(100% - 4px), calc(100% - 4px) 100%, 0 100%);
}

.week-empty {
  padding: 28px 0;
  text-align: center;
  color: var(--cs2-text-muted);
  font-size: 13px;
}

.match-row {
  display: flex;
  align-items: center;
  gap: 16px;
  padding: 10px 12px;
  margin-bottom: 10px;
  background: linear-gradient(180deg, var(--cs2-panel-2), var(--cs2-panel));
  border: 1px solid var(--cs2-border);
  cursor: pointer;
  transition:
    border-color 0.25s cubic-bezier(0.22, 1, 0.36, 1),
    transform 0.25s cubic-bezier(0.22, 1, 0.36, 1),
    background 0.25s cubic-bezier(0.22, 1, 0.36, 1);
}

.match-row:hover {
  border-color: var(--cs2-accent);
  transform: translateX(4px);
  background: linear-gradient(180deg, var(--cs2-panel-3), var(--cs2-panel-2));
}

.match-time {
  display: flex;
  flex-direction: column;
  align-items: center;
  min-width: 58px;
}

.match-date {
  font-size: 13px;
  font-weight: 700;
  color: var(--cs2-accent);
}

.match-clock {
  font-size: 11px;
  color: var(--cs2-text-muted);
}

.match-info {
  display: flex;
  align-items: center;
  gap: 8px;
  min-width: 120px;
}

.match-stage {
  font-size: 12px;
  color: var(--cs2-text-muted);
}

.matchup {
  flex: 1;
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 12px;
  min-width: 0;
}

.team {
  min-width: 90px;
  max-width: 160px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  text-align: center;
  color: var(--cs2-text-regular, #c6ccd8);
}

.team.win {
  color: #67c23a;
  font-weight: 700;
}

.score {
  font-weight: 700;
  color: var(--cs2-accent);
  white-space: nowrap;
}

.notice {
  margin-top: 24px;
  padding: 18px 22px;
  background: var(--cs2-panel);
  border: 1px solid var(--cs2-border);
  border-left: 3px solid var(--cs2-accent);
}

.notice-title {
  display: flex;
  align-items: center;
  gap: 8px;
  font-weight: 700;
  letter-spacing: 1px;
  margin-bottom: 8px;
  color: var(--cs2-text);
}

.notice p {
  margin: 0;
  font-size: 13px;
  color: var(--cs2-text-muted);
}
</style>
