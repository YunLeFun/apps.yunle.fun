import { useAppsAcquisitionStorage } from '~/composables/auth/useAppsAcquisition'
import {
  buildOidcAuthorizeUrl,
  buildOidcLogoutUrl,
  consumeOidcFlowState,
  decodeJwtExpMs,
  derivePkceChallenge,
  exchangeOidcCode,
  generateOidcState,
  generatePkceVerifier,
  getSafeLoginRedirect,
  refreshOidcToken,
  saveOidcFlowState,
} from '~/utils/yunle-oidc'

export interface YunleOidcSession {
  accessToken: string
  refreshToken: string
  expiresAt: number
  userId?: string
}

export interface YunleSessionError {
  category?: 'INVALID_CREDENTIALS' | 'SERVICE_ERROR'
  status?: string
  code?: string
  message: string
}

export interface YunleSessionEnvelope {
  data: {
    session: {
      access_token: string
      refresh_token: string
      expires_at: number
      expires_in: number
      user: { id: string }
    } | null
  } | null
  error: YunleSessionError | null
}

const SESSION_STORAGE_KEY = 'ylf_oidc_session_v1'
const REFRESH_AHEAD_MS = 5 * 60_000
const EMPTY_SESSION_RESULT: YunleSessionEnvelope = {
  data: { session: null },
  error: null,
}

function readStoredSession(): YunleOidcSession | null {
  if (import.meta.server || typeof localStorage === 'undefined')
    return null
  try {
    const raw = localStorage.getItem(SESSION_STORAGE_KEY)
    if (!raw)
      return null
    const parsed = JSON.parse(raw) as Partial<YunleOidcSession> | null
    if (!parsed || typeof parsed.accessToken !== 'string' || !parsed.accessToken)
      return null
    const expiresAt = typeof parsed.expiresAt === 'number' && Number.isFinite(parsed.expiresAt)
      ? parsed.expiresAt
      : (decodeJwtExpMs(parsed.accessToken) ?? 0)
    return {
      accessToken: parsed.accessToken,
      refreshToken: typeof parsed.refreshToken === 'string' ? parsed.refreshToken : '',
      expiresAt,
      userId: typeof parsed.userId === 'string' ? parsed.userId : undefined,
    }
  }
  catch {
    return null
  }
}

function writeStoredSession(session: YunleOidcSession | null): void {
  if (import.meta.server || typeof localStorage === 'undefined')
    return
  try {
    if (session)
      localStorage.setItem(SESSION_STORAGE_KEY, JSON.stringify(session))
    else
      localStorage.removeItem(SESSION_STORAGE_KEY)
  }
  catch {
    // Restricted WebViews keep the session in nuxtApp memory for the current process.
  }
}

function toEnvelope(session: YunleOidcSession): YunleSessionEnvelope {
  const remainingSec = Math.max(0, Math.floor((session.expiresAt - Date.now()) / 1000))
  return {
    data: {
      session: {
        access_token: session.accessToken,
        refresh_token: session.refreshToken,
        expires_at: session.expiresAt,
        expires_in: remainingSec,
        user: { id: session.userId || '' },
      },
    },
    error: null,
  }
}

