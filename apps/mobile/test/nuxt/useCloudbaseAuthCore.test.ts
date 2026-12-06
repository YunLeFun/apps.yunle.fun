import { mockNuxtImport } from '@nuxt/test-utils/runtime'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { SESSION_RECOVERY_WINDOW_MS } from '~/utils/auth-session'

const TOKEN_EXPIRY_KEY = 'ylf_token_expiry'

const getSession = vi.fn()
const setSession = vi.fn()
const clearSession = vi.fn()
const startLogin = vi.fn()
const completeCallback = vi.fn()
const redirectToLogout = vi.fn()

mockNuxtImport('useYunleAuthClient', () => () => ({
  getSession,
  setSession,
  clearSession,
  signOut: clearSession,
  startLogin,
  completeCallback,
  redirectToLogout,
}))

const storeState = { token: '' }
const storeLogin = vi.fn((token: string) => {
  storeState.token = token
})
const storeLogout = vi.fn(() => {
  storeState.token = ''
})

mockNuxtImport('useUserStore', () => () => ({
  get accessToken() {
    return storeState.token
  },
  get isLoggedIn() {
    return !!storeState.token
  },
  get userInfo() {
    return { nickname: 'tester', avatar: '' }
  },
  login: storeLogin,
  logout: storeLogout,
}))

mockNuxtImport('useToast', () => () => ({
  showSuccess: vi.fn(),
  showError: vi.fn(),
  showInfo: vi.fn(),
}))

/** 模拟"本地缓存已登录 + access_token 已过期"的状态 */
function setLoggedInWithExpiredToken(expiredAgoMs = 1000) {
  storeState.token = 'stale-token'
  localStorage.setItem(TOKEN_EXPIRY_KEY, String(Date.now() - expiredAgoMs))
}

beforeAll(async () => {
  await useRouter().isReady()
  await import('~/pages/tabs/home.vue')
})

beforeEach(() => {
  vi.clearAllMocks()
  localStorage.clear()
  storeState.token = ''
  const nuxtApp = useNuxtApp() as unknown as Record<string, unknown>
  nuxtApp._cloudbaseAuthCore = undefined
})

afterEach(() => {
  vi.unstubAllGlobals()
})

