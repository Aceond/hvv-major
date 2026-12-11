// 站内信数据访问层
// 真实环境：消息由服务端触发器在报名审核状态变化时写入，客户端只读自己的 + 标记已读。
// 演示模式（未配置 Supabase）：内存存储，便于本地预览流程。
import { supabase, isSupabaseConfigured } from '@/lib/supabase'

export type NotificationType = 'application_approved' | 'application_rejected' | 'info'

export interface NotificationItem {
  id: string
  user_id: string
  type: NotificationType
  title: string
  body: string | null
  event_id: string | null
  application_id: string | null
  is_read: boolean
  created_at: string
}

// 演示模式内存消息（刷新后清空，仅用于预览交互）
const demoNotifications: NotificationItem[] = [
  {
    id: 'nt-demo-rejected',
    user_id: 'demo-player',
    type: 'application_rejected',
    title: '报名审核未通过',
    body: '你提交的「HVV MAJOR 12」个人选手报名未通过审核。请检查报名信息与赛季截图是否符合要求，然后点击消息中的「重新填写报名」再次提交。',
    event_id: null,
    application_id: 'app-demo',
    is_read: false,
    created_at: new Date(Date.now() - 3600_000).toISOString(),
  },
  {
    id: 'nt-demo-approved',
    user_id: 'demo-player',
    type: 'application_approved',
    title: '报名审核通过',
    body: '你提交的「HWCS MAJOR 12」个人选手报名已通过审核，已进入选手池。队长创建战队时可在此选手池中选择你。',
    event_id: null,
    application_id: 'app-demo-2',
    is_read: true,
    created_at: new Date(Date.now() - 86400_000).toISOString(),
  },
]

/** 演示模式：模拟审核后写入一条消息（真实环境由数据库触发器完成） */
export function demoPushNotification(n: Omit<NotificationItem, 'id' | 'is_read' | 'created_at'>) {
  demoNotifications.unshift({
    ...n,
    id: `nt-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`,
    is_read: false,
    created_at: new Date().toISOString(),
  })
}

/** 当前用户的消息列表（最新在前） */
export async function listNotifications(): Promise<NotificationItem[]> {
  if (!isSupabaseConfigured || !supabase) return [...demoNotifications]
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return []
  const { data, error } = await supabase
    .from('notifications')
    .select('*')
    .eq('user_id', user.id)
    .order('created_at', { ascending: false })
  if (error) throw error
  return (data as NotificationItem[]) ?? []
}

/** 未读消息数量（顶栏角标用） */
export async function countUnreadNotifications(): Promise<number> {
  if (!isSupabaseConfigured || !supabase) return demoNotifications.filter((n) => !n.is_read).length
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return 0
  const { count, error } = await supabase
    .from('notifications')
    .select('id', { count: 'exact', head: true })
    .eq('user_id', user.id)
    .eq('is_read', false)
  if (error) throw error
  return count ?? 0
}

/** 标记单条已读 */
export async function markNotificationRead(id: string): Promise<void> {
  if (!isSupabaseConfigured || !supabase) {
    const n = demoNotifications.find((x) => x.id === id)
    if (n) n.is_read = true
    return
  }
  const { error } = await supabase
    .from('notifications')
    .update({ is_read: true })
    .eq('id', id)
  if (error) throw error
}

/** 全部标记已读 */
export async function markAllNotificationsRead(): Promise<void> {
  if (!isSupabaseConfigured || !supabase) {
    demoNotifications.forEach((n) => { n.is_read = true })
    return
  }
  const { data: { user } } = await supabase.auth.getUser()
  if (!user) return
  const { error } = await supabase
    .from('notifications')
    .update({ is_read: true })
    .eq('user_id', user.id)
    .eq('is_read', false)
  if (error) throw error
}
