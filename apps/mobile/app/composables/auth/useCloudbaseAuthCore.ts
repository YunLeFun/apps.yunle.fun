/**
 * YunLeFun ID OIDC Auth 核心状态管理
 */
import type { CloudbaseUser, YlfUserInfo } from '@yunlefun/auth'
import { getErrorMessage } from '@yunlefun/auth'
import { classifyAuthError, isBeyondSessionRecovery, serializeAuthError } from '~/utils/auth-session'
import { fetchOidcUserInfo, isPlaceholderAuthEmail } from '~/utils/yunle-oidc'
import { useYunleAuthClient } from './useYunleAuthClient'

/** Token 过期时间存储 key */
const TOKEN_EXPIRY_KEY = 'ylf_token_expiry'
/** 提前刷新的时间余量（毫秒），提前 5 分钟刷新 */
const REFRESH_AHEAD_MS = 5 * 60 * 1000
const DEFAULT_AUTH_ORIGIN = 'https://auth.yunle.fun'
const DEFAULT_FINANCE_ORIGIN = 'https://api.yunle.fun'

/**
 * 刷新结果三态：
 * - ok：刷新成功，持有有效 token
 * - invalid：refresh token 确已失效/撤销，需要重新登录
 * - transient：临时失败（网络不可达、超时、服务端 5xx 等），应保留登录态稍后重试
 */
type RefreshResult = 'ok' | 'invalid' | 'transient'

interface AccountProfilePayload {
  login?: string | null
  nickname?: string | null
  avatar?: string | null
  description?: string | null
}

/**
 * 单例：刷新锁、user 状态都必须全局唯一。
 * 多实例会导致并发 getSession 触发 refresh_token 轮换竞态。
 */
export function useCloudbaseAuthCore() {
  const nuxtApp = useNuxtApp()
  const cached = nuxtApp._cloudbaseAuthCore as ReturnType<typeof createCloudbaseAuthCore> | undefined
  if (cached)
    return cached

  const core = createCloudbaseAuthCore()
  nuxtApp._cloudbaseAuthCore = core
  return core
}

function resolveOrigin(raw: unknown, fallback: string): string {
  const value = typeof raw === 'string' ? raw.trim().replace(/\/+$/, '') : ''
  return value || fallback
}

