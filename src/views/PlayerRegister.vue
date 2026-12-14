<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { useRoute } from 'vue-router'
import { ElMessage, type UploadFile, type UploadUserFile } from 'element-plus'
import { Plus } from '@element-plus/icons-vue'
import { useAuthStore } from '@/stores/auth'
import type { ApplicationStatus, EmploymentStatus, EventItem, PlayerApplication } from '@/api/types'
import { CS2_RANKS } from '@/api/types'
import { listSignupEvents } from '@/api/event'
import { calcHuaweiScore, listMyPlayerApplication, submitPlayerApplication } from '@/api/registration'
import StatsGuide from '@/components/StatsGuide.vue'

const auth = useAuthStore()
const route = useRoute()
const saving = ref(false)
/** 指向右栏 StatsGuide，用它打开指引视频（弹窗只维护一份） */
const guideRef = ref<InstanceType<typeof StatsGuide> | null>(null)
const status = ref<ApplicationStatus | null>(null)
const events = ref<EventItem[]>([])
const eventsLoaded = ref(false)

const form = reactive({
  eventId: '',
  pwUsername: '',
  steamId: '',
  displayName: '',
  highestRank: '',
  /** 最高赛季（即最高段位那个赛季）的 Rating，独立填写，仅作审核参考，不参与华为分计算 */
  highestRating: null as number | null,
  employmentStatus: 'employed' as EmploymentStatus,
  location: '',
  employeeNo: '',
  ladderScore: null as number | null,
  seasonRating: null as number | null,
  seasonWe: null as number | null,
  seasonAdr: null as number | null,
  seasonMatches: null as number | null,
  seasonWinrate: null as number | null,
})

/** 本赛季战绩是否已填全（用于实时计算华为分） */
const seasonComplete = computed(() => {
  return (
    form.ladderScore != null &&
    form.seasonRating != null &&
    form.seasonWe != null &&
    form.seasonAdr != null &&
    form.seasonMatches != null &&
    form.seasonWinrate != null
  )
})

/** 实时华为分（六项都填了才计算，否则显示占位） */
const huaweiScore = computed(() => {
  if (!seasonComplete.value) return null
  return calcHuaweiScore({
    ladderScore: form.ladderScore!,
    rating: form.seasonRating!,
    we: form.seasonWe!,
    adr: form.seasonAdr!,
    matches: form.seasonMatches!,
    winrate: form.seasonWinrate!,
  })
})

/** 传给 StatsGuide 算软预警（只提示，不拦截提交） */
const guideStats = computed(() => ({
  ladderScore: form.ladderScore,
  rating: form.seasonRating,
  we: form.seasonWe,
  adr: form.seasonAdr,
  matches: form.seasonMatches,
  winrate: form.seasonWinrate,
}))

const fileList = ref<UploadUserFile[]>([])
const screenshots = ref<string[]>([])
// 截图放大预览
const previewVisible = ref(false)
const previewIndex = ref(0)

function readAsDataUrl(file: File): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result as string)
    reader.onerror = () => reject(new Error('读取失败'))
    reader.readAsDataURL(file)
  })
}

/**
 * 客户端压缩图片（自适应）：初始 1024px / 0.62 质量，若单张仍过大则逐级缩小。
 * 平衡清晰度与网关限制：单张压缩后 < ~65KB（90_000 字符，约 1.37 倍换算），
 * 5 张总提交体 < ~400KB，避免图片多时总请求体过大被网络/网关拦截
 * （表现为 TypeError: Failed to fetch、无 CORS 头）。
 */
async function compressImage(file: File): Promise<string> {
  let maxSide = 1024
  let quality = 0.62
  for (let i = 0; i < 6; i++) {
    const dataUrl = await scaleImage(file, maxSide, quality)
    // data URL 字符数约等于字节数的 1.37 倍，按单张 < ~65KB 控制
    if (dataUrl.length < 90_000 || maxSide <= 320) return dataUrl
    maxSide = Math.round(maxSide * 0.75)
    quality = Math.max(0.4, quality - 0.06)
  }
  return scaleImage(file, 320, 0.4)
}

