// 华为分计算器逻辑测试：直接测 src/api/registration.ts 的真实实现（不手抄副本）。
// 用法：node scripts/test_huawei_calc.mjs
import { build } from 'esbuild'
import { writeFileSync, unlinkSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
import { resolve } from 'node:path'

const tmp = resolve('scripts/.huawei_calc_bundle.mjs')
const r = await build({
  stdin: {
    contents: `export { calcHuaweiScore, safeCalcHuaweiScore, checkPlausibility, HUAWEI_LIMITS, PLAUSIBLE_RANGES } from './src/api/registration.ts'`,
    resolveDir: process.cwd(),
  },
  bundle: true,
  format: 'esm',
  platform: 'neutral',
  write: false,
  logLevel: 'error',
  external: ['@supabase/supabase-js'],
  // registration.ts 间接 import 了 lib/supabase，其中读 import.meta.env（Vite 注入）。
  // Node 下没有 import.meta.env，这里垫一个空对象让模块能加载；被测的三个导出不依赖它。
  define: { 'import.meta.env': '{}' },
})
writeFileSync(tmp, r.outputFiles[0].text)
const { calcHuaweiScore, safeCalcHuaweiScore, checkPlausibility, HUAWEI_LIMITS, PLAUSIBLE_RANGES } =
  await import(pathToFileURL(tmp).href)
unlinkSync(tmp)

let pass = 0
let fail = 0
const check = (name, cond, detail = '') => {
  if (cond) {
    pass++
    console.log('PASS', name)
  } else {
    fail++
    console.log('FAIL', name, detail)
  }
}

const good = { ladderScore: 2550, rating: 1.25, we: 8, adr: 95, matches: 40, winrate: 55 }

// 1. 正常值 + 与报名流程口径一致
const r1 = safeCalcHuaweiScore(good)
check('正常值可算', r1.ok && r1.score === 3021.95, JSON.stringify(r1))
check('与 calcHuaweiScore 口径一致', r1.score === calcHuaweiScore(good))

// 2. 边界：任何输入都不得产生 Infinity / NaN（公式本身会）
for (const [name, patch] of [
  ['场次=0', { matches: 0 }],
  ['rating<0', { rating: -1 }],
  ['rating=0', { rating: 0 }],
  ['天梯分负', { ladderScore: -100 }],
  ['WE负', { we: -50 }],
  ['ADR负', { adr: -10 }],
  ['胜率超100', { winrate: 101 }],
  ['场次=1', { matches: 1 }],
  ['场次=2', { matches: 2 }],
  ['场次=3', { matches: 3 }],
]) {
  const res = safeCalcHuaweiScore({ ...good, ...patch })
  const finite = res.score === null || Number.isFinite(res.score)
  check(`${name} 不产生非有限数`, finite, JSON.stringify(res))
}

// 3. 缺失项给出可读原因，而不是抛异常
check('全空给出原因', !safeCalcHuaweiScore({}).ok && /请填写/.test(safeCalcHuaweiScore({}).error))
check('缺一项指出是哪项', /场次/.test(safeCalcHuaweiScore({ ...good, matches: null }).error))
check(
  'null 不抛异常',
  (() => {
    try {
      safeCalcHuaweiScore({ ladderScore: null })
      return true
    } catch {
      return false
    }
  })(),
)

// 4. 场次 1~2 时修正项为负：照实算，不擅自"修正"（否则与报名流程对不上）
const neg = safeCalcHuaweiScore({ ...good, matches: 1 })
check('场次=1 照实算负分', neg.ok && neg.score < 0 && Number.isFinite(neg.score), JSON.stringify(neg))

// 5. 胜率不参与计算（与报名流程一致，页面文案也这么写）
check(
  '胜率不影响得分',
  safeCalcHuaweiScore({ ...good, winrate: 0 }).score ===
    safeCalcHuaweiScore({ ...good, winrate: 100 }).score,
)

// 6. 上限值仍有限
const big = safeCalcHuaweiScore({
  ladderScore: 100000,
  rating: 10,
  we: 100,
  adr: 500,
  matches: 10000,
  winrate: 100,
})
check('上限值仍有限', big.ok && Number.isFinite(big.score), JSON.stringify(big))

// 7. 范围常量自洽（min < max，场次下限为 1）
check(
  'LIMITS 自洽',
  Object.values(HUAWEI_LIMITS).every((l) => l.min < l.max) && HUAWEI_LIMITS.matches.min === 1,
)

// 8. 软预警：真实截图里的数据（ac 2026-12-13 个人主页）不该有任何提示
//    天梯当前 1765 / WE 胜魁评价 12.0 / Rating Pro 1.48 / 赛季场次 7 / 胜率 71% / ADR 103
const real = { ladderScore: 1765, rating: 1.48, we: 12.0, adr: 103, matches: 7, winrate: 71 }
check('真实截图数据零误报', checkPlausibility(real).length === 0, JSON.stringify(checkPlausibility(real)))

// 9. 预警只提示不拦截：calcHuaweiScore 照样能算出有限值
//    （safeCalcHuaweiScore 的硬上限是另一回事 —— 报名表单不走它，只做必填与负数校验）
for (const [name, patch] of [
  ['ADR 填成总伤害', { adr: 241332 }],
  ['胜率填成小数', { winrate: 0.71 }],
  ['Rating 填成百分制', { rating: 148 }],
  ['天梯分离谱', { ladderScore: 99999 }],
]) {
  const s = { ...real, ...patch }
  const warns = checkPlausibility(s)
  const score = calcHuaweiScore(s)
  check(
    `${name} 有提示但仍可算`,
    warns.length > 0 && Number.isFinite(score),
    JSON.stringify({ warns, score }),
  )
}

// 10. 具体拦截到点：ADR 量级错要指名道姓说清
const adrWarn = checkPlausibility({ ...real, adr: 5000 })
check('ADR 量级错有专门提示', adrWarn.some((w) => w.field === 'adr' && /场均伤害/.test(w.message)))

const wrWarn = checkPlausibility({ ...real, winrate: 0.71 })
check('胜率小数提示给出正确值', wrWarn.some((w) => w.field === 'winrate' && /71/.test(w.message)))

// 11. 场次与胜率自相矛盾：1 场不可能有 71% 胜率（至少要 100/71 ≈ 2 场）
const conflict = checkPlausibility({ ...real, matches: 1, winrate: 71 })
check('场次配不上胜率有提示', conflict.some((w) => w.field === 'matches'))

// 12. 未填的项不提示（必填校验归表单管）
check('未填项不提示', checkPlausibility({}).length === 0)
check(
  '部分填写只提示填了的',
  checkPlausibility({ adr: 5000 }).every((w) => w.field === 'adr'),
)

// 13. 非数字不炸
check(
  'NaN 不抛异常',
  (() => {
    try {
      checkPlausibility({ ladderScore: NaN, adr: NaN, rating: NaN })
      return true
    } catch {
      return false
    }
  })(),
)

// 14. 合理范围比硬限制宽松或相等（否则会拦掉硬限制内的合法值）
check(
  'PLAUSIBLE 不比 LIMITS 严',
  Object.keys(PLAUSIBLE_RANGES).every((k) => {
    const p = PLAUSIBLE_RANGES[k]
    const l = HUAWEI_LIMITS[k]
    return p.min >= l.min && p.max <= l.max
  }),
)

console.log(`\n${fail === 0 ? '全部通过' : '有失败'}（${pass} 项）`)
process.exit(fail === 0 ? 0 : 1)
