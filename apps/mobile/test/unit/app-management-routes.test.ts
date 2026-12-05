import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, setResponseHeader, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

describe('native application management proxy identity and cache boundaries', () => {
  const nativeFetch = globalThis.fetch
  let server: ReturnType<typeof createServer>
  let origin: string
  const upstreamCalls: Array<{ url: string, method: string, auth: string | null, ifMatch: string | null }> = []

  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun', public: { tcbEnvId: 'test-env' } }))
    const mine = (await import('../../server/api/apps/mine.get')).default
    const owned = (await import('../../server/api/apps/mine/[slug].get')).default
    const access = (await import('../../server/api/apps/access.get')).default
    const delist = (await import('../../server/api/apps/[id].delete')).default
    const submit = (await import('../../server/api/apps/submissions.post')).default
    const middleware = (await import('../../server/middleware/app-management-no-store')).default
    const router = createRouter()
      .get('/api/apps/mine', mine)
      .get('/api/apps/mine/:slug', owned)
      .get('/api/apps/access', access)
      .delete('/api/apps/:id', delist)
      .post('/api/apps/submissions', submit)
      .get('/api/apps/public', defineEventHandler((event) => {
        setResponseHeader(event, 'Cache-Control', 'public, max-age=30')
        return { items: [] }
      }))
    const app = createApp()
    app.use(middleware)
    app.use(router)
    server = createServer(toNodeListener(app))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  })

  beforeEach(() => {
    vi.clearAllMocks()
    upstreamCalls.length = 0
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const headers = new Headers(init?.headers)
      const auth = headers.get('authorization')
      const ifMatch = headers.get('if-match')
      upstreamCalls.push({
        url: String(url),
        method: init?.method || 'GET',
        auth,
        ifMatch,
      })
      if (auth === 'Bearer unverified-test' && (String(url).includes('/v1/apps/submissions') || init?.method === 'DELETE'))
        return Response.json({ error: 'phone_verification_required', message: '提交应用前请先验证云乐坊手机号', code: 'PHONE_VERIFICATION_REQUIRED' }, { status: 403 })
      if (auth === 'Bearer unverified-test' && String(url).endsWith('/v1/apps/access'))
        return Response.json({ canSubmitFirstParty: false, writePreconditionVersion: 1 })
      if (auth === 'Bearer anonymous-test' || auth === 'Bearer suspended-test')
        return Response.json({ error: 'forbidden', message: '无权访问' }, { status: 403 })
      if (auth === 'Bearer offline-test')
        throw new Error('upstream offline')
      if (init?.method === 'DELETE')
        return Response.json({ ok: true, appId: 'app-one' })
      return Response.json({ items: [{ _id: 'app-one', slug: 'my-app', writeVersion: 'v1' }] })
    }))
  })

  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  it.each(['/api/apps/mine', '/api/apps/access', '/api/apps/mine/my-app'])('requires a bearer token and disables caching before calling upstream: %s', async (path) => {
    const response = await nativeFetch(origin + path)
    expect(response.status).toBe(401)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(upstreamCalls).toHaveLength(0)
  })

  it.each(['anonymous-test', 'suspended-test'])('propagates 403 private no-store for ineligible identities: %s', async (token) => {
    const response = await nativeFetch(`${origin}/api/apps/mine`, { headers: { Authorization: `Bearer ${token}` } })
    expect(response.status).toBe(403)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
  })

  it('forwards Bearer and If-Match cleanly to main API and maps delete to { success: true }', async () => {
    const ifMatch = `"${'a'.repeat(64)}"`
    const delResponse = await nativeFetch(`${origin}/api/apps/app-one`, {
      method: 'DELETE',
      headers: { 'Authorization': 'Bearer valid-test', 'If-Match': ifMatch },
    })
    expect(delResponse.status).toBe(200)
    expect(await delResponse.json()).toEqual({ success: true })
    expect(upstreamCalls).toEqual([{
      url: 'https://api.yunle.fun/v1/apps/app-one',
      method: 'DELETE',
      auth: 'Bearer valid-test',
      ifMatch,
    }])
  })

  it('lets unverified registered accounts read eligibility but forwards upstream 403 on write/delete', async () => {
    const headers = { 'Authorization': 'Bearer unverified-test', 'Content-Type': 'application/json' }
    const access = await nativeFetch(`${origin}/api/apps/access`, { headers })
    expect(access.status).toBe(200)
    expect((await access.json()).canSubmitFirstParty).toBe(false)
    const create = await nativeFetch(`${origin}/api/apps/submissions`, { method: 'POST', headers, body: '{}' })
    const delist = await nativeFetch(`${origin}/api/apps/app-one`, { method: 'DELETE', headers })
    expect(create.status).toBe(403)
    expect(delist.status).toBe(403)
    expect(create.headers.get('cache-control')).toBe('private, no-store')
  })

  it('returns 503 private no-store when upstream main API is unreachable', async () => {
    const response = await nativeFetch(`${origin}/api/apps/mine`, { headers: { Authorization: 'Bearer offline-test' } })
    expect(response.status).toBe(503)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
  })

  it('does not apply private management policy to the public catalog', async () => {
    const response = await nativeFetch(`${origin}/api/apps/public`)
    expect(response.status).toBe(200)
    expect(response.headers.get('cache-control')).toBe('public, max-age=30')
    expect(upstreamCalls).toHaveLength(0)
  })
})