function scaleImage(file: File, maxSide: number, quality: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const img = new Image()
    const url = URL.createObjectURL(file)
    img.onload = () => {
      try {
        const scale = Math.min(1, maxSide / Math.max(img.naturalWidth, img.naturalHeight))
        const w = Math.max(1, Math.round(img.naturalWidth * scale))
        const h = Math.max(1, Math.round(img.naturalHeight * scale))
        const canvas = document.createElement('canvas')
        canvas.width = w
        canvas.height = h
        const ctx = canvas.getContext('2d')
        if (!ctx) throw new Error('canvas 不可用')
        ctx.drawImage(img, 0, 0, w, h)
        URL.revokeObjectURL(url)
        resolve(canvas.toDataURL('image/jpeg', quality))
      } catch (e) {
        URL.revokeObjectURL(url)
        reject(e)
      }
    }
    img.onerror = () => {
      URL.revokeObjectURL(url)
      reject(new Error('图片解析失败'))
    }
    img.src = url
  })
}

/** 版本号：防止一次多选多张时多次异步读取交错覆盖结果 */
let fileReadSeq = 0

async function handleFiles(files: UploadFile[]) {
  const seq = ++fileReadSeq
  fileList.value = files
  const urls: string[] = []
  for (const f of files) {
    if (!f.raw) continue
    try {
      urls.push(await compressImage(f.raw))
    } catch {
      try {
        urls.push(await readAsDataUrl(f.raw)) // 压缩失败则用原图
      } catch {
        // 图片读取/压缩失败：跳过该张，不报错、不拦截提交（后台没截图可联系选手补）
      }
    }
  }
  // 只保留最后一次读取结果，避免较早的异步读取晚返回时覆盖新选择
  if (seq === fileReadSeq) screenshots.value = urls
}

function onUploadChange(_file: UploadFile, files: UploadFile[]) {
  handleFiles(files)
}

function onUploadRemove(_file: UploadFile, files: UploadFile[]) {
  handleFiles(files)
}

/** 点击缩略图放大按钮：定位到对应截图并打开全屏查看器 */
function onPreview(file: UploadFile) {
  const idx = fileList.value.findIndex((f) => f.uid === file.uid)
  previewIndex.value = idx >= 0 ? idx : 0
  previewVisible.value = true
}

