export interface OidcFlowState {
  state: string
  verifier: string
  redirect: string
  createdAt: number
}

export interface OidcTokenResponse {
  access_token: string
  refresh_token?: string
  id_token?: string
  token_type?: string
  expires_in?: number
  scope?: string
}

export interface OidcUserInfo {
  sub: string
  name?: string | null
  email?: string | null
  email_verified?: boolean
  phone_number?: string | null
  phone_number_verified?: boolean
  picture?: string | null
}

export type OidcRefreshResult
  = | { ok: true, tokens: OidcTokenResponse }
    | {
      ok: false
      error: {
        category: 'INVALID_CREDENTIALS' | 'SERVICE_ERROR'
        status: string
        message: string
      }
    }

const OIDC_FLOW_STORAGE_KEY = 'ylf_oidc_pkce_v1'
const OIDC_FLOW_TTL_MS = 10 * 60_000
const PLACEHOLDER_EMAIL_DOMAINS = ['@auth.invalid', '@phone.auth.invalid']

function bytesToBase64Url(bytes: Uint8Array): string {
  let binary = ''
  for (const b of bytes)
    binary += String.fromCharCode(b)
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '')
}

export function generatePkceVerifier(byteLength = 32): string {
  const bytes = new Uint8Array(byteLength)
  crypto.getRandomValues(bytes)
  return bytesToBase64Url(bytes)
}

export async function derivePkceChallenge(verifier: string): Promise<string> {
  const encoded = new TextEncoder().encode(verifier)
  const digest = await crypto.subtle.digest('SHA-256', encoded)
  return bytesToBase64Url(new Uint8Array(digest))
}

export function generateOidcState(): string {
  return generatePkceVerifier(24)
}

export function getSafeLoginRedirect(raw: unknown, fallback = '/tabs/me'): string {
  const value = Array.isArray(raw) ? raw[0] : raw
  if (typeof value !== 'string')
    return fallback
  const trimmed = value.trim()
  if (!trimmed.startsWith('/') || trimmed.startsWith('//'))
    return fallback
  if (trimmed === '/login' || trimmed.startsWith('/login?') || trimmed.startsWith('/auth/callback'))
    return fallback
  return trimmed
}

export function saveOidcFlowState(
  flow: OidcFlowState,
  storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> | undefined = typeof sessionStorage === 'undefined' ? undefined : sessionStorage,
): void {
  if (!storage)
    return
  try {
    const existing = readOidcFlows(storage).filter(item => Date.now() - item.createdAt < OIDC_FLOW_TTL_MS && item.state !== flow.state)
    existing.push(flow)
    storage.setItem(OIDC_FLOW_STORAGE_KEY, JSON.stringify(existing.slice(-5)))
  }
  catch {
    // Ignore restricted sessionStorage errors cleanly; callback will surface missing state.
  }
}

function readOidcFlows(
  storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>,
): OidcFlowState[] {
  try {
    const raw = storage.getItem(OIDC_FLOW_STORAGE_KEY)
    if (!raw)
      return []
    const parsed = JSON.parse(raw)
    if (!Array.isArray(parsed))
      return []
    return parsed.filter((item): item is OidcFlowState =>
      Boolean(item && typeof item === 'object'
        && typeof item.state === 'string'
        && typeof item.verifier === 'string'
        && typeof item.redirect === 'string'
        && typeof item.createdAt === 'number'),
    )
  }
  catch {
    return []
  }
}

export function consumeOidcFlowState(
  state: string,
  storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> | undefined = typeof sessionStorage === 'undefined' ? undefined : sessionStorage,
): OidcFlowState | null {
  if (!storage || !state)
    return null
  try {
    const flows = readOidcFlows(storage)
    const now = Date.now()
    const match = flows.find(item => item.state === state && now - item.createdAt < OIDC_FLOW_TTL_MS) ?? null
    const remaining = flows.filter(item => item.state !== state && now - item.createdAt < OIDC_FLOW_TTL_MS)
    if (remaining.length)
      storage.setItem(OIDC_FLOW_STORAGE_KEY, JSON.stringify(remaining))
    else
      storage.removeItem(OIDC_FLOW_STORAGE_KEY)
    return match
  }
  catch {
    return null
  }
}

export function buildOidcAuthorizeUrl(params: {
  authOrigin: string
  clientId: string
  redirectUri: string
  resource: string
  scope?: string
  state: string
  codeChallenge: string
  prompt?: string
}): string {
  const origin = params.authOrigin.replace(/\/+$/, '')
  const url = new URL(`${origin}/api/auth/oauth2/authorize`)
  url.searchParams.set('client_id', params.clientId)
  url.searchParams.set('redirect_uri', params.redirectUri)
  url.searchParams.set('response_type', 'code')
  url.searchParams.set('resource', params.resource)
  url.searchParams.set('scope', params.scope || 'openid profile email offline_access')
  url.searchParams.set('state', params.state)
  url.searchParams.set('code_challenge', params.codeChallenge)
  url.searchParams.set('code_challenge_method', 'S256')
  if (params.prompt)
    url.searchParams.set('prompt', params.prompt)
  return url.href
}

