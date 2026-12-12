<script setup lang="ts">
// 华为分计算器（前台，仅注册用户可访问）
// 公式与报名流程完全共用 calcHuaweiScore —— 两处各写一套必然对不上，
// 选手按计算器算好的分去报名，结果对不上会直接质疑整个系统。
import { computed, reactive, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { HUAWEI_LIMITS, safeCalcHuaweiScore } from '@/api/registration'
import StatsGuide from '@/components/StatsGuide.vue'

const form = reactive({
  ladderScore: null as number | null,
  rating: null as number | null,
  we: null as number | null,
  adr: null as number | null,
  matches: null as number | null,
  winrate: null as number | null,
})

/** 计算结果（六项填全才计算，否则给出原因） */
const result = computed(() => safeCalcHuaweiScore(form))

/** 各因子的分项拆解：让选手看懂分数从哪来，而不是只给一个黑盒数字 */
const breakdown = computed(() => {
  const s = form
  if (
    s.ladderScore == null ||
    s.rating == null ||
    s.we == null ||
    s.adr == null ||
    s.matches == null
  ) {
    return null
  }
  const ladder = (s.ladderScore * (s.ladderScore + 10000)) / 10000
  const we = (s.we + 10) / 20
  const rating = Math.sqrt(s.rating)
  const adr = (s.adr + 100) / 200
  const matches = 1 - 3 / s.matches / 2
  return [
    { label: '天梯分项', formula: '分 × (分 + 10000) ÷ 10000', value: ladder },
    { label: 'WE 项', formula: '(WE + 10) ÷ 20', value: we },
    { label: 'Rating 项', formula: '√Rating', value: rating },
    { label: 'ADR 项', formula: '(ADR + 100) ÷ 200', value: adr },
    { label: '场次修正', formula: '1 − 3 ÷ 场次 ÷ 2', value: matches },
  ]
})

/** 场次太少时修正项为负，提醒选手这不是 bug */
const lowMatches = computed(() => form.matches != null && form.matches < 3)

/** 预设示例：方便选手对照自己数据的位置 */
const presets = [
  { label: 'S 段 5 星（示例）', ladderScore: 2550, rating: 1.25, we: 8, adr: 95, matches: 40, winrate: 55 },
  { label: 'A+ 段（示例）', ladderScore: 2100, rating: 1.05, we: 5, adr: 82, matches: 30, winrate: 50 },
  { label: 'B 段（示例）', ladderScore: 1700, rating: 0.9, we: 2, adr: 70, matches: 25, winrate: 48 },
]

function applyPreset(p: (typeof presets)[number]) {
  form.ladderScore = p.ladderScore
  form.rating = p.rating
  form.we = p.we
  form.adr = p.adr
  form.matches = p.matches
  form.winrate = p.winrate
}

function reset() {
  form.ladderScore = null
  form.rating = null
  form.we = null
  form.adr = null
  form.matches = null
  form.winrate = null
}

/** 把当前填写的数据填进报名页（省得选手两边重敲一遍） */
const copied = ref(false)
async function copyForRegister() {
  const lines = [
    `天梯分：${form.ladderScore ?? ''}`,
    `Rating：${form.rating ?? ''}`,
    `WE：${form.we ?? ''}`,
    `ADR：${form.adr ?? ''}`,
    `场次：${form.matches ?? ''}`,
    `胜率：${form.winrate ?? ''}`,
  ]
  try {
    await navigator.clipboard.writeText(lines.join('\n'))
    copied.value = true
    ElMessage.success('已复制，报名时可直接对照填写')
    setTimeout(() => (copied.value = false), 2000)
  } catch {
    ElMessage.error('复制失败，请手动记录')
  }
}
</script>

<template>
  <div class="calc-page">
    <h2>华为分计算器</h2>
    <p class="page-tip">
      输入本赛季战绩即可算出华为分。<strong>计算口径与「个人注册」完全一致</strong>，可以先用它估算，再去报名。<br />
      报名时这几项是必填的，算出来的分数会随报名一起提交给管理员审核。
    </p>

    <div class="calc-grid">
      <!-- 左：输入 -->
      <section class="panel">
        <h3>本赛季战绩</h3>

        <StatsGuide :stats="form" :default-open="false" />

        <div class="preset-bar">
          <span class="preset-label">填入示例：</span>
          <button
            v-for="p in presets"
            :key="p.label"
            class="preset-btn"
            type="button"
            @click="applyPreset(p)"
          >
            {{ p.label }}
          </button>
          <button class="preset-btn ghost" type="button" @click="reset">清空</button>
        </div>

        <el-form label-position="top">
          <el-form-item label="本赛季天梯分">
            <el-input-number
              v-model="form.ladderScore"
              :min="HUAWEI_LIMITS.ladderScore.min"
              :max="HUAWEI_LIMITS.ladderScore.max"
              :step="1"
              :precision="0"
              controls-position="right"
              placeholder="完美平台本赛季天梯分"
              style="width: 100%"
            />
            <div class="form-tip">
              S 段每颗星 +30 分，总分 = 2400 + 30 × 星数（例如 5 颗星填 2550）
            </div>
          </el-form-item>

          <el-form-item label="本赛季 Rating">
            <el-input-number
              v-model="form.rating"
              :min="HUAWEI_LIMITS.rating.min"
              :max="HUAWEI_LIMITS.rating.max"
              :step="0.01"
              :precision="2"
              controls-position="right"
              placeholder="如 1.25"
              style="width: 100%"
            />
          </el-form-item>

          <el-form-item label="本赛季 WE">
            <el-input-number
              v-model="form.we"
              :min="HUAWEI_LIMITS.we.min"
              :max="HUAWEI_LIMITS.we.max"
              :step="0.1"
              :precision="2"
              controls-position="right"
              placeholder="如 8"
              style="width: 100%"
            />
          </el-form-item>

          <el-form-item label="本赛季 ADR">
            <el-input-number
              v-model="form.adr"
              :min="HUAWEI_LIMITS.adr.min"
              :max="HUAWEI_LIMITS.adr.max"
              :step="0.1"
              :precision="1"
              controls-position="right"
              placeholder="如 95"
              style="width: 100%"
            />
          </el-form-item>

          <el-form-item label="本赛季场次">
            <el-input-number
              v-model="form.matches"
              :min="HUAWEI_LIMITS.matches.min"
              :max="HUAWEI_LIMITS.matches.max"
              :step="1"
              :precision="0"
              controls-position="right"
              placeholder="如 40"
              style="width: 100%"
            />
            <div class="form-tip">场次太少（少于 3 场）时修正项为负，分数会偏低</div>
          </el-form-item>

          <el-form-item label="本赛季胜率（%）">
            <el-input-number
              v-model="form.winrate"
              :min="HUAWEI_LIMITS.winrate.min"
              :max="HUAWEI_LIMITS.winrate.max"
              :step="0.1"
              :precision="1"
              controls-position="right"
              placeholder="如 55"
              style="width: 100%"
            />
            <div class="form-tip">
              报名时必填，但<strong>当前公式不计入胜率</strong>，填什么都不影响得分
            </div>
          </el-form-item>
        </el-form>
      </section>

      <!-- 右：结果 -->
      <section class="panel result-panel">
        <h3>计算结果</h3>

        <div v-if="result.ok" class="score-box">
          <div class="score-label">华为分</div>
          <div class="score-value">{{ result.score }}</div>
          <div v-if="lowMatches" class="score-warn">
            场次仅 {{ form.matches }} 场，修正项为负，所以分数偏低 —— 这是公式本身的特性，不是算错了。
          </div>
          <div class="score-actions">
            <el-button size="small" plain @click="copyForRegister">
              {{ copied ? '已复制' : '复制这组数据' }}
            </el-button>
            <el-button size="small" type="primary" @click="$router.push('/player/register')">
              去报名
            </el-button>
          </div>
        </div>

        <div v-else class="score-empty">
          <div class="empty-title">还差一点</div>
          <div class="empty-reason">{{ result.error }}</div>
        </div>

        <!-- 分项拆解 -->
        <div v-if="breakdown" class="breakdown">
          <h4>分项拆解</h4>
          <p class="breakdown-tip">华为分 = 以下五项相乘（胜率不参与计算）</p>
          <div
            v-for="b in breakdown"
            :key="b.label"
            class="bd-row"
            :class="{ negative: b.value < 0 }"
          >
            <div class="bd-main">
              <span class="bd-label">{{ b.label }}</span>
              <span class="bd-formula">{{ b.formula }}</span>
            </div>
            <span class="bd-value">{{ b.value.toFixed(4) }}</span>
          </div>
        </div>

        <div class="formula-note">
          <h4>公式</h4>
          <code>
            天梯分 × (天梯分 + 10000) ÷ 10000 × ((WE + 10) ÷ 20) × √Rating × ((ADR + 100) ÷ 200) × (1 − 3 ÷
            场次 ÷ 2)
          </code>
          <p class="note-text">
            结果保留两位小数。计算结果仅供参考，最终以提交报名后管理员审核确认的为准。
          </p>
        </div>
      </section>
    </div>
  </div>
</template>

<style scoped>
.calc-page {
  padding: 4px 0 32px;
}

.page-tip {
  margin: 0 0 18px;
  line-height: 1.8;
  font-size: 14px;
  color: var(--cs2-muted, #9aa4b2);
}

.page-tip strong {
  color: var(--cs2-text, #e8ecf2);
}

.calc-grid {
  display: grid;
  grid-template-columns: minmax(0, 1.1fr) minmax(0, 1fr);
  gap: 18px;
  align-items: start;
}

.panel {
  padding: 18px 20px;
  border-radius: 10px;
  background: var(--cs2-panel, #151a21);
  border: 1px solid var(--cs2-line, rgba(255, 255, 255, 0.08));
}

.panel h3 {
  margin: 0 0 14px;
  font-size: 16px;
  font-weight: 600;
}

.preset-bar {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 8px;
  margin-bottom: 18px;
}

.preset-label {
  font-size: 13px;
  color: var(--cs2-muted, #9aa4b2);
}

.preset-btn {
  padding: 5px 10px;
  border-radius: 6px;
  font-size: 12px;
  color: var(--cs2-text, #e8ecf2);
  background: var(--cs2-panel-2, #1c222b);
  border: 1px solid var(--cs2-line, rgba(255, 255, 255, 0.1));
  cursor: pointer;
  transition: border-color 0.15s, color 0.15s;
}

.preset-btn:hover {
  border-color: var(--cs2-primary, #d81e06);
  color: var(--cs2-primary, #d81e06);
}

.preset-btn.ghost {
  background: transparent;
  color: var(--cs2-muted, #9aa4b2);
}

.form-tip {
  margin-top: 6px;
  font-size: 12px;
  line-height: 1.6;
  color: var(--cs2-muted, #9aa4b2);
}

.form-tip strong {
  color: var(--cs2-text, #e8ecf2);
}

/* 结果 */
.result-panel {
  position: sticky;
  top: 84px;
}

.score-box,
.score-empty {
  padding: 20px;
  border-radius: 8px;
  text-align: center;
  background: var(--cs2-panel-2, #1c222b);
  border: 1px solid var(--cs2-line, rgba(255, 255, 255, 0.08));
}

.score-label {
  font-size: 13px;
  letter-spacing: 0.08em;
  color: var(--cs2-muted, #9aa4b2);
}

.score-value {
  margin: 6px 0 10px;
  font-size: 40px;
  font-weight: 700;
  line-height: 1.1;
  color: var(--cs2-primary, #d81e06);
  font-variant-numeric: tabular-nums;
}

.score-warn {
  margin: 0 0 12px;
  padding: 8px 10px;
  border-radius: 6px;
  font-size: 12px;
  line-height: 1.6;
  text-align: left;
  color: #ffb648;
  background: rgba(255, 182, 72, 0.1);
  border: 1px solid rgba(255, 182, 72, 0.25);
}

.score-actions {
  display: flex;
  justify-content: center;
  gap: 8px;
}

.empty-title {
  font-size: 16px;
  font-weight: 600;
  color: var(--cs2-text, #e8ecf2);
}

.empty-reason {
  margin-top: 6px;
  font-size: 13px;
  color: var(--cs2-muted, #9aa4b2);
}

/* 拆解 */
.breakdown {
  margin-top: 18px;
}

.breakdown h4,
.formula-note h4 {
  margin: 0 0 8px;
  font-size: 14px;
  font-weight: 600;
}

.breakdown-tip {
  margin: 0 0 10px;
  font-size: 12px;
  color: var(--cs2-muted, #9aa4b2);
}

.bd-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  padding: 8px 10px;
  margin-bottom: 6px;
  border-radius: 6px;
  background: var(--cs2-panel-2, #1c222b);
}

.bd-row.negative .bd-value {
  color: #ff6b6b;
}

.bd-main {
  display: flex;
  flex-direction: column;
  gap: 2px;
  min-width: 0;
}

.bd-label {
  font-size: 13px;
  color: var(--cs2-text, #e8ecf2);
}

.bd-formula {
  font-size: 11px;
  color: var(--cs2-muted, #9aa4b2);
}

.bd-value {
  font-size: 14px;
  font-weight: 600;
  font-variant-numeric: tabular-nums;
  color: var(--cs2-accent, #f5a623);
  white-space: nowrap;
}

.formula-note {
  margin-top: 18px;
  padding-top: 14px;
  border-top: 1px solid var(--cs2-line, rgba(255, 255, 255, 0.08));
}

.formula-note code {
  display: block;
  padding: 10px 12px;
  border-radius: 6px;
  font-size: 12px;
  line-height: 1.7;
  color: var(--cs2-text, #e8ecf2);
  background: var(--cs2-panel-2, #1c222b);
  word-break: break-word;
}

.note-text {
  margin: 8px 0 0;
  font-size: 12px;
  line-height: 1.6;
  color: var(--cs2-muted, #9aa4b2);
}

@media (max-width: 900px) {
  .calc-grid {
    grid-template-columns: minmax(0, 1fr);
  }

  .result-panel {
    position: static;
  }

  .score-value {
    font-size: 32px;
  }
}
</style>