async function submit() {
  if (!auth.isLoggedIn) {
    ElMessage.warning('请先登录（演示模式可在登录页选择"以选手身份进入"）')
    return
  }
  if (!form.eventId) {
    ElMessage.warning('请选择报名的赛事')
    return
  }
  if (!form.displayName.trim()) {
    ElMessage.warning('请填写选手姓名')
    return
  }
  if (!form.pwUsername) {
    ElMessage.warning('请填写完美 ID')
    return
  }
  if (!/^\d{17}$/.test(form.steamId.trim())) {
    ElMessage.warning('请填写 17 位数字的 Steam64 位 ID')
    return
  }
  if (form.employmentStatus === 'employed' && !form.location.trim()) {
    ElMessage.warning('在职状态请填写驻地')
    return
  }
  if (form.employmentStatus === 'employed' && !form.employeeNo.trim()) {
    ElMessage.warning('在职状态请填写工号')
    return
  }
  // 本赛季战绩（强制填写，用于计算华为分）
  if (form.ladderScore == null || form.ladderScore <= 0) {
    ElMessage.warning('请填写本赛季天梯分')
    return
  }
  if (form.seasonRating == null || form.seasonRating <= 0) {
    ElMessage.warning('请填写本赛季 rating')
    return
  }
  if (form.seasonWe == null || form.seasonWe < 0) {
    ElMessage.warning('请填写本赛季 WE')
    return
  }
  if (form.seasonAdr == null || form.seasonAdr < 0) {
    ElMessage.warning('请填写本赛季 ADR')
    return
  }
  if (form.seasonMatches == null || form.seasonMatches < 2) {
    ElMessage.warning('请填写本赛季场次（至少 2 场）')
    return
  }
  if (form.seasonWinrate == null || form.seasonWinrate < 0 || form.seasonWinrate > 100) {
    ElMessage.warning('请填写本赛季胜率（0~100）')
    return
  }
  // 赛季截图为选传：数量不限，没传或上传失败都不拦截，后台审核时可联系选手补充
  saving.value = true
  try {
    const app = await submitPlayerApplication(
      form.pwUsername,
      form.displayName,
      form.eventId,
      screenshots.value,
      {
        status: form.employmentStatus,
        location: form.employmentStatus === 'employed' ? form.location : null,
        employeeNo: form.employmentStatus === 'employed' ? form.employeeNo : null,
      },
      form.highestRank,
      // 独立的最高赛季 Rating（审核参考），与下方算华为分用的赛季 Rating 是两个值
      form.highestRating,
      form.steamId,
      {
        ladderScore: form.ladderScore!,
        rating: form.seasonRating!,
        we: form.seasonWe!,
        adr: form.seasonAdr!,
        matches: form.seasonMatches!,
        winrate: form.seasonWinrate!,
      },
    )
    if (!app) {
      ElMessage.error('提交失败，请稍后重试')
      return
    }
    status.value = app.status ?? 'pending'
    if (app.status === 'approved') {
      ElMessage.success('本次仅补齐了先前空缺的信息，且你此前已通过审核，已自动通过，可前往战队报名')
    } else {
      ElMessage.success('注册申请已提交，等待管理员审核')
    }
  } catch (e: any) {
    ElMessage.error(e.message || '提交失败')
  } finally {
    saving.value = false
  }
}

/** 把报名记录回显到表单与状态 */
function applyApp(app: PlayerApplication | null) {
  if (!app) {
    status.value = null
    return
  }
  status.value = app.status
  form.eventId = app.event_id ?? form.eventId
  form.pwUsername = app.pw_username
  form.steamId = app.steam_id ?? ''
  form.displayName = app.display_name ?? ''
  form.highestRank = app.highest_rank ?? ''
  form.highestRating = app.highest_rating ?? null
  form.employmentStatus = app.employment_status ?? 'employed'
  form.location = app.location ?? ''
  form.employeeNo = app.employee_no ?? ''
  form.ladderScore = app.ladder_score ?? null
  form.seasonRating = app.season_rating ?? null
  form.seasonWe = app.season_we ?? null
  form.seasonAdr = app.season_adr ?? null
  form.seasonMatches = app.season_matches ?? null
  form.seasonWinrate = app.season_winrate ?? null
}

/** 按赛事重新加载「我的报名状态」（不传 eventId 时按当前选中赛事） */
async function loadMyApp(eventId?: string) {
  if (!auth.isLoggedIn) return
  const app = await listMyPlayerApplication(eventId ?? (form.eventId || undefined))
  applyApp(app)
}

/** 切换报名赛事：重置赛事相关字段与状态，再按新赛事加载报名记录 */
function onEventChange(eventId: string) {
  form.eventId = eventId
  status.value = null
  form.steamId = ''
  form.highestRank = ''
  form.highestRating = null
  form.location = ''
  form.employeeNo = ''
  form.ladderScore = null
  form.seasonRating = null
  form.seasonWe = null
  form.seasonAdr = null
  form.seasonMatches = null
  form.seasonWinrate = null
  screenshots.value = []
  fileList.value = []
  loadMyApp(eventId)
}