export function buildOidcLogoutUrl(params: {
  authOrigin: string
  clientId: string
  postLogoutRedirectUri?: string
}): string {
  const origin = params.authOrigin.replace(/\/+$/, '')
  const url = new URL(`${origin}/logout`)
  url.searchParams.set('client_id', params.clientId)
  if (params.postLogoutRedirectUri)
    url.searchParams.set('post_logout_redirect_uri', params.postLogoutRedirectUri)
  return url.href
}

export async function exchangeOidcCode(params: {
  authOrigin: string
  clientId: string
  redirectUri: string
  resource: string
  code: string
  codeVerifier: string
  fetchFn?: typeof fetch
}): Promise<OidcTokenResponse> {
  const origin = params.authOrigin.replace(/\/+$/, '')
  const body = new URLSearchParams({
    grant_type: 'authorization_code',
    client_id: params.clientId,
    redirect_uri: params.redirectUri,
    resource: params.resource,
    code: params.code,
    code_verifier: params.codeVerifier,
  })
  const requester = params.fetchFn ?? fetch
  const response = await requester(`${origin}/api/auth/oauth2/token`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: body.toString(),
  })
  const payload = await response.json().catch(() => null) as (Partial<OidcTokenResponse> & { error?: string, error_description?: string }) | null
  if (!response.ok || !payload?.access_token) {
    throw new Error(payload?.error_description || payload?.error || '登录授权码交换失败')
  }
  return payload as OidcTokenResponse
}

export async function refreshOidcToken(params: {
  authOrigin: string
  clientId: string
  resource: string
  refreshToken: string
  fetchFn?: typeof fetch
}): Promise<OidcRefreshResult> {
  const origin = params.authOrigin.replace(/\/+$/, '')
  const body = new URLSearchParams({
    grant_type: 'refresh_token',
    client_id: params.clientId,
    resource: params.resource,
    refresh_token: params.refreshToken,
  })
  const requester = params.fetchFn ?? fetch
  let response: Response
  try {
    response = await requester(`${origin}/api/auth/oauth2/token`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: body.toString(),
    })
  }
  catch (err) {
    return {
      ok: false,
      error: {
        category: 'SERVICE_ERROR',
        status: 'unreachable',
        message: err instanceof Error ? err.message : 'Failed to fetch',
      },
    }
  }

  const payload = await response.json().catch(() => null) as (Partial<OidcTokenResponse> & { error?: string, error_description?: string }) | null
  if (response.ok && payload?.access_token)
    return { ok: true, tokens: payload as OidcTokenResponse }

  if (response.status === 400 || response.status === 401 || response.status === 403) {
    return {
      ok: false,
      error: {
        category: 'INVALID_CREDENTIALS',
        status: payload?.error || 'invalid_grant',
        message: payload?.error_description || payload?.error || 'refresh token invalid',
      },
    }
  }

  return {
    ok: false,
    error: {
      category: 'SERVICE_ERROR',
      status: payload?.error || 'server_error',
      message: payload?.error_description || payload?.error || `HTTP ${response.status}`,
    },
  }
}

export async function fetchOidcUserInfo(params: {
  authOrigin: string
  accessToken: string
  fetchFn?: typeof fetch
}): Promise<OidcUserInfo> {
  const origin = params.authOrigin.replace(/\/+$/, '')
  const requester = params.fetchFn ?? fetch
  const response = await requester(`${origin}/api/auth/oauth2/userinfo`, {
    method: 'GET',
    headers: { Authorization: `Bearer ${params.accessToken}` },
  })
  if (!response.ok)
    throw new Error('登录态已失效，请重新登录')
  const data = await response.json().catch(() => null) as OidcUserInfo | null
  if (!data?.sub)
    throw new Error('未能获取账号信息')
  return data
}

export function decodeJwtExpMs(token: string | null | undefined): number | null {
  if (!token)
    return null
  const parts = token.split('.')
  if (parts.length !== 3 || !parts[1])
    return null
  try {
    const base64 = parts[1].replace(/-/g, '+').replace(/_/g, '/')
    const padded = base64.padEnd(base64.length + ((4 - (base64.length % 4)) % 4), '=')
    const json = atob(padded)
    const parsed = JSON.parse(json) as { exp?: unknown }
    return typeof parsed.exp === 'number' && Number.isFinite(parsed.exp)
      ? parsed.exp * 1000
      : null
  }
  catch {
    return null
  }
}

export function isPlaceholderAuthEmail(email: string | null | undefined): boolean {
  if (!email)
    return false
  const lower = email.trim().toLowerCase()
  return PLACEHOLDER_EMAIL_DOMAINS.some(suffix => lower.endsWith(suffix))
}
