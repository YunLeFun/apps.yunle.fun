import { mockNuxtImport } from '@nuxt/test-utils/runtime'
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { useYunleAuthClient } from '~/composables/auth/useYunleAuthClient'

const { beginAuthentication } = vi.hoisted(() => ({
  beginAuthentication: vi.fn(),
}))

mockNuxtImport('useAppsAcquisitionStorage', () => () => ({
  beginAuthentication,
}))

const SESSION_STORAGE_KEY = 'ylf_oidc_session_v1'
const FLOW_STORAGE_KEY = 'ylf_oidc_pkce_v1'

beforeAll(async () => {
  await useRouter().isReady()
  await import('~/pages/tabs/home.vue')
})

beforeEach(() => {
  vi.clearAllMocks()
  localStorage.clear()
  sessionStorage.clear()
  const nuxtApp = useNuxtApp() as unknown as Record<string, unknown>
  nuxtApp._yunleOidcSession = undefined
  nuxtApp._yunleOidcRefreshInflight = undefined
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('useYunleAuthClient', () => {
  it('hydrates and persists OIDC session in localStorage', async () => {
    const client = useYunleAuthClient()
    const futureExp = Date.now() + 3600_000
    client.setSession({
      accessToken: 'acc-1',
      refreshToken: 'ref-1',
      expiresAt: futureExp,
      userId: 'uid-1',
    })

    const saved = JSON.parse(localStorage.getItem(SESSION_STORAGE_KEY)!)
    expect(saved).toEqual({
      accessToken: 'acc-1',
      refreshToken: 'ref-1',
      expiresAt: futureExp,
      userId: 'uid-1',
    })

    // Clear in-memory cache and re-read from localStorage
    const nuxtApp = useNuxtApp() as unknown as Record<string, unknown>
    nuxtApp._yunleOidcSession = undefined
    const envelope = await useYunleAuthClient().getSession()
    expect(envelope.error).toBeNull()
    expect(envelope.data?.session).toMatchObject({
      access_token: 'acc-1',
      refresh_token: 'ref-1',
      expires_at: futureExp,
      user: { id: 'uid-1' },
    })
  })

  it('deduplicates concurrent refresh calls and updates session tokens', async () => {
    const client = useYunleAuthClient()
    client.setSession({
      accessToken: 'stale-acc',
      refreshToken: 'ref-1',
      expiresAt: Date.now() - 1000,
      userId: 'uid-1',
    })

    const fetchMock = vi.fn().mockResolvedValue(new Response(JSON.stringify({
      access_token: 'fresh-acc',
      refresh_token: 'ref-2',
      expires_in: 3600,
    }), { status: 200 }))
    vi.stubGlobal('fetch', fetchMock)

    const [r1, r2] = await Promise.all([client.getSession(), client.getSession()])
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(r1.data?.session?.access_token).toBe('fresh-acc')
    expect(r2.data?.session?.access_token).toBe('fresh-acc')
    expect(JSON.parse(localStorage.getItem(SESSION_STORAGE_KEY)!).refreshToken).toBe('ref-2')
  })

  it('clears stored session on 400 invalid_grant but preserves on 503 transient error', async () => {
    const client = useYunleAuthClient()
    client.setSession({
      accessToken: 'acc-1',
      refreshToken: 'ref-1',
      expiresAt: Date.now() - 1000,
      userId: 'uid-1',
    })

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response('unavailable', { status: 503 })))
    const transient = await client.getSession()
    expect(transient.error?.category).toBe('SERVICE_ERROR')
    expect(localStorage.getItem(SESSION_STORAGE_KEY)).not.toBeNull()

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({ error: 'invalid_grant' }), { status: 400 })))
    const invalid = await client.getSession()
    expect(invalid.error?.category).toBe('INVALID_CREDENTIALS')
    expect(localStorage.getItem(SESSION_STORAGE_KEY)).toBeNull()
  })

  it('starts PKCE login with non-app state and completes code callback', async () => {
    const assign = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    const client = useYunleAuthClient()

    await client.startLogin({ redirect: '/wallet' })

    expect(assign).toHaveBeenCalledOnce()
    const authUrl = new URL(assign.mock.calls[0]![0]!)
    const state = authUrl.searchParams.get('state')!
    expect(state.startsWith('web-')).toBe(true)
    expect(state.startsWith('app-')).toBe(false)
    expect(authUrl.searchParams.get('client_id')).toBe('apps-web')
    expect(authUrl.searchParams.get('redirect_uri')).toBe(`${window.location.origin}/auth/callback`)
    expect(authUrl.searchParams.get('resource')).toBe('https://api.yunle.fun')
    expect(beginAuthentication).toHaveBeenCalledWith('unknown', state)
    expect(sessionStorage.getItem(FLOW_STORAGE_KEY)).toContain(state)

    vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response(JSON.stringify({
      access_token: 'cb-acc',
      refresh_token: 'cb-ref',
      expires_in: 3600,
    }), { status: 200 })))

    const result = await client.completeCallback({ code: 'auth-code', state })
    expect(result).toEqual({ redirect: '/wallet' })
    expect(sessionStorage.getItem(FLOW_STORAGE_KEY)).toBeNull()
    expect(JSON.parse(localStorage.getItem(SESSION_STORAGE_KEY)!).accessToken).toBe('cb-acc')
  })

  it('redirects to auth.yunle.fun/logout with apps-web client_id', () => {
    const assign = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    const client = useYunleAuthClient()

    client.redirectToLogout('/login')

    expect(assign).toHaveBeenCalledOnce()
    const logoutUrl = new URL(assign.mock.calls[0]![0]!)
    expect(logoutUrl.origin + logoutUrl.pathname).toBe('https://auth.yunle.fun/logout')
    expect(logoutUrl.searchParams.get('client_id')).toBe('apps-web')
    expect(logoutUrl.searchParams.get('post_logout_redirect_uri')).toBe(`${window.location.origin}/login`)
  })
})