function createCloudbaseAuthCore() {
  const auth = useYunleAuthClient()
  const config = useRuntimeConfig().public
  const router = useRouter()
  const toast = useToast()
  const userStore = useUserStore()

  const authOrigin = resolveOrigin(config.authOrigin, DEFAULT_AUTH_ORIGIN)
  const financeOrigin = resolveOrigin(config.financeOrigin, DEFAULT_FINANCE_ORIGIN)

  const user = ref<CloudbaseUser | null>(null)
  const loading = ref(false)
  const error = ref<string | null>(null)
  const isAuthenticated = computed(() => !!user.value)

  /** 是否正在刷新 token（防止并发刷新） */
  let refreshingPromise: Promise<RefreshResult> | null = null

  const clearAuth = () => {
    user.value = null
    error.value = null
    if (import.meta.client) {
      localStorage.removeItem(TOKEN_EXPIRY_KEY)
    }
  }

  /**
   * 凭证确已失效：同时清除内存态与业务登录态。
   */
  const invalidateAuth = (stage: string, err?: unknown) => {
    if (userStore.isLoggedIn || user.value)
      console.warn(`[Auth] ${stage}: 登录凭证已失效，清除登录态`, err ? serializeAuthError(err) : '')
    auth.clearSession()
    clearAuth()
    userStore.logout()
  }

  /**
   * 保存 token 过期时间到 localStorage
   */
  const saveTokenExpiry = (expiresAtOrIn?: { expiresAt?: number, expiresIn?: number }) => {
    if (!import.meta.client)
      return
    const expiresAt = typeof expiresAtOrIn?.expiresAt === 'number' && Number.isFinite(expiresAtOrIn.expiresAt)
      ? expiresAtOrIn.expiresAt
      : Date.now() + (expiresAtOrIn?.expiresIn || 7200) * 1000
    localStorage.setItem(TOKEN_EXPIRY_KEY, String(expiresAt))
  }

  /**
   * 获取 token 过期时间戳
   */
  const getTokenExpiry = (): number => {
    if (!import.meta.client)
      return 0
    const raw = localStorage.getItem(TOKEN_EXPIRY_KEY)
    return raw ? Number(raw) : 0
  }

  /**
   * 检查 token 是否即将过期或已过期
   */
  const isTokenExpiringSoon = (): boolean => {
    const expiry = getTokenExpiry()
    if (!expiry)
      return true
    return Date.now() >= expiry - REFRESH_AHEAD_MS
  }

  /**
   * 将 CloudbaseUser 同步到 Pinia userStore
   */
  const syncToStore = (cbUser: CloudbaseUser, accessToken: string) => {
    const info: YlfUserInfo = {
      id: cbUser.id,
      login: cbUser.login,
      email: cbUser.email,
      phone: cbUser.phone,
      avatar: cbUser.avatar || '',
      nickname: cbUser.nickname || '',
      hasPassword: cbUser.hasPassword,
      providers: cbUser.providers,
    }
    userStore.login(accessToken, info)
  }

  /**
   * 刷新 session（通过 YunLeFun ID OIDC refresh_token 机制）
   */
  const refreshSessionDetailed = async (opts: { force?: boolean } = {}): Promise<RefreshResult> => {
    if (refreshingPromise)
      return refreshingPromise

    refreshingPromise = (async () => {
      try {
        const { data, error: sessionError } = await auth.getSession({ force: opts.force })
        if (sessionError) {
          const kind = classifyAuthError(sessionError)
          console.warn(`[Auth] 刷新 session 失败(${kind}):`, JSON.stringify(serializeAuthError(sessionError)))
          return kind
        }
        if (!data?.session?.access_token) {
          console.warn('[Auth] 无可用会话，需要重新登录')
          return 'invalid'
        }
        saveTokenExpiry({
          expiresAt: data.session.expires_at,
          expiresIn: data.session.expires_in,
        })
        if (user.value) {
          syncToStore(user.value, data.session.access_token)
        }
        else {
          userStore.login(data.session.access_token, userStore.userInfo)
        }
        return 'ok'
      }
      catch (err) {
        console.error('[Auth] 刷新 session 异常:', JSON.stringify(serializeAuthError(err)))
        return classifyAuthError(err)
      }
      finally {
        refreshingPromise = null
      }
    })()

    return refreshingPromise
  }

  /** 刷新 session，返回是否刷新成功 */
  const refreshSession = async (): Promise<boolean> =>
    (await refreshSessionDetailed()) === 'ok'

  const isExpiredBeyondRecovery = () => isBeyondSessionRecovery(getTokenExpiry())

  /**
   * 确保当前持有有效的 access_token
   */
  const ensureValidToken = async (opts: { force?: boolean } = {}): Promise<boolean> => {
    if (!import.meta.client)
      return false

    if (!opts.force && !isTokenExpiringSoon()) {
      return true
    }

    console.warn('[Auth] Token 即将过期或已过期，尝试刷新...')
    const result = await refreshSessionDetailed(opts)
    if (result === 'invalid')
      invalidateAuth('ensureValidToken')
    else if (result === 'transient' && isExpiredBeyondRecovery())
      invalidateAuth('ensureValidToken', new Error('token 过期已超出 refresh_token 有效期'))
    return result === 'ok'
  }

  async function fetchBestEffortProfile(userId: string, accessToken: string): Promise<AccountProfilePayload | null> {
    try {
      const response = await fetch(`${financeOrigin}/account-api`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'authorization': `Bearer ${accessToken}`,
        },
        body: JSON.stringify({ action: 'getProfile', userId }),
        signal: AbortSignal.timeout(4000),
      })
      if (!response.ok)
        return null
      const data = await response.json().catch(() => null) as { profile?: AccountProfilePayload } | AccountProfilePayload | null
      if (!data || typeof data !== 'object')
        return null
      return ('profile' in data && data.profile && typeof data.profile === 'object')
        ? data.profile
        : data as AccountProfilePayload
    }
    catch {
      return null
    }
  }

  const fetchUser = async () => {
    try {
      loading.value = true
      error.value = null

      const { data: sessionData, error: sessionError } = await auth.getSession()
      if (sessionError) {
        if (classifyAuthError(sessionError) === 'invalid')
          invalidateAuth('fetchUser', sessionError)
        return null
      }

      const session = sessionData?.session
      const accessToken = session?.access_token
      if (!session || !accessToken) {
        if (userStore.isLoggedIn)
          invalidateAuth('fetchUser(no-session)')
        else
          clearAuth()
        return null
      }

      saveTokenExpiry({
        expiresAt: session.expires_at,
        expiresIn: session.expires_in,
      })

      const info = await fetchOidcUserInfo({
        authOrigin,
        accessToken,
      })

      const oidcEmail = isPlaceholderAuthEmail(info.email) ? null : (info.email || undefined)
      const oidcPhone = info.phone_number || undefined

      const mappedUser: CloudbaseUser = {
        id: info.sub,
        login: undefined,
        email: oidcEmail,
        phone: oidcPhone,
        nickname: info.name || '',
        avatar: info.picture || '',
        description: '',
        gender: '',
        role: 'USER',
        hasPassword: true,
        providers: [],
        identities: [],
        createdAt: '',
        updatedAt: '',
      }

      const profile = await fetchBestEffortProfile(info.sub, accessToken)
      if (profile) {
        if (typeof profile.login === 'string' && profile.login)
          mappedUser.login = profile.login
        if (typeof profile.nickname === 'string' && profile.nickname)
          mappedUser.nickname = profile.nickname
        if (typeof profile.avatar === 'string' && profile.avatar)
          mappedUser.avatar = profile.avatar
        if (typeof profile.description === 'string')
          mappedUser.description = profile.description
      }

      user.value = mappedUser
      auth.setSession({
        accessToken,
        refreshToken: session.refresh_token,
        expiresAt: session.expires_at,
        userId: info.sub,
      })
      syncToStore(mappedUser, accessToken)

      return user.value
    }
    catch (err: unknown) {
      console.error('获取用户信息失败:', err)
      error.value = getErrorMessage(err)
      if (classifyAuthError(err) === 'invalid')
        invalidateAuth('fetchUser', err)
      return null
    }
    finally {
      loading.value = false
    }
  }

  const checkAuthStatus = async () => {
    try {
      const { data, error: sessionError } = await auth.getSession()
      if (sessionError) {
        const kind = classifyAuthError(sessionError)
        if (kind === 'invalid' || isExpiredBeyondRecovery())
          invalidateAuth('checkAuthStatus', sessionError)
        else
          console.warn('[Auth] checkAuthStatus 刷新临时失败，保留登录态:', JSON.stringify(serializeAuthError(sessionError)))
        return
      }
      if (!data?.session?.access_token) {
        if (userStore.isLoggedIn)
          invalidateAuth('checkAuthStatus(no-session)')
        return
      }
      saveTokenExpiry({
        expiresAt: data.session.expires_at,
        expiresIn: data.session.expires_in,
      })
      await fetchUser()
    }
    catch (err) {
      if (classifyAuthError(err) === 'invalid')
        invalidateAuth('checkAuthStatus', err)
      else
        console.warn('[Auth] checkAuthStatus 未恢复会话:', JSON.stringify(serializeAuthError(err)))
    }
  }

  /**
   * 更新用户信息（昵称、简介、头像等，走广州 account-api）
   */
  const updateUserInfo = async (params: {
    nickname?: string
    description?: string
    avatar_url?: string
  }) => {
    try {
      loading.value = true
      error.value = null
      if ('phone' in params || 'email' in params)
        throw new Error('请从个人资料重新进入联系方式管理')

      const { data: sessionData } = await auth.getSession()
      const token = sessionData?.session?.access_token
      if (!token)
        throw new Error('请先登录')

      const profile: Record<string, string> = {}
      if (params.nickname !== undefined)
        profile.nickname = params.nickname
      if (params.description !== undefined)
        profile.description = params.description
      if (params.avatar_url !== undefined)
        profile.avatar = params.avatar_url

      const response = await fetch(`${financeOrigin}/account-api`, {
        method: 'POST',
        headers: {
          'content-type': 'application/json',
          'authorization': `Bearer ${token}`,
        },
        body: JSON.stringify({
          action: 'upsertMyProfile',
          profile,
        }),
      })
      if (!response.ok) {
        const payload = await response.json().catch(() => null) as { error?: string, message?: string } | null
        throw new Error(payload?.error || payload?.message || '更新失败')
      }

      await fetchUser()
      toast.showSuccess('更新成功')
      return true
    }
    catch (err: unknown) {
      console.error('更新用户信息失败:', err)
      error.value = getErrorMessage(err)
      toast.showError(getErrorMessage(err))
      return false
    }
    finally {
      loading.value = false
    }
  }

  const logout = async () => {
    try {
      loading.value = true
      auth.clearSession()
      clearAuth()
      userStore.logout()
      toast.showSuccess('已退出登录')
      auth.redirectToLogout('/login')
    }
    catch (err: unknown) {
      console.error('退出登录失败:', err)
      auth.clearSession()
      clearAuth()
      userStore.logout()
      toast.showError(getErrorMessage(err))
      await router.push('/login')
    }
    finally {
      loading.value = false
    }
  }

  return {
    auth,
    router,
    toast,
    user,
    loading,
    error,
    isAuthenticated,
    startLogin: auth.startLogin,
    completeCallback: auth.completeCallback,
    clearAuth,
    fetchUser,
    checkAuthStatus,
    ensureValidToken,
    refreshSession,
    logout,
    syncToStore,
    updateUserInfo,
  }
}
