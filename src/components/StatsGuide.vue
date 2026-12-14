<script setup lang="ts">
/**
 * 「这些数值去哪看」指引 + 填错软预警。
 *
 * 报名页和华为分计算器共用这一个组件 —— 两处各写一套文案必然会分叉，
 * 选手按计算器填的数和报名页对不上时，会直接质疑整个系统。
 *
 * 预警只提示、绝不拦截：排行榜只覆盖前 1 万名，普通选手本来就在分布外。
 */
import { computed, ref } from 'vue'
import { checkPlausibility, type SeasonStats } from '@/api/registration'

const props = withDefaults(
  defineProps<{
    /** 当前填写的战绩，用于算软预警 */
    stats: { [K in keyof SeasonStats]?: number | null }
    /** 默认是否展开指引（报名页建议展开，计算器可收起） */
    defaultOpen?: boolean
    /** 是否显示「看视频指引」入口 */
    showVideo?: boolean
  }>(),
  { defaultOpen: true, showVideo: true },
)

const videoVisible = ref(false)

const warnings = computed(() => checkPlausibility(props.stats))

/** 按字段分组，方便把提示挂在对应输入框下面 */
const warningByField = computed(() => {
  const map: Partial<Record<keyof SeasonStats, string>> = {}
  for (const w of warnings.value) {
    // 同一字段有多条时拼起来，不覆盖
    map[w.field] = map[w.field] ? `${map[w.field]}；${w.message}` : w.message
  }
  return map
})

defineExpose({
  warningByField,
  /** 供外层（如报名页顶部按钮）打开视频 */
  openVideo: () => {
    videoVisible.value = true
  },
})
</script>

<template>
  <div class="stats-guide">
    <div v-if="showVideo" class="guide-video-bar">
      <span>懒得看文字？</span>
      <button type="button" class="guide-video-btn" @click="videoVisible = true">
        ▶ 看 1 分钟报名指引视频
      </button>
    </div>

    <details class="guide-box" :open="defaultOpen">
      <summary class="guide-summary">这些数值去哪看？点开对照</summary>

      <div class="guide-body">
        <p class="guide-lead">
          打开<b>完美世界竞技平台</b> → 顶部导航「<b>数据</b>」→「<b>个人主页</b>」，
          对着下图圈出来的编号逐项抄。截图已做隐私处理，仅作位置示意。
        </p>

        <figure class="guide-figure">
          <a href="/images/stats-guide.png" target="_blank" rel="noopener">
            <img
              src="/images/stats-guide.png"
              alt="完美平台个人主页截图，圈出报名表各项对应的位置（已打码个人隐私）"
              class="guide-img"
              loading="lazy"
            />
          </a>
          <figcaption class="guide-caption">
            圆圈编号与下表「位置」一栏对应；点击图片可放大查看
          </figcaption>
        </figure>

        <table class="guide-table">
          <thead>
            <tr>
              <th>报名表填的</th>
              <th>位置</th>
              <th>客户端上显示的 / 说明</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>本赛季天梯分</td>
              <td>①</td>
              <td>
                右上角段位徽章，<b>按星数换算</b>：总分 = 2400 + 30 × 星数。
                例如 S 段 5 颗星就填 <b>2550</b>
              </td>
            </tr>
            <tr>
              <td>本赛季 WE</td>
              <td>②</td>
              <td>第一个圆环「WE 胜魁评价」，如 <b>12.0</b></td>
            </tr>
            <tr>
              <td>本赛季 Rating</td>
              <td>③</td>
              <td>第二个圆环「Rating Pro」，如 <b>1.48</b></td>
            </tr>
            <tr>
              <td>本赛季场次</td>
              <td>④</td>
              <td>「赛季场次」，如 <b>7</b></td>
            </tr>
            <tr>
              <td>本赛季胜率</td>
              <td>⑤</td>
              <td>「胜率」，71% 就填 <b>71</b>，别填 0.71</td>
            </tr>
            <tr>
              <td>本赛季 ADR</td>
              <td>⑥</td>
              <td>「ADR」场均伤害，如 <b>103</b>。<b>不是</b>总伤害</td>
            </tr>
            <tr>
              <td>天梯走势图</td>
              <td>⑦</td>
              <td>「个人表现」折线图 —— 报名要传的那张</td>
            </tr>
            <tr>
              <td>最高段位</td>
              <td>⑧</td>
              <td>走势图上<b>近三赛季里最高的那颗徽章</b>，例如此处 S24 的 <b>A+</b></td>
            </tr>
            <tr>
              <td>最高赛季 Rating</td>
              <td>⑨</td>
              <td>
                指<b>最高段位那个赛季</b>的 ③，例如此处 S24 的 Rating Pro。
                仅作审核参考，<b>不参与华为分计算</b>
              </td>
            </tr>
          </tbody>
        </table>

        <ul class="guide-tips">
          <li>
            <b>天梯分按星数换算，别抄客户端那个数字。</b>我们的机制是每颗星 30 分：
            总分 = 2400 + 30 × 星数。S 段 5 颗星填 2550，10 颗星填 2700。
          </li>
          <li>
            <b>要的是赛季汇总，不是单场。</b>「比赛记录」里单局的数据波动很大，别抄那一局的。
          </li>
          <li>
            <b>顺手把截图存下来。</b>同一页下方的「个人表现」走势图就是报名要传的天梯走势图，
            一起截了，管理员按截图核对数值，填错会打回重填。
          </li>
        </ul>
      </div>
    </details>

    <ul v-if="warnings.length" class="warn-list">
      <li v-for="(w, i) in warnings" :key="`${w.field}-${i}`" class="warn-item">
        {{ w.message }}
      </li>
    </ul>
    <p v-else class="warn-ok">填的数值都在常见范围内。</p>

    <!-- 报名指引视频：画面里的表单就是真实报名页，照着做不会认错框 -->
    <el-dialog
      v-model="videoVisible"
      title="报名指引视频"
      width="min(920px, 94vw)"
      align-center
      destroy-on-close
    >
      <video
        class="guide-video"
        src="/videos/register-guide.mp4"
        poster="/images/register-guide-poster.jpg"
        controls
        playsinline
        preload="metadata"
      />
      <div class="guide-video-tip">
        视频里的表单就是真实报名页的表单，数值位置对照圈出来的编号图。
      </div>
    </el-dialog>
  </div>