export function useYunleAuthClient() {
  const nuxtApp = useNuxtApp()
  const config = useRuntimeConfig()
  const authOrigin = String(config.public.authOrigin || 'https://auth.yunle.fun').replace(/\/+$/, '')
  const clientId = String(config.public.authClientId || 'apps-web')
  const financeOrigin = String(config.public.financeOrigin || 'https://api.yunle.fun').replace(/\/+$/, '')

  function getStored(): YunleOidcSession | null {
    const cached = nuxtApp._yunleOidcSession as YunleOidcSession | undefined | null
    if (cached?.accessToken)
      return cached
    const persisted = readStoredSession()
    if (persisted)
      nuxtApp._yunleOidcSession = persisted
    return persisted
  }

  function setSession(next: {
    accessToken: string
    refreshToken?: string
    expiresAt?: number | null
    userId?: string
  }): void {
    const existing = getStored()
    const resolvedExpiresAt = next.expiresAt
      ?? decodeJwtExpMs(next.accessToken)
      ?? (Date.now() + 3600_000)
    const session: YunleOidcSession = {
      accessToken: next.accessToken,
      refreshToken: next.refreshToken || existing?.refreshToken || '',
      expiresAt: resolvedExpiresAt,
      userId: next.userId ?? existing?.userId,
    }
    nuxtApp._yunleOidcSession = session
    writeStoredSession(session)
  }

  function clearSession(): void {
    nuxtApp._yunleOidcSession = null
    nuxtApp._yunleOidcRefreshInflight = null
    writeStoredSession(null)
  }

  async function refreshSessionTokens(current: YunleOidcSession): Promise<YunleSessionEnvelope> {
    const existingInflight = nuxtApp._yunleOidcRefreshInflight as Promise<YunleSessionEnvelope> | undefined
    if (existingInflight)
      return await existingInflight

    const run = (async (): Promise<YunleSessionEnvelope> => {
      const result = await refreshOidcToken({
        authOrigin,
        clientId,
        resource: financeOrigin,
        refreshToken: current.refreshToken,
      })

      if (!result.ok) {
        if (result.error.category === 'INVALID_CREDENTIALS')
          clearSession()
        return {
          data: null,
          error: {
            category: result.error.category,
            status: result.error.status,
            code: result.error.status,
            message: result.error.message,
          },
        }
      }

      const expiresAt = typeof result.tokens.expires_in === 'number'
        ? Date.now() + result.tokens.expires_in * 1000
        : (decodeJwtExpMs(result.tokens.access_token) ?? Date.now() + 3600_000)

      setSession({
        accessToken: result.tokens.access_token,
        refreshToken: result.tokens.refresh_token || current.refreshToken,
        expiresAt,
        userId: current.userId,
      })
      const updated = getStored()
      return updated ? toEnvelope(updated) : EMPTY_SESSION_RESULT
    })().finally(() => {
      if (nuxtApp._yunleOidcRefreshInflight === run)
        nuxtApp._yunleOidcRefreshInflight = null
    })

    nuxtApp._yunleOidcRefreshInflight = run
    return await run
  }

  async function getSession(options: { force?: boolean } = {}): Promise<YunleSessionEnvelope> {
    if (import.meta.server)
      return EMPTY_SESSION_RESULT

    const current = getStored()
    if (!current?.accessToken)
      return EMPTY_SESSION_RESULT

    const needsRefresh = options.force === true || Date.now() >= current.expiresAt - REFRESH_AHEAD_MS
    if (!needsRefresh)
      return toEnvelope(current)

    if (!current.refreshToken) {
      if (options.force || Date.now() >= current.expiresAt) {
        clearSession()
        return {
          data: null,
          error: {
            category: 'INVALID_CREDENTIALS',
            status: 'invalid_grant',
            code: 'invalid_grant',
            message: 'missing refresh token',
          },
        }
      }
      return toEnvelope(current)
    }

    return await refreshSessionTokens(current)
  }

  async function startLogin(options: { redirect?: string, prompt?: string } = {}): Promise<void> {
    if (import.meta.server || typeof window === 'undefined')
      return
    const safeRedirect = getSafeLoginRedirect(options.redirect)
    const verifier = generatePkceVerifier()
    const codeChallenge = await derivePkceChallenge(verifier)
    // Web flow states never start with `app-` (reserved for native deeplink relay).
    const state = `web-${generateOidcState()}`
    const redirectUri = `${window.location.origin}/auth/callback`

    saveOidcFlowState({
      state,
      verifier,
      redirect: safeRedirect,
      createdAt: Date.now(),
    })

    useAppsAcquisitionStorage().beginAuthentication('unknown', state)

    const url = buildOidcAuthorizeUrl({
      authOrigin,
      clientId,
      redirectUri,
      resource: financeOrigin,
      scope: 'openid profile email offline_access',
      state,
      codeChallenge,
      prompt: options.prompt,
    })
    window.location.assign(url)
  }

  async function completeCallback(params: { code: string, state: string }): Promise<{ redirect: string }> {
    const flow = consumeOidcFlowState(params.state)
    if (!flow)
      throw new Error('授权状态已过期或无效，请重新发起登录')

    const redirectUri = `${window.location.origin}/auth/callback`
    const tokens = await exchangeOidcCode({
      authOrigin,
      clientId,
      redirectUri,
      resource: financeOrigin,
      code: params.code,
      codeVerifier: flow.verifier,
    })
    const expiresAt = typeof tokens.expires_in === 'number'
      ? Date.now() + tokens.expires_in * 1000
      : (decodeJwtExpMs(tokens.access_token) ?? Date.now() + 3600_000)

    setSession({
      accessToken: tokens.access_token,
      refreshToken: tokens.refresh_token || '',
      expiresAt,
    })
    return { redirect: getSafeLoginRedirect(flow.redirect) }
  }

  function redirectToLogout(postLogoutPath = '/login'): void {
    if (import.meta.server || typeof window === 'undefined')
      return
    const url = buildOidcLogoutUrl({
      authOrigin,
      clientId,
      postLogoutRedirectUri: `${window.location.origin}${postLogoutPath}`,
    })
    window.location.assign(url)
  }

  return {
    getSession,
    setSession,
    clearSession,
    signOut: clearSession,
    startLogin,
    completeCallback,
    redirectToLogout,
  }
}
