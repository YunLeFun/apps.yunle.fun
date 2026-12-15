import type { H3Event } from 'h3'
import { Buffer } from 'node:buffer'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const OIDC_USERINFO_URL = 'https://auth.yunle.fun/api/auth/oauth2/userinfo'

function makeToken(payload: Record<string, unknown>) {
  const encoded = Buffer.from(JSON.stringify(payload)).toString('base64url')
  return `header.${encoded}.signature`
}

function makeEvent(token?: string): H3Event {
  return {
    node: {
      req: {
        headers: token ? { authorization: `Bearer ${token}` } : {},
      },
    },
  } as unknown as H3Event
}

describe('oidc server auth utils', () => {
  beforeEach(async () => {
    vi.clearAllMocks()
    vi.stubGlobal('useRuntimeConfig', () => ({
      authUserinfoUrl: OIDC_USERINFO_URL,
    }))
    vi.stubGlobal('fetch', vi.fn())
    const { clearCloudbaseAuthCache } = await import('../../server/utils/cloudbase-auth')
    clearCloudbaseAuthCache()
  })

  it('parses bearer token and JWT exp', async () => {
    const { parseBearerToken, readJwtExpiry } = await import('../../server/utils/cloudbase-auth')
    const token = makeToken({ exp: 2000 })
    expect(parseBearerToken(`Bearer ${token}`)).toBe(token)
    expect(parseBearerToken('Basic abc')).toBeNull()
    expect(readJwtExpiry(token)).toBe(2_000_000)
  })

  it('returns null for missing or expired token without remote request', async () => {
    const { tryGetCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    await expect(tryGetCloudbaseUser(makeEvent())).resolves.toBeNull()
    await expect(tryGetCloudbaseUser(makeEvent(makeToken({ exp: Math.floor(Date.now() / 1000) - 10 })))).resolves.toBeNull()
    expect(fetch).not.toHaveBeenCalled()
  })

  it('verifies OIDC Bearer tokens via auth.yunle.fun userinfo in 1 RTT and caches result', async () => {
    const fetchMock = vi.mocked(fetch)
    fetchMock.mockResolvedValueOnce(Response.json({
      sub: 'uid-oidc-1',
      name: '云游者',
      picture: 'https://assets.yunle.fun/avatars/avatar.webp',
      phone_number_verified: true,
    }))

    const { tryGetCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    const token = makeToken({ iss: 'https://auth.yunle.fun/api/auth', exp: Math.floor(Date.now() / 1000) + 3600 })
    await expect(tryGetCloudbaseUser(makeEvent(token))).resolves.toEqual({
      uid: 'uid-oidc-1',
      name: '云游者',
      picture: 'https://assets.yunle.fun/avatars/avatar.webp',
      handle: undefined,
      phoneVerified: true,
      accountStatus: 'active',
      anonymous: false,
    })
    await expect(tryGetCloudbaseUser(makeEvent(token))).resolves.toEqual(expect.objectContaining({ uid: 'uid-oidc-1' }))
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(fetchMock).toHaveBeenCalledWith(OIDC_USERINFO_URL, expect.objectContaining({
      headers: { Authorization: `Bearer ${token}` },
      redirect: 'error',
    }))
  })

  it('rejects unauthenticated or non-OIDC tokens strictly via authUserinfoUrl without CloudBase fallback', async () => {
    const fetchMock = vi.mocked(fetch)
    fetchMock.mockResolvedValueOnce(new Response('{}', { status: 401 }))

    const { requireCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    const legacyToken = makeToken({ iss: 'https://legacy.example.test', exp: Math.floor(Date.now() / 1000) + 3600 })
    await expect(requireCloudbaseUser(makeEvent(legacyToken))).rejects.toMatchObject({ statusCode: 401 })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    expect(fetchMock).toHaveBeenCalledWith(OIDC_USERINFO_URL, expect.anything())
  })

  it('throws real 401 from requireCloudbaseUser when missing', async () => {
    const { requireCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    await expect(requireCloudbaseUser(makeEvent())).rejects.toMatchObject({ statusCode: 401 })
  })

  it('preserves upstream outages and malformed identity responses as 503 instead of signing the caller out', async () => {
    const { requireCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    const event = makeEvent(makeToken({ exp: Math.floor(Date.now() / 1000) + 3600 }))
    vi.mocked(fetch).mockRejectedValueOnce(new Error('network unavailable'))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 503 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response('{}', { status: 503 }))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 503 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response('<html>unexpected</html>'))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 503 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response('{}'))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 503 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response('{}', { status: 401 }))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 401 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response(JSON.stringify({ error: 'failed_precondition', error_code: 9 }), { status: 400 }))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 401 })
    vi.mocked(fetch).mockResolvedValueOnce(new Response(JSON.stringify({ error: 'invalid_argument' }), { status: 400 }))
    await expect(requireCloudbaseUser(event)).rejects.toMatchObject({ statusCode: 503 })
  })

  it('rejects the official BLOCKED profile status for registered-only APIs', async () => {
    vi.mocked(fetch).mockResolvedValueOnce(Response.json({ sub: 'uid-blocked', status: 'BLOCKED' }))
    const { requireRegisteredCloudbaseUser } = await import('../../server/utils/cloudbase-auth')
    await expect(requireRegisteredCloudbaseUser(makeEvent(makeToken({ exp: Math.floor(Date.now() / 1000) + 3600 }))))
      .rejects
      .toMatchObject({ statusCode: 403 })
  })
})