onMounted(async () => {
  events.value = await listSignupEvents()
  eventsLoaded.value = true
  // 站内信「重新填写报名」带 event 参数时预选对应赛事
  const wanted = String(route.query.event ?? '')
  form.eventId = (wanted && events.value.some((e) => e.id === wanted))
    ? wanted
    : events.value[0]?.id ?? ''
  form.pwUsername = auth.profile?.pw_username ?? ''
  form.displayName = auth.profile?.nickname ?? ''
  await loadMyApp(form.eventId)
})
</script>

<template>
  <div class="page-container">
    <h2 class="title">个人选手注册</h2>

    <div class="calc-entry">
      <span>不确定华为分怎么算？</span>
      <el-button size="small" plain @click="$router.push('/huawei-calc')">
        打开华为分计算器
      </el-button>
      <el-button size="small" type="primary" plain @click="guideRef?.openVideo()">
        看视频指引（1 分钟）
      </el-button>
    </div>

    <el-steps :active="status === 'approved' ? 2 : 1" align-center class="steps">
      <el-step title="提交注册申请" />
      <el-step title="管理员审核" />
      <el-step title="加入战队（队长选人）" />
    </el-steps>

    <div class="register-layout">
      <el-card class="register-card">
      <el-alert
        v-if="status === 'pending'"
        type="warning"
        :closable="false"
        title="申请审核中"
        description="你的注册申请已提交，请等待管理员审核。审核通过后即可被队长选入战队。"
        class="tip"
      />
      <el-alert
        v-else-if="status === 'approved'"
        type="success"
        :closable="false"
        title="注册已通过"
        description="你的个人选手注册已通过审核，可前往「战队报名」由队长选入战队。"
        class="tip"
      />
      <el-alert
        v-else-if="status === 'rejected'"
        type="error"
        :closable="false"
        title="申请未通过"
        description="你的注册申请未通过审核，请核对完美 ID 后重新提交。"
        class="tip"
      />

      <el-alert
        type="info"
        :closable="false"
        title="注册流程"
        description="选择要报名的赛事，填写选手姓名、完美 ID（完美对战平台用户名）、Steam64 位 ID 与在职状态（在职需填驻地和工号），并按下方要求上传「最近三个已结束赛季中最高分赛季的战绩截图」和「天梯赛季段位/分数走势图」，提交后由管理员审核。审核通过后进入该赛事选手池（以选手姓名展示），队长创建战队时将从池中选择队员；每人只能加入一支战队。"
        class="tip"
      />

      <el-alert
        v-if="eventsLoaded && events.length === 0"
        type="warning"
        :closable="false"
        title="暂无可报名赛事"
        description="当前没有处于「报名中」状态的赛事，请联系管理员发布赛事后再来报名。"
        class="tip"
      />

      <el-form label-width="124px" class="form">
        <el-form-item label="账号邮箱">
          <el-input :model-value="auth.user?.email ?? '-'" disabled />
        </el-form-item>
        <el-form-item label="报名赛事">
          <el-select
            v-model="form.eventId"
            placeholder="选择本次报名的赛事"
            style="width: 100%"
            :disabled="events.length === 0"
            @change="onEventChange"
          >
            <el-option
              v-for="e in events"
              :key="e.id"
              :label="`${e.name}${e.edition ? `（第 ${e.edition} 届）` : ''}`"
              :value="e.id"
            />
          </el-select>
          <div class="form-tip">赛事一届一届举办，请选择本次要参加的赛事</div>
        </el-form-item>
        <el-form-item label="选手姓名">
          <el-input
            v-model="form.displayName"
            placeholder="真实姓名，如 张伟"
            maxlength="20"
          />
          <div class="form-tip">审核通过后将以该姓名展示在选手池中，供队长选人</div>
        </el-form-item>
        <el-form-item label="在职状态">
          <el-radio-group v-model="form.employmentStatus">
            <el-radio-button value="employed">在职</el-radio-button>
            <el-radio-button value="unemployed">离职</el-radio-button>
          </el-radio-group>
        </el-form-item>
        <el-form-item v-if="form.employmentStatus === 'employed'" label="驻地">
          <el-input v-model="form.location" placeholder="当前工作驻地，如 上海" maxlength="50" />
        </el-form-item>
        <el-form-item v-if="form.employmentStatus === 'employed'" label="工号">
          <el-input v-model="form.employeeNo" placeholder="员工工号，如 HVV001234" maxlength="30" />
          <div class="form-tip">在职选手需提供驻地与工号，供后台核验</div>
        </el-form-item>
        <el-form-item label="完美 ID">
          <el-input
            v-model="form.pwUsername"
            placeholder="完美对战平台的用户名，如 yanlong"
          />
          <div class="form-tip">后台将按此用户名记录选手数据</div>
        </el-form-item>
        <el-form-item label="Steam64 ID">
          <el-input
            v-model="form.steamId"
            placeholder="17 位数字，如 76561198000000000"
            maxlength="17"
          />
          <div class="form-tip">Steam 个人资料页 URL 中 /profiles/ 后面的 17 位数字</div>
        </el-form-item>
        <el-form-item label="最高段位">
          <el-select
            v-model="form.highestRank"
            clearable
            placeholder="选择您达到过的最高段位（可选）"
            style="width: 100%"
          >
            <el-option v-for="r in CS2_RANKS" :key="r" :label="r" :value="r" />
          </el-select>
          <div class="form-tip">您达到过的最高段位，仅供管理员审核参考，最终以核验战绩截图后确认的为准</div>
        </el-form-item>
        <el-form-item label="最高赛季 Rating">
          <el-input-number
            v-model="form.highestRating"
            :min="0"
            :max="10"
            :precision="2"
            :step="0.1"
            controls-position="right"
            placeholder="最高段位那个赛季的 Rating"
            style="width: 100%"
          />
          <div class="form-tip">
            与上方最高段位同一赛季的 Rating（如 1.85），仅作审核参考，<b>不参与华为分计算</b>；
            华为分用的是下方的本赛季战绩
          </div>
        </el-form-item>
        <el-form-item label="本赛季天梯分">
          <el-input-number
            v-model="form.ladderScore"
            :min="0"
            :step="1"
            :precision="0"
            controls-position="right"
            placeholder="完美平台本赛季天梯分"
            style="width: 100%"
          />
          <div class="form-tip">
            完美对战平台本赛季天梯分（必填，用于计算华为分）。<br />
            S 段每颗星 +30 分，总分 = 2400 + 30 × 星数（例如 5 颗星填 2550）
          </div>
        </el-form-item>
        <el-form-item label="本赛季 Rating">
          <el-input-number
            v-model="form.seasonRating"
            :min="0"
            :step="0.01"
            :precision="2"
            controls-position="right"
            placeholder="本赛季 rating"
            style="width: 100%"
          />
          <div class="form-tip">填写本赛季（用于计算华为分）的 Rating，如 1.25</div>
        </el-form-item>
        <el-form-item label="本赛季 WE">
          <el-input-number
            v-model="form.seasonWe"
            :min="0"
            :step="0.1"
            :precision="2"
            controls-position="right"
            placeholder="本赛季 WE"
            style="width: 100%"
          />
        </el-form-item>
        <el-form-item label="本赛季 ADR">
          <el-input-number
            v-model="form.seasonAdr"
            :min="0"
            :step="0.1"
            :precision="1"
            controls-position="right"
            placeholder="本赛季 ADR"
            style="width: 100%"
          />
        </el-form-item>
        <el-form-item label="本赛季场次">
          <el-input-number
            v-model="form.seasonMatches"
            :min="0"
            :step="1"
            :precision="0"
            controls-position="right"
            placeholder="本赛季场次"
            style="width: 100%"
          />
        </el-form-item>
        <el-form-item label="本赛季胜率">
          <el-input-number
            v-model="form.seasonWinrate"
            :min="0"
            :max="100"
            :step="0.1"
            :precision="1"
            controls-position="right"
            placeholder="本赛季胜率（0~100）"
            style="width: 100%"
          />
          <div class="form-tip">胜率以百分数填写，如 55.3 表示 55.3%</div>
        </el-form-item>
        <el-form-item v-if="huaweiScore != null" label="华为分">
          <div class="huawei-score">{{ huaweiScore }}</div>
          <div class="form-tip">根据本赛季战绩自动计算，提交后随报名一并保存</div>
        </el-form-item>
        <el-form-item label="赛季截图">
          <div class="upload-wrap">
            <div class="screenshot-guide">
              <p class="guide-title">上传要求（审核必需）</p>
              <ol class="guide-list">
                <li>
                  <b>最高分赛季战绩截图</b>：在<b>最近三个已结束赛季</b>（<b>不含当前新赛季</b>）中，找到你分数最高的那一个赛季，上传该赛季的数据截图。截图需能看到赛季名称、段位、天梯分 / Rating、WE、ADR、场次与胜率。
                </li>
                <li>
                  <b>天梯走势图</b>：上传完美对战平台「赛季段位 / 分数走势」截图，需能看到赛季区间与分数变化曲线，用于核对段位与分数走势。
                </li>
                <li>
                  <b>其他赛季截图（选传）</b>：若其余两个赛季也有战绩截图，可一并上传，便于管理员交叉核对。
                </li>
              </ol>
              <p class="guide-note">支持 JPG / PNG，可一次框选多张；点击缩略图可放大核对。截图缺失或信息不全会影响审核进度。</p>
            </div>
            <el-upload
              v-model:file-list="fileList"
              :auto-upload="false"
              list-type="picture-card"
              multiple
              accept="image/*"
              :on-change="onUploadChange"
              :on-remove="onUploadRemove"
              :on-preview="onPreview"
            >
              <el-icon><Plus /></el-icon>
            </el-upload>
            <div class="form-tip">
              已上传 {{ fileList.length }} 张；点击缩略图可放大查看，可继续追加其他赛季截图
            </div>
          </div>
        </el-form-item>
        <el-form-item>
          <el-button type="primary" :loading="saving" :disabled="status === 'pending'" @click="submit">
            {{ status === 'approved' ? '重新提交申请' : '提交注册申请' }}
          </el-button>
          <el-button @click="$router.push({ name: 'register' })">去创建战队</el-button>
        </el-form-item>
      </el-form>
    </el-card>

    <!-- 右栏：数值对照图（窄屏时回到表单上方，单列显示） -->
    <aside class="guide-aside">
      <StatsGuide ref="guideRef" :stats="guideStats" :show-video="false" />
    </aside>
    </div>

    <!-- 截图放大查看器 -->
    <el-image-viewer
      v-if="previewVisible"
      :url-list="screenshots"
      :initial-index="previewIndex"
      teleported
      @close="previewVisible = false"
    />
  </div>
