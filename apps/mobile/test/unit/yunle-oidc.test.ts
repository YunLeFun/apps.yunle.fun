import { describe, expect, it, vi } from 'vitest'
import {
  buildOidcAuthorizeUrl,
  buildOidcLogoutUrl,
  consumeOidcFlowState,
  decodeJwtExpMs,
  derivePkceChallenge,
  exchangeOidcCode,
  fetchOidcUserInfo,
  generateOidcState,
  generatePkceVerifier,
  getSafeLoginRedirect,
  isPlaceholderAuthEmail,
  refreshOidcToken,
  saveOidcFlowState,
} from '../../app/utils/yunle-oidc'

function createMemoryStorage(): Pick<Storage, 'getItem' | 'setItem' | 'removeItem'> {
  const map = new Map<string, string>()
  return {
    getItem: key => map.get(key) ?? null,
    setItem: (key, value) => map.set(key, value),
    removeItem: key => map.delete(key),
  }
}

describe('yunle-oidc utilities', () => {
  it('generates PKCE verifier and deterministic S256 challenge', async () => {
    const verifier = generatePkceVerifier()
    const state = generateOidcState()
    const challenge1 = await derivePkceChallenge(verifier)
    const challenge2 = await derivePkceChallenge(verifier)

    expect(verifier).toMatch(/^[\w-]+$/)
    expect(state).toMatch(/^[\w-]+$/)
    expect(challenge1).toBe(challenge2)
    expect(challenge1).not.toBe(verifier)
    expect(challenge1).not.toContain('=')
  })

  it('saves, consumes once, and expires PKCE flow state', () => {
    const storage = createMemoryStorage()
    saveOidcFlowState({
      state: 'web-state-1',
      verifier: 'verifier-1',
      redirect: '/wallet',
      createdAt: Date.now(),
    }, storage)

    const consumed = consumeOidcFlowState('web-state-1', storage)
    expect(consumed).toMatchObject({ state: 'web-state-1', verifier: 'verifier-1', redirect: '/wallet' })
    expect(consumeOidcFlowState('web-state-1', storage)).toBeNull()

    saveOidcFlowState({
      state: 'web-expired',
      verifier: 'verifier-old',
      redirect: '/tabs/me',
      createdAt: Date.now() - 11 * 60_000,
    }, storage)
    expect(consumeOidcFlowState('web-expired', storage)).toBeNull()
  })

  it('builds OIDC authorize and logout URLs', () => {
    const authorize = new URL(buildOidcAuthorizeUrl({
      authOrigin: 'https://auth.yunle.fun/',
      clientId: 'apps-web',
      redirectUri: 'https://apps.yunle.fun/auth/callback',
      resource: 'https://api.yunle.fun',
      state: 'web-abc',
      codeChallenge: 'challenge-xyz',
      prompt: 'login',
    }))
    expect(authorize.origin + authorize.pathname).toBe('https://auth.yunle.fun/api/auth/oauth2/authorize')
    expect(authorize.searchParams.get('client_id')).toBe('apps-web')
    expect(authorize.searchParams.get('redirect_uri')).toBe('https://apps.yunle.fun/auth/callback')
    expect(authorize.searchParams.get('resource')).toBe('https://api.yunle.fun')
    expect(authorize.searchParams.get('response_type')).toBe('code')
    expect(authorize.searchParams.get('code_challenge_method')).toBe('S256')
    expect(authorize.searchParams.get('prompt')).toBe('login')

    const logout = new URL(buildOidcLogoutUrl({
      authOrigin: 'https://auth.yunle.fun/',
      clientId: 'apps-web',
      postLogoutRedirectUri: 'https://apps.yunle.fun/login',
    }))
    expect(logout.origin + logout.pathname).toBe('https://auth.yunle.fun/logout')
    expect(logout.searchParams.get('client_id')).toBe('apps-web')
    expect(logout.searchParams.get('post_logout_redirect_uri')).toBe('https://apps.yunle.fun/login')
  })

  it('validates safe login redirects', () => {
    expect(getSafeLoginRedirect('/wallet?tab=1')).toBe('/wallet?tab=1')
    expect(getSafeLoginRedirect('https://evil.example')).toBe('/tabs/me')
    expect(getSafeLoginRedirect('//evil.example')).toBe('/tabs/me')
    expect(getSafeLoginRedirect('/login')).toBe('/tabs/me')
    expect(getSafeLoginRedirect('/auth/callback?code=1')).toBe('/tabs/me')
  })

  it('exchanges authorization code and throws friendly error on failure', async () => {
    const fetchOk = vi.fn(async () => new Response(JSON.stringify({
      access_token: 'tok-1',
      refresh_token: 'ref-1',
      expires_in: 3600,
    }), { status: 200 }))
    const tokens = await exchangeOidcCode({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      redirectUri: 'https://apps.yunle.fun/auth/callback',
      resource: 'https://api.yunle.fun',
      code: 'code-1',
      codeVerifier: 'ver-1',
      fetchFn: fetchOk as unknown as typeof fetch,
    })
    expect(tokens.access_token).toBe('tok-1')
    expect(fetchOk).toHaveBeenCalledOnce()

    const fetchFail = vi.fn(async () => new Response(JSON.stringify({
      error: 'invalid_grant',
      error_description: 'code expired',
    }), { status: 400 }))
    await expect(exchangeOidcCode({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      redirectUri: 'https://apps.yunle.fun/auth/callback',
      resource: 'https://api.yunle.fun',
      code: 'bad',
      codeVerifier: 'ver-1',
      fetchFn: fetchFail as unknown as typeof fetch,
    })).rejects.toThrow('code expired')
  })

  it('classifies refreshOidcToken 200, 400 invalid_grant, and 503/network errors', async () => {
    const okResult = await refreshOidcToken({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      resource: 'https://api.yunle.fun',
      refreshToken: 'r1',
      fetchFn: (async () => new Response(JSON.stringify({ access_token: 'new-tok', refresh_token: 'r2', expires_in: 3600 }), { status: 200 })) as unknown as typeof fetch,
    })
    expect(okResult).toEqual({ ok: true, tokens: { access_token: 'new-tok', refresh_token: 'r2', expires_in: 3600 } })

    const invalidResult = await refreshOidcToken({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      resource: 'https://api.yunle.fun',
      refreshToken: 'expired',
      fetchFn: (async () => new Response(JSON.stringify({ error: 'invalid_grant', error_description: 'revoked' }), { status: 400 })) as unknown as typeof fetch,
    })
    expect(invalidResult).toEqual({
      ok: false,
      error: { category: 'INVALID_CREDENTIALS', status: 'invalid_grant', message: 'revoked' },
    })

    const serverErrorResult = await refreshOidcToken({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      resource: 'https://api.yunle.fun',
      refreshToken: 'r1',
      fetchFn: (async () => new Response('upstream unavailable', { status: 503 })) as unknown as typeof fetch,
    })
    expect(serverErrorResult.ok).toBe(false)
    if (!serverErrorResult.ok)
      expect(serverErrorResult.error.category).toBe('SERVICE_ERROR')

    const networkErrorResult = await refreshOidcToken({
      authOrigin: 'https://auth.yunle.fun',
      clientId: 'apps-web',
      resource: 'https://api.yunle.fun',
      refreshToken: 'r1',
      fetchFn: (async () => {
        throw new TypeError('Failed to fetch')
      }) as unknown as typeof fetch,
    })
    expect(networkErrorResult.ok).toBe(false)
    if (!networkErrorResult.ok) {
      expect(networkErrorResult.error.category).toBe('SERVICE_ERROR')
      expect(networkErrorResult.error.status).toBe('unreachable')
    }
  })

  it('fetches userinfo, decodes JWT expiry, and identifies placeholder auth emails', async () => {
    const info = await fetchOidcUserInfo({
      authOrigin: 'https://auth.yunle.fun',
      accessToken: 'tok-1',
      fetchFn: (async () => new Response(JSON.stringify({ sub: 'user-1', name: 'Tester' }), { status: 200 })) as unknown as typeof fetch,
    })
    expect(info.sub).toBe('user-1')

    const payload = btoa(JSON.stringify({ exp: 1800000000 })).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '')
    expect(decodeJwtExpMs(`hdr.${payload}.sig`)).toBe(1800000000 * 1000)
    expect(decodeJwtExpMs('invalid')).toBeNull()

    expect(isPlaceholderAuthEmail('u1@phone.auth.invalid')).toBe(true)
    expect(isPlaceholderAuthEmail('u1@auth.invalid')).toBe(true)
    expect(isPlaceholderAuthEmail('me@yunyoujun.cn')).toBe(false)
  })
})
