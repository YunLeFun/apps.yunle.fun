import { beforeEach, describe, expect, it, vi } from 'vitest'
import { useHomeScreen } from '../../app/composables/useHomeScreen'

const VALID_REV = 'a'.repeat(64)
const NEXT_REV = 'b'.repeat(64)
const FRESH_REV = 'c'.repeat(64)

function createMockAuth() {
  return {
    getSession: vi.fn(),
  }
}

function createMockUserStore(overrides: Record<string, any> = {}) {
  return {
    isLoggedIn: false,
    userInfo: { id: '', nickname: '', avatar: '' },
    login: vi.fn(),
    logout: vi.fn(),
    ...overrides,
  }
}

function createMockHomeScreenStore() {
  return {
    isEditMode: false,
    hasPendingChanges: false,
    isSyncing: false,
    cloudDocId: null as string | null,
    lastSyncAt: 0,
    installedApps: [{ appId: 'app-1' }],
    dockApps: [] as { appId: string }[],
    recentApps: [] as { appId: string, usedAt: number }[],
    installApp: vi.fn(),
    uninstallApp: vi.fn(),
    updateInstalledApps: vi.fn(),
    updateDockApps: vi.fn(),
    addRecentApp: vi.fn(),
    removeRecentApp: vi.fn(),
    enterEditMode: vi.fn(),
    exitEditMode: vi.fn(),
    markPendingChanges: vi.fn(),
    consumePendingChanges: vi.fn(() => false),
    restoreFromCloud: vi.fn(),
    resetCloudState: vi.fn(),
    getHomeScreenConfig: vi.fn(() => ({
      installedApps: [{ appId: 'app-1' }],
      dockApps: [],
      recentApps: [],
      updatedAt: 5000,
    })),
  }
}

function createMockSettingsStore(overrides: Record<string, any> = {}) {
  return {
    cloudSyncEnabled: true,
    cloudAutoSync: true,
    ...overrides,
  }
}

const mockGetSession = vi.fn()
vi.mock('../../app/composables/auth/useYunleAuthClient', () => ({
  useYunleAuthClient: () => ({
    getSession: mockGetSession,
  }),
}))

vi.mock('@vueuse/core', () => ({
  useDebounceFn: (fn: (...args: unknown[]) => unknown) => fn,
}))

const mockApi = vi.fn()
let mockUserStore: ReturnType<typeof createMockUserStore>
let mockHomeScreenStore: ReturnType<typeof createMockHomeScreenStore>
let mockSettingsStore: ReturnType<typeof createMockSettingsStore>

vi.stubGlobal('useNuxtApp', () => ({ $api: mockApi }))
vi.stubGlobal('useUserStore', () => mockUserStore)
vi.stubGlobal('useHomeScreenStore', () => mockHomeScreenStore)
vi.stubGlobal('useSettingsStore', () => mockSettingsStore)
vi.stubGlobal('useToast', () => ({
  showSuccess: vi.fn(),
  showError: vi.fn(),
  showWarning: vi.fn(),
  showInfo: vi.fn(),
}))

