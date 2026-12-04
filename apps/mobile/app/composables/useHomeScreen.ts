import type { HomeScreenConfig, InstalledApp } from '~/types/homeScreen'
import { useDebounceFn } from '@vueuse/core'
import consola from 'consola'
import { useYunleAuthClient } from '~/composables/auth/useYunleAuthClient'

interface RemoteHomeScreenResponse {
  schemaVersion: number
  revision: string | null
  configuration: HomeScreenConfig
}

const REVISION_RE = /^[a-f0-9]{64}$/
let syncWriteQueue: Promise<void> = Promise.resolve()

function enqueueSyncWrite(task: () => Promise<void>): Promise<void> {
  const queuedTask = syncWriteQueue.then(task, task)
  syncWriteQueue = queuedTask.catch(() => {})
  return queuedTask
}

function generateMutationId(): string {
  if (typeof globalThis.crypto?.randomUUID === 'function')
    return globalThis.crypto.randomUUID()
  const bytes = new Uint8Array(16)
  if (typeof globalThis.crypto?.getRandomValues === 'function') {
    globalThis.crypto.getRandomValues(bytes)
  }
  else {
    bytes.forEach((_, idx) => {
      bytes[idx] = Math.floor(Math.random() * 256)
    })
  }
  bytes[6] = (bytes[6]! & 0x0F) | 0x40
  bytes[8] = (bytes[8]! & 0x3F) | 0x80
  const hex = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('')
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

function isConflictError(err: unknown): boolean {
  if (!err || typeof err !== 'object')
    return false
  const e = err as { status?: unknown, statusCode?: unknown, response?: { status?: unknown } }
  return e.status === 409 || e.statusCode === 409 || e.response?.status === 409
}

function normalizeRevision(value: string | null | undefined): string | null {
  return typeof value === 'string' && REVISION_RE.test(value) ? value : null
}

/**
 * Home Screen 数据管理 composable
 * 通过 `/api/home-screen` BFF 接口进行云端同步
 */
export function useHomeScreen() {
  const { $api } = useNuxtApp()
  const auth = useYunleAuthClient()
  const homeScreenStore = useHomeScreenStore()
  const settingsStore = useSettingsStore()
  const userStore = useUserStore()
  const { showError } = useToast()

  /**
   * 确保当前 OIDC 会话有效，返回 Bearer access_token
   */
  async function ensureAuthToken(): Promise<string | null> {
    try {
      const { data, error } = await auth.getSession()
      if (error || !data?.session?.access_token)
        return null

      const token = data.session.access_token
      const uid = data.session.user?.id || userStore.userInfo?.id
      if (uid && userStore.userInfo?.id !== uid) {
        userStore.login(token, {
          ...userStore.userInfo,
          id: uid,
          nickname: userStore.userInfo?.nickname || '',
          avatar: userStore.userInfo?.avatar || '',
        })
      }
      return token
    }
    catch {
      return null
    }
  }

  /**
   * 从云端加载 Home Screen 数据
   *
   * @param force 强制覆盖本地（切换账号时使用）
   */
  async function loadFromCloud(force = false) {
    const token = await ensureAuthToken()
    if (!token)
      return

    try {
      const remote = await $api<RemoteHomeScreenResponse>('/api/home-screen', {
        method: 'GET',
        headers: { Authorization: `Bearer ${token}` },
      })

      if (remote && (remote.revision || (remote.configuration?.updatedAt ?? 0) > 0)) {
        const config = remote.configuration
        homeScreenStore.restoreFromCloud({
          installedApps: config.installedApps || [],
          dockApps: config.dockApps || [],
          recentApps: config.recentApps || [],
          updatedAt: config.updatedAt || 0,
        }, remote.revision || '', force)
      }
    }
    catch (e) {
      consola.error('[HomeScreen] loadFromCloud failed:', e)
      showError('云端数据加载失败，请检查网络')
    }
  }

  /**
   * 切换账号后重新加载云端数据
   */
  async function reloadForAccount() {
    homeScreenStore.resetCloudState()
    await loadFromCloud(true)
  }

  async function resolveBaseRevision(token: string): Promise<string | null> {
    const current = normalizeRevision(homeScreenStore.cloudDocId)
    if (current)
      return current
    const remote = await $api<RemoteHomeScreenResponse>('/api/home-screen', {
      method: 'GET',
      headers: { Authorization: `Bearer ${token}` },
    })
    const revision = normalizeRevision(remote?.revision)
    if (revision)
      homeScreenStore.cloudDocId = revision
    return revision
  }

  async function writeHomeScreen(
    token: string,
    baseRevision: string | null,
    config: HomeScreenConfig,
  ): Promise<RemoteHomeScreenResponse> {
    return await $api<RemoteHomeScreenResponse>('/api/home-screen', {
      method: 'PUT',
      headers: { Authorization: `Bearer ${token}` },
      body: {
        schemaVersion: 1,
        baseRevision,
        mutationId: generateMutationId(),
        configuration: {
          installedApps: config.installedApps.map(a => ({ appId: a.appId })),
          dockApps: config.dockApps.map(a => ({ appId: a.appId })),
          recentApps: config.recentApps.map(a => ({ appId: a.appId, usedAt: a.usedAt })),
        },
      },
    })
  }

  /** 同步到云端（防抖 500ms），受云同步总开关控制 */
  async function performCloudSync() {
    if (!settingsStore.cloudSyncEnabled)
      return

    const token = await ensureAuthToken()
    if (!token)
      return

    homeScreenStore.isSyncing = true
    const config = homeScreenStore.getHomeScreenConfig()

    try {
      const baseRevision = await resolveBaseRevision(token)
      let response: RemoteHomeScreenResponse
      try {
        response = await writeHomeScreen(token, baseRevision, config)
      }
      catch (err) {
        if (!isConflictError(err))
          throw err
        const latest = await $api<RemoteHomeScreenResponse>('/api/home-screen', {
          method: 'GET',
          headers: { Authorization: `Bearer ${token}` },
        })
        const freshRevision = normalizeRevision(latest?.revision)
        homeScreenStore.cloudDocId = freshRevision
        response = await writeHomeScreen(token, freshRevision, config)
      }

      if (response?.revision !== undefined)
        homeScreenStore.cloudDocId = response.revision
      homeScreenStore.lastSyncAt = response?.configuration?.updatedAt || config.updatedAt
    }
    catch (e) {
      consola.error('[HomeScreen] syncToCloud failed:', e)
      showError('云同步失败，变更已保存在本地')
    }
    finally {
      homeScreenStore.isSyncing = false
    }
  }

  const syncToCloud = useDebounceFn(
    () => enqueueSyncWrite(performCloudSync),
    500,
  )

  /** 自动同步：编辑模式下延迟到退出时批量同步 */
  function autoSyncToCloud() {
    if (!settingsStore.cloudSyncEnabled || !settingsStore.cloudAutoSync)
      return
    if (homeScreenStore.isEditMode) {
      homeScreenStore.markPendingChanges()
      return
    }
    syncToCloud()
  }

  /** 完成编辑：退出编辑模式，若有待同步变更则批量同步 */
  function finishEditing() {
    const hadPending = homeScreenStore.consumePendingChanges()
    homeScreenStore.exitEditMode()
    if (hadPending)
      autoSyncToCloud()
  }

  /** 安装应用并自动同步 */
  function installApp(appId: string) {
    homeScreenStore.installApp(appId)
    autoSyncToCloud()
  }

  /** 卸载应用并自动同步 */
  function uninstallApp(appId: string) {
    homeScreenStore.uninstallApp(appId)
    autoSyncToCloud()
  }

  /** 更新 Home Screen 排序并自动同步 */
  function updateOrder(apps: InstalledApp[]) {
    homeScreenStore.updateInstalledApps(apps)
    autoSyncToCloud()
  }

  /** 更新 Dock 并自动同步 */
  function updateDock(apps: InstalledApp[]) {
    homeScreenStore.updateDockApps(apps)
    autoSyncToCloud()
  }

  /** 记录最近使用并自动同步 */
  function recordRecentUse(appId: string) {
    homeScreenStore.addRecentApp(appId)
    autoSyncToCloud()
  }

  /** 从最近使用中移除并自动同步 */
  function removeRecentApp(appId: string) {
    homeScreenStore.removeRecentApp(appId)
    autoSyncToCloud()
  }

  return {
    loadFromCloud,
    reloadForAccount,
    syncToCloud,
    installApp,
    uninstallApp,
    updateOrder,
    updateDock,
    recordRecentUse,
    removeRecentApp,
    finishEditing,
  }
}