</template>

<style scoped>
.title {
  margin: 0 0 16px;
}

.calc-entry {
  display: flex;
  align-items: center;
  flex-wrap: wrap;
  gap: 10px;
  margin-bottom: 16px;
  font-size: 13px;
  color: var(--cs2-muted, #9aa4b2);
}

.steps {
  margin-bottom: 24px;
}

.register-layout {
  display: grid;
  grid-template-columns: minmax(0, 620px) minmax(0, 1fr);
  gap: 24px;
  align-items: start;
}

.register-card {
  max-width: 620px;
}

/* 右栏跟随滚动：对着图填表时图不能滚出视野，超高时栏内自滚 */
.guide-aside {
  position: sticky;
  top: 84px;
  max-height: calc(100vh - 104px);
  overflow-y: auto;
}

@media (max-width: 1080px) {
  .register-layout {
    grid-template-columns: minmax(0, 1fr);
  }

  .guide-aside {
    position: static;
    max-height: none;
    overflow: visible;
    /* 单列时指引回到表单上方，先看图再填表 */
    order: -1;
  }
}

.tip {
  margin-bottom: 16px;
}

.form-tip {
  font-size: 11px;
  line-height: 1.45;
  color: var(--cs2-text-muted);
}

/* ---------------------------------------------------------------
 * 表单改成「报名指引视频」里的紧凑格式：细行、标签右对齐、聚焦行整体高亮。
 * 视频和真实页长得一样，选手照着视频做才不会认错框。
 * --------------------------------------------------------------- */
.form :deep(.el-form-item) {
  margin-bottom: 8px;
}

.form :deep(.el-form-item__label) {
  height: 30px;
  line-height: 30px;
  padding-right: 14px;
  font-size: 13px;
  font-weight: 400;
  color: var(--cs2-text-muted);
}

.form :deep(.el-form-item__content) {
  line-height: 30px;
}

/* 控件占满整行，说明文字整体落到下一行（EP 的内容区是 flex，不锁宽度会并排） */
.form :deep(.el-input),
.form :deep(.el-select),
.form :deep(.el-input-number) {
  width: 100%;
}

.form .form-tip {
  flex: 0 0 100%;
  width: 100%;
}

.form :deep(.el-input__wrapper),
.form :deep(.el-select__wrapper) {
  min-height: 30px;
  padding: 0 10px;
  background: var(--ui-surface-3, #1e2531);
  border-radius: 2px;
  box-shadow: 0 0 0 1px var(--ui-border-strong, #3b4658) inset;
}

.form :deep(.el-input__inner) {
  height: 28px;
  line-height: 28px;
  font-size: 13px;
}

/* 数字框默认居中，改成和视频一致左对齐 */
.form :deep(.el-input-number .el-input__inner) {
  text-align: left;
}

.form :deep(.el-input.is-disabled .el-input__wrapper) {
  background: var(--ui-surface-2, #171c26);
}

/* 数字框：右侧加减按钮压成两枚小钮 */
.form :deep(.el-input-number.is-controls-right .el-input__wrapper) {
  padding-right: 32px;
}

.form :deep(.el-input-number__decrease),
.form :deep(.el-input-number__increase) {
  width: 28px;
  height: 15px;
  line-height: 15px;
}

.form :deep(.el-radio-button__inner) {
  height: 30px;
  padding: 0 18px;
  font-size: 13px;
  line-height: 28px;
  border-radius: 2px;
}

/* 聚焦行：标签变橙加粗 + 输入框橙边光晕 */
.form :deep(.el-form-item:focus-within .el-form-item__label) {
  font-weight: 700;
  color: var(--ui-primary);
}

.form :deep(.el-form-item:focus-within .el-input__wrapper),
.form :deep(.el-form-item:focus-within .el-select__wrapper) {
  box-shadow: 0 0 0 1px var(--ui-primary) inset, 0 0 0 2px rgba(255, 176, 32, 0.25);
}

.huawei-score {
  font-size: 22px;
  font-weight: 700;
  color: var(--cs2-primary, #d81e06);
}

.upload-wrap {
  width: 100%;
}

.screenshot-guide {
  padding: 14px 16px;
  margin-bottom: 14px;
  border: 1px solid var(--cs2-border-strong);
  border-left: 3px solid var(--cs2-accent);
  background: var(--cs2-panel-2);
}

.guide-title {
  margin: 0 0 8px;
  font-size: 13px;
  font-weight: 800;
  letter-spacing: 0.04em;
  color: var(--cs2-accent);
}

.guide-list {
  margin: 0;
  padding-left: 20px;
  font-size: 12px;
  line-height: 1.75;
  color: var(--cs2-text-regular, #c6ccd8);
}

.guide-list li {
  margin-bottom: 6px;
}

.guide-list b {
  color: var(--cs2-text);
}

.guide-note {
  margin: 8px 0 0;
  font-size: 12px;
  color: var(--cs2-text-muted);
}
</style>