describe('updateUserInfo 联系方式写入守卫与 account-api 资料更新', () => {
  it('拒绝通过 updateUserInfo 修改 phone/email', async () => {
    const core = useCloudbaseAuthCore()
    const fetchMock = vi.fn()
    vi.stubGlobal('fetch', fetchMock)

    for (const params of [{ nickname: 'tester', email: 'a@b.c' }, { nickname: 'tester', phone: '13800000000' }])
      expect(await core.updateUserInfo(params as { nickname?: string })).toBe(false)

    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('通过广州 account-api 更新昵称与简介并刷新用户资料', async () => {
    getSession.mockResolvedValue({
      data: { session: { access_token: 'oidc-jwt', refresh_token: 'ref-1', expires_at: Date.now() + 3600_000, expires_in: 3600 } },
      error: null,
    })
    const fetchMock = vi.fn()
      .mockResolvedValueOnce(new Response(JSON.stringify({ ok: true }), { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({ sub: 'uid-1', name: 'New Nick', picture: '' }), { status: 200 }))
      .mockResolvedValueOnce(new Response(JSON.stringify({ profile: { nickname: 'New Nick', description: 'bio' } }), { status: 200 }))
    vi.stubGlobal('fetch', fetchMock)

    const core = useCloudbaseAuthCore()
    await expect(core.updateUserInfo({ nickname: 'New Nick', description: 'bio' })).resolves.toBe(true)

    expect(fetchMock.mock.calls[0]?.[0]).toBe('https://api.yunle.fun/v1/account/profiles/me')
    const init = fetchMock.mock.calls[0]?.[1] as RequestInit
    expect(init.method).toBe('PATCH')
    expect(JSON.parse(String(init.body))).toEqual({
      nickname: 'New Nick',
      description: 'bio',
    })
    expect(fetchMock.mock.calls[2]?.[0]).toBe('https://api.yunle.fun/v1/account/profiles?userId=uid-1')
    const profileInit = fetchMock.mock.calls[2]?.[1] as RequestInit
    expect(profileInit.method).toBe('GET')
    expect(profileInit.headers).toBeUndefined()
    expect(core.user.value?.nickname).toBe('New Nick')
    expect(core.user.value?.description).toBe('bio')
  })
})

describe('ensureValidToken 凭证失效自动登出', () => {
  it('refresh token 失效（invalid_grant）→ 清除登录态', async () => {
    setLoggedInWithExpiredToken()
    getSession.mockResolvedValue({
      data: null,
      error: { category: 'INVALID_CREDENTIALS', status: 'invalid_grant', message: 'refresh token expired' },
    })

    const { ensureValidToken } = useCloudbaseAuthCore()
    await expect(ensureValidToken()).resolves.toBe(false)

    expect(clearSession).toHaveBeenCalled()
    expect(storeLogout).toHaveBeenCalled()
    expect(localStorage.getItem(TOKEN_EXPIRY_KEY)).toBeNull()
  })

  it('网络异常 → 保留登录态稍后重试', async () => {
    setLoggedInWithExpiredToken()
    getSession.mockResolvedValue({
      data: null,
      error: { category: 'SERVICE_ERROR', status: 'unreachable', message: 'Failed to fetch' },
    })

    const { ensureValidToken } = useCloudbaseAuthCore()
    await expect(ensureValidToken()).resolves.toBe(false)

    expect(storeLogout).not.toHaveBeenCalled()
    expect(storeState.token).toBe('stale-token')
  })

  it('无错误但无会话（本地凭证丢失）→ 清除登录态', async () => {
    setLoggedInWithExpiredToken()
    getSession.mockResolvedValue({ data: { session: null }, error: null })

    const { ensureValidToken } = useCloudbaseAuthCore()
    await expect(ensureValidToken()).resolves.toBe(false)

    expect(storeLogout).toHaveBeenCalled()
  })

  it('本地记录未过期时默认跳过刷新，force 时强制真刷（401 回归）', async () => {
    storeState.token = 'stale-token'
    localStorage.setItem(TOKEN_EXPIRY_KEY, String(Date.now() + 60 * 60 * 1000))
    getSession.mockResolvedValue({
      data: { session: { access_token: 'fresh-token', expires_in: 7200, expires_at: Date.now() + 7200_000 } },
      error: null,
    })

    const { ensureValidToken } = useCloudbaseAuthCore()

    await expect(ensureValidToken()).resolves.toBe(true)
    expect(getSession).not.toHaveBeenCalled()

    await expect(ensureValidToken({ force: true })).resolves.toBe(true)
    expect(getSession).toHaveBeenCalledWith({ force: true })
    expect(storeLogin).toHaveBeenCalledWith('fresh-token', expect.anything())
    expect(Number(localStorage.getItem(TOKEN_EXPIRY_KEY))).toBeGreaterThan(Date.now())
  })

  it('并发调用共享同一次刷新（单例 + 刷新锁，防 refresh_token 轮换竞态）', async () => {
    setLoggedInWithExpiredToken()
    let resolveSession: (value: unknown) => void
    getSession.mockReturnValue(new Promise((resolve) => {
      resolveSession = resolve
    }))

    const coreA = useCloudbaseAuthCore()
    const coreB = useCloudbaseAuthCore()
    const pending = Promise.all([coreA.ensureValidToken(), coreB.ensureValidToken()])

    resolveSession!({
      data: { session: { access_token: 'fresh-token', expires_in: 7200, expires_at: Date.now() + 7200_000 } },
      error: null,
    })
    await expect(pending).resolves.toEqual([true, true])
    expect(getSession).toHaveBeenCalledTimes(1)
  })

  it('临时失败但过期超出恢复窗口（refresh_token 必死）→ 升级为登出', async () => {
    storeState.token = 'stale-token'
    localStorage.setItem(
      TOKEN_EXPIRY_KEY,
      String(Date.now() - SESSION_RECOVERY_WINDOW_MS - 60 * 1000),
    )
    getSession.mockRejectedValue(new TypeError('Failed to fetch'))

    const { ensureValidToken } = useCloudbaseAuthCore()
    await expect(ensureValidToken()).resolves.toBe(false)

    expect(storeLogout).toHaveBeenCalled()
  })
})

describe('checkAuthStatus 启动时悬空登录态清理', () => {
  it('会话确已失效 → 清除登录态（启动路径回归）', async () => {
    setLoggedInWithExpiredToken()
    getSession.mockResolvedValue({
      data: null,
      error: { category: 'INVALID_CREDENTIALS', status: 'invalid_grant' },
    })

    const { checkAuthStatus } = useCloudbaseAuthCore()
    await checkAuthStatus()

    expect(storeLogout).toHaveBeenCalled()
  })

  it('刷新临时失败 → 保留登录态', async () => {
    setLoggedInWithExpiredToken()
    getSession.mockResolvedValue({
      data: null,
      error: { category: 'SERVICE_ERROR', status: 'unreachable' },
    })

    const { checkAuthStatus } = useCloudbaseAuthCore()
    await checkAuthStatus()

    expect(storeLogout).not.toHaveBeenCalled()
    expect(storeState.token).toBe('stale-token')
  })

  it('本地凭证丢失但业务缓存仍显示已登录（悬空态）→ 清除登录态', async () => {
    storeState.token = 'stale-token'
    getSession.mockResolvedValue({ data: { session: null }, error: null })

    const { checkAuthStatus } = useCloudbaseAuthCore()
    await checkAuthStatus()

    expect(storeLogout).toHaveBeenCalled()
  })

  it('本地凭证丢失且本就未登录 → 保持未登录，不触发清理', async () => {
    getSession.mockResolvedValue({ data: { session: null }, error: null })

    const { checkAuthStatus } = useCloudbaseAuthCore()
    await checkAuthStatus()

    expect(storeLogout).not.toHaveBeenCalled()
  })

  it('会话有效 → 拉取 OIDC userinfo 并同步用户到 store', async () => {
    getSession.mockResolvedValue({
      data: { session: { access_token: 'fresh-token', refresh_token: 'ref-1', expires_in: 7200, expires_at: Date.now() + 7200_000 } },
      error: null,
    })
    vi.stubGlobal('fetch', vi.fn(async (url: string) => {
      if (url.endsWith('/oauth2/userinfo')) {
        return new Response(JSON.stringify({ sub: 'uid-1', name: 'tester', email: 'uid-1@phone.auth.invalid', phone_number: '13800000000', picture: '' }), { status: 200 })
      }
      return new Response('{}', { status: 404 })
    }))

    const { checkAuthStatus, user } = useCloudbaseAuthCore()
    await checkAuthStatus()

    expect(Number(localStorage.getItem(TOKEN_EXPIRY_KEY))).toBeGreaterThan(Date.now())
    expect(storeLogin).toHaveBeenCalledWith('fresh-token', expect.objectContaining({ id: 'uid-1', email: null, phone: '13800000000' }))
    expect(user.value?.id).toBe('uid-1')
  })
})

describe('fetchUser 临时故障不清登录态', () => {
  it('获取用户资料网络异常 → 保留登录态', async () => {
    storeState.token = 'stale-token'
    getSession.mockResolvedValue({
      data: { session: { access_token: 'fresh-token', expires_in: 7200 } },
      error: null,
    })
    vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new TypeError('Failed to fetch')))

    const { fetchUser } = useCloudbaseAuthCore()
    await expect(fetchUser()).resolves.toBeNull()

    expect(storeLogout).not.toHaveBeenCalled()
  })

  it('会话失效 → 完整清除登录态（cookie/镜像一并清）', async () => {
    storeState.token = 'stale-token'
    getSession.mockResolvedValue({
      data: null,
      error: { category: 'INVALID_CREDENTIALS', status: 'invalid_grant' },
    })

    const { fetchUser } = useCloudbaseAuthCore()
    await expect(fetchUser()).resolves.toBeNull()

    expect(storeLogout).toHaveBeenCalled()
  })

  it('logout 清理本地状态并跳转 auth.yunle.fun/logout', async () => {
    const { logout } = useCloudbaseAuthCore()
    await logout()

    expect(clearSession).toHaveBeenCalledOnce()
    expect(storeLogout).toHaveBeenCalledOnce()
    expect(redirectToLogout).toHaveBeenCalledWith('/login')
  })
})