</template>

<style scoped>
.stats-guide {
  margin-bottom: 16px;
}

.guide-video-bar {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 8px;
  font-size: 12px;
  color: var(--cs2-text-muted);
}

.guide-video-btn {
  padding: 4px 10px;
  font-size: 12px;
  font-weight: 700;
  color: var(--cs2-accent);
  background: transparent;
  border: 1px solid var(--cs2-accent);
  cursor: pointer;
}

.guide-video-btn:hover {
  color: #111;
  background: var(--cs2-accent);
}

.guide-video {
  display: block;
  width: 100%;
  aspect-ratio: 16 / 9;
  background: #000;
  border: 1px solid var(--cs2-border-strong);
}

.guide-video-tip {
  margin-top: 10px;
  font-size: 12px;
  line-height: 1.5;
  color: var(--cs2-text-muted);
}

.guide-box {
  border: 1px solid var(--cs2-border-strong);
  border-left: 3px solid var(--cs2-accent);
  background: var(--cs2-panel-2);
}

.guide-summary {
  padding: 10px 14px;
  font-size: 13px;
  font-weight: 700;
  color: var(--cs2-accent);
  cursor: pointer;
  user-select: none;
}

.guide-body {
  padding: 0 14px 14px;
}

.guide-lead {
  margin: 0 0 10px;
  font-size: 12px;
  line-height: 1.7;
  color: var(--cs2-text-regular, #c6ccd8);
}

.guide-lead b,
.guide-table b,
.guide-tips b {
  color: var(--cs2-text);
}

.guide-figure {
  margin: 0 0 12px;
}

.guide-img {
  display: block;
  width: 100%;
  height: auto;
  border: 1px solid var(--cs2-border-strong);
  cursor: zoom-in;
}

.guide-caption {
  margin-top: 6px;
  font-size: 11px;
  color: var(--cs2-text-muted);
}

.guide-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 12px;
  line-height: 1.6;
}

.guide-table th,
.guide-table td {
  padding: 6px 8px;
  text-align: left;
  vertical-align: top;
  border-bottom: 1px solid var(--cs2-border-strong);
  color: var(--cs2-text-regular, #c6ccd8);
}

.guide-table th {
  font-weight: 700;
  color: var(--cs2-text);
  white-space: nowrap;
}

.guide-table td:first-child {
  white-space: nowrap;
  color: var(--cs2-text);
}

.guide-tips {
  margin: 10px 0 0;
  padding-left: 18px;
  font-size: 12px;
  line-height: 1.75;
  color: var(--cs2-text-muted);
}

.guide-tips li {
  margin-bottom: 4px;
}

.warn-list {
  margin: 10px 0 0;
  padding: 0;
  list-style: none;
}

.warn-item {
  padding: 7px 10px;
  margin-bottom: 6px;
  font-size: 12px;
  line-height: 1.6;
  color: #ffb84d;
  background: rgba(255, 152, 0, 0.08);
  border-left: 3px solid #ff9800;
}

.warn-ok {
  margin: 10px 0 0;
  font-size: 12px;
  color: var(--cs2-text-muted);
}
</style>