describe('useHomeScreen', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockUserStore = createMockUserStore()
    mockHomeScreenStore = createMockHomeScreenStore()
    mockSettingsStore = createMockSettingsStore()
    mockGetSession.mockResolvedValue({
      data: {
        session: {
          access_token: 'default-token',
          user: { id: 'user-123' },
        },
      },
      error: null,
    })
    void createMockAuth
  })

  describe('ensureAuthToken 与 loadFromCloud', () => {
    it('从 GET /api/home-screen 加载数据并恢复到 store', async () => {
      mockUserStore = createMockUserStore({ isLoggedIn: true, userInfo: { id: 'user-123' } })
      const remoteConfig = {
        installedApps: [{ appId: 'cloud-app' }],
        dockApps: [{ appId: 'dock-app' }],
        recentApps: [{ appId: 'recent-app', usedAt: 1000 }],
        updatedAt: 2000,
      }
      mockApi.mockResolvedValueOnce({
        schemaVersion: 1,
        revision: VALID_REV,
        configuration: remoteConfig,
      })

      const { loadFromCloud } = useHomeScreen()
      await loadFromCloud()

      expect(mockApi).toHaveBeenCalledWith('/api/home-screen', {
        method: 'GET',
        headers: { Authorization: 'Bearer default-token' },
      })
      expect(mockHomeScreenStore.restoreFromCloud).toHaveBeenCalledWith(
        remoteConfig,
        VALID_REV,
        false,
      )
    })

    it('session 恢复后将 uid 同步到 userStore', async () => {
      mockUserStore = createMockUserStore({ isLoggedIn: false, userInfo: { id: 'stale-user' } })
      mockGetSession.mockResolvedValue({
        data: { session: { access_token: 'token-xyz', user: { id: 'restored-uid' } } },
        error: null,
      })
      mockApi.mockResolvedValueOnce({
        schemaVersion: 1,
        revision: null,
        configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 0 },
      })

      const { loadFromCloud } = useHomeScreen()
      await loadFromCloud()

      expect(mockUserStore.login).toHaveBeenCalledWith('token-xyz', expect.objectContaining({
        id: 'restored-uid',
      }))
    })

    it('session 无效或异常时不调用 /api/home-screen', async () => {
      mockGetSession.mockResolvedValue({ data: { session: null }, error: null })
      const { loadFromCloud } = useHomeScreen()
      await loadFromCloud()
      expect(mockApi).not.toHaveBeenCalled()

      mockGetSession.mockRejectedValue(new Error('Network error'))
      await loadFromCloud()
      expect(mockApi).not.toHaveBeenCalled()
    })

    it('云端无文档（revision 为 null 且 updatedAt 为 0）时不覆盖本地 store', async () => {
      mockApi.mockResolvedValueOnce({
        schemaVersion: 1,
        revision: null,
        configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 0 },
      })

      const { loadFromCloud } = useHomeScreen()
      await loadFromCloud()

      expect(mockHomeScreenStore.restoreFromCloud).not.toHaveBeenCalled()
    })

    it('reloadForAccount 重置同步状态并强制覆盖加载', async () => {
      mockApi.mockResolvedValueOnce({
        schemaVersion: 1,
        revision: VALID_REV,
        configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 10 },
      })

      const { reloadForAccount } = useHomeScreen()
      await reloadForAccount()

      expect(mockHomeScreenStore.resetCloudState).toHaveBeenCalledOnce()
      expect(mockHomeScreenStore.restoreFromCloud).toHaveBeenCalledWith(
        expect.objectContaining({ updatedAt: 10 }),
        VALID_REV,
        true,
      )
    })
  })

  describe('syncToCloud', () => {
    beforeEach(() => {
      mockUserStore = createMockUserStore({ isLoggedIn: true, userInfo: { id: 'user-123' } })
    })

    it('已有合法 revision 时直接发起 PUT /api/home-screen 并更新 revision 和 lastSyncAt', async () => {
      mockHomeScreenStore.cloudDocId = VALID_REV
      mockApi.mockResolvedValueOnce({
        schemaVersion: 1,
        revision: NEXT_REV,
        configuration: { installedApps: [{ appId: 'app-1' }], dockApps: [], recentApps: [], updatedAt: 6000 },
      })

      const { syncToCloud } = useHomeScreen()
      await syncToCloud()

      expect(mockApi).toHaveBeenCalledWith('/api/home-screen', expect.objectContaining({
        method: 'PUT',
        headers: { Authorization: 'Bearer default-token' },
        body: expect.objectContaining({
          schemaVersion: 1,
          baseRevision: VALID_REV,
          mutationId: expect.any(String),
          configuration: {
            installedApps: [{ appId: 'app-1' }],
            dockApps: [],
            recentApps: [],
          },
        }),
      }))
      expect(mockHomeScreenStore.cloudDocId).toBe(NEXT_REV)
      expect(mockHomeScreenStore.lastSyncAt).toBe(6000)
      expect(mockHomeScreenStore.isSyncing).toBe(false)
    })

    it('无合法 revision 时先 GET /api/home-screen 获取当前 revision 再 PUT', async () => {
      mockHomeScreenStore.cloudDocId = null
      mockApi
        .mockResolvedValueOnce({
          schemaVersion: 1,
          revision: null,
          configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 0 },
        })
        .mockResolvedValueOnce({
          schemaVersion: 1,
          revision: NEXT_REV,
          configuration: { installedApps: [{ appId: 'app-1' }], dockApps: [], recentApps: [], updatedAt: 7000 },
        })

      const { syncToCloud } = useHomeScreen()
      await syncToCloud()

      expect(mockApi.mock.calls[0]?.[1]).toMatchObject({ method: 'GET' })
      expect(mockApi.mock.calls[1]?.[1]).toMatchObject({
        method: 'PUT',
        body: expect.objectContaining({ baseRevision: null }),
      })
      expect(mockHomeScreenStore.cloudDocId).toBe(NEXT_REV)
    })

    it('遇到 409 conflict 时重新拉取最新 revision 并重试一次 PUT', async () => {
      mockHomeScreenStore.cloudDocId = VALID_REV
      mockApi
        .mockRejectedValueOnce({ statusCode: 409 })
        .mockResolvedValueOnce({
          schemaVersion: 1,
          revision: FRESH_REV,
          configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 8000 },
        })
        .mockResolvedValueOnce({
          schemaVersion: 1,
          revision: NEXT_REV,
          configuration: { installedApps: [{ appId: 'app-1' }], dockApps: [], recentApps: [], updatedAt: 9000 },
        })

      const { syncToCloud } = useHomeScreen()
      await syncToCloud()

      expect(mockApi).toHaveBeenCalledTimes(3)
      expect(mockApi.mock.calls[2]?.[1]).toMatchObject({
        method: 'PUT',
        body: expect.objectContaining({ baseRevision: FRESH_REV }),
      })
      expect(mockHomeScreenStore.cloudDocId).toBe(NEXT_REV)
    })

    it('多个安装按钮同时请求同步时，写入保持串行', async () => {
      mockHomeScreenStore.cloudDocId = VALID_REV
      let releaseFirstPut!: () => void
      let notifyFirstPutStarted!: () => void
      const firstPutStarted = new Promise<void>((resolve) => {
        notifyFirstPutStarted = resolve
      })
      const firstPutGate = new Promise<void>((resolve) => {
        releaseFirstPut = resolve
      })
      let activePuts = 0
      let maxActivePuts = 0
      mockApi.mockImplementation(async () => {
        activePuts += 1
        maxActivePuts = Math.max(maxActivePuts, activePuts)
        if (mockApi.mock.calls.length === 1) {
          notifyFirstPutStarted()
          await firstPutGate
        }
        activePuts -= 1
        return {
          schemaVersion: 1,
          revision: NEXT_REV,
          configuration: { installedApps: [{ appId: 'app-1' }], dockApps: [], recentApps: [], updatedAt: 5000 },
        }
      })

      const firstSync = useHomeScreen().syncToCloud()
      await firstPutStarted
      const secondSync = useHomeScreen().syncToCloud()
      await Promise.resolve()

      expect(maxActivePuts).toBe(1)

      releaseFirstPut()
      await Promise.all([firstSync, secondSync])
      expect(maxActivePuts).toBe(1)
    })

    it('云同步关闭或未登录时不执行', async () => {
      mockSettingsStore.cloudSyncEnabled = false
      await useHomeScreen().syncToCloud()
      expect(mockApi).not.toHaveBeenCalled()

      mockSettingsStore.cloudSyncEnabled = true
      mockGetSession.mockResolvedValue({ data: { session: null }, error: null })
      await useHomeScreen().syncToCloud()
      expect(mockApi).not.toHaveBeenCalled()
    })

    it('请求异常时 isSyncing 恢复为 false', async () => {
      mockHomeScreenStore.cloudDocId = VALID_REV
      mockApi.mockRejectedValueOnce(new Error('500'))

      await useHomeScreen().syncToCloud()
      expect(mockHomeScreenStore.isSyncing).toBe(false)
    })
  })

  describe('autoSyncToCloud 与编辑模式', () => {
    beforeEach(() => {
      mockUserStore = createMockUserStore({ isLoggedIn: true, userInfo: { id: 'user-123' } })
      mockHomeScreenStore.cloudDocId = VALID_REV
      mockApi.mockResolvedValue({
        schemaVersion: 1,
        revision: NEXT_REV,
        configuration: { installedApps: [{ appId: 'app-1' }], dockApps: [], recentApps: [], updatedAt: 5000 },
      })
    })

    it('installApp / uninstallApp / updateOrder / updateDock / recordRecentUse 触发同步', async () => {
      const hs = useHomeScreen()
      await hs.installApp('app-x')
      expect(mockHomeScreenStore.installApp).toHaveBeenCalledWith('app-x')
      await hs.uninstallApp('app-1')
      expect(mockHomeScreenStore.uninstallApp).toHaveBeenCalledWith('app-1')
      await hs.updateOrder([{ appId: 'a' }])
      expect(mockHomeScreenStore.updateInstalledApps).toHaveBeenCalledWith([{ appId: 'a' }])
      await hs.updateDock([{ appId: 'd' }])
      expect(mockHomeScreenStore.updateDockApps).toHaveBeenCalledWith([{ appId: 'd' }])
      await hs.recordRecentUse('r')
      expect(mockHomeScreenStore.addRecentApp).toHaveBeenCalledWith('r')
    })

    it('编辑模式下仅标记 pendingChanges，退出编辑模式时同步一次', async () => {
      mockHomeScreenStore.isEditMode = true
      const { uninstallApp, finishEditing } = useHomeScreen()

      uninstallApp('app-1')
      uninstallApp('app-2')
      expect(mockHomeScreenStore.markPendingChanges).toHaveBeenCalledTimes(2)
      expect(mockApi).not.toHaveBeenCalled()

      mockHomeScreenStore.consumePendingChanges.mockReturnValue(true)
      mockHomeScreenStore.isEditMode = false
      finishEditing()

      await vi.waitFor(() => {
        expect(mockApi).toHaveBeenCalledTimes(1)
      })
    })
  })
})
