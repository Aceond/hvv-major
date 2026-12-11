<script setup lang="ts">
import { onMounted, reactive, ref, computed } from 'vue'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import type { EventItem } from '@/api/types'
import { listSignupEvents } from '@/api/event'
import { createTeam } from '@/api/registration'

const auth = useAuthStore()
const submitting = ref(false)
const done = ref(false)
/** 可自建队报名的赛事（队伍制度 = open） */
const events = ref<EventItem[]>([])
/** 报名中但采用选马制的赛事（用于提示为什么不能自建队） */
const draftEvents = ref<EventItem[]>([])
const eventsLoaded = ref(false)

const form = reactive({
  eventId: '',
  teamName: '',
  tag: '',
})

/** 选马制赛事下的说明文案 */
const draftTip = computed(
  () =>
    `报名中的赛事（${draftEvents.value.map((e) => e.name).join('、')}）由管理员分组分档并指定队长，队伍会自动创建。请先完成个人注册，等待管理员指定队长。`,
)

async function submit() {
  if (!auth.isLoggedIn) {
    ElMessage.warning('请先登录（演示模式可在登录页选择"以选手身份进入"）')
    return
  }
  if (!form.eventId) {
    ElMessage.warning('请选择报名的赛事')
    return
  }
  if (!form.teamName) {
    ElMessage.warning('请填写战队名称')
    return
  }
  if (form.tag && !/^[a-zA-Z0-9]+$/.test(form.tag)) {
    ElMessage.warning('战队 ID 仅限字母或数字')
    return
  }
  submitting.value = true
  try {
    const team = await createTeam(form.teamName, form.tag, form.eventId)
    if (!team) {
      ElMessage.error('创建失败')
      return
    }
    ElMessage.success(`战队已提交（${team.name}）`)
    done.value = true
  } finally {
    submitting.value = false
  }
}

onMounted(async () => {
  const all = await listSignupEvents()
  events.value = all.filter((e) => e.team_mode === 'open')
  draftEvents.value = all.filter((e) => e.team_mode !== 'open')
  eventsLoaded.value = true
  form.eventId = events.value[0]?.id ?? ''
})
</script>

<template>
  <div class="page-container">
    <h2 class="title">战队报名</h2>

    <!-- 提交成功 -->
    <el-result
      v-if="done"
      icon="success"
      title="报名已提交"
      sub-title="管理员将在后台为你的战队选择队员并审核，审核通过后战队将出现在赛程与积分榜中。"
    >
      <template #extra>
        <el-button type="primary" @click="$router.push({ name: 'home' })">返回首页</el-button>
      </template>
    </el-result>

    <!-- 注册表单 -->
    <el-card v-else class="register-card">
      <el-alert
        v-if="eventsLoaded && events.length === 0 && draftEvents.length > 0"
        type="warning"
        :closable="false"
        title="当前赛事采用选马制，不能自行建队"
        :description="draftTip"
        class="tip"
      >
        <template #default>
          <div class="tip-body">
            <p>{{ draftTip }}</p>
            <el-button size="small" type="primary" @click="$router.push({ name: 'player-register' })">
              去个人注册
            </el-button>
          </div>
        </template>
      </el-alert>
      <el-alert
        v-else-if="eventsLoaded && events.length === 0"
        type="warning"
        :closable="false"
        title="暂无可报名赛事"
        description="当前没有处于「报名中」状态的赛事，请联系管理员发布赛事后再来报名。"
        class="tip"
      />

      <el-form v-if="events.length > 0" label-width="90px">
        <el-form-item label="报名赛事">
          <el-select
            v-model="form.eventId"
            placeholder="选择本次报名的赛事"
            style="width: 100%"
            :disabled="events.length === 0"
          >
            <el-option
              v-for="e in events"
              :key="e.id"
              :label="`${e.name}${e.edition ? `（第 ${e.edition} 届）` : ''}`"
              :value="e.id"
            />
          </el-select>
        </el-form-item>
        <el-form-item label="战队名称">
          <el-input v-model="form.teamName" placeholder="例如：Nova Velocity" />
        </el-form-item>
        <el-form-item label="战队 ID">
          <el-input v-model="form.tag" placeholder="例如：NV11（字母或数字，长度不限）" />
        </el-form-item>
        <el-form-item>
          <el-button type="primary" :loading="submitting" @click="submit">提交报名</el-button>
        </el-form-item>
      </el-form>

      <el-alert
        v-if="events.length > 0"
        type="info"
        :closable="false"
        title="报名流程"
        description="先选择本次要参加的赛事，再填写战队信息提交报名（队长自动入队）。队员由管理员在后台「战队报名审核」中从已通过个人注册的选手中为你的战队选择，队员不少于 5 人后战队即可通过审核。"
      />
    </el-card>
  </div>
</template>

<style scoped>
.title {
  margin: 0 0 16px;
}

.register-card {
  max-width: 620px;
}

.tip {
  margin-bottom: 16px;
}

.tip-body {
  display: flex;
  flex-direction: column;
  align-items: flex-start;
  gap: 8px;
}

.tip-body p {
  margin: 0;
  line-height: 1.6;
}
</style>
