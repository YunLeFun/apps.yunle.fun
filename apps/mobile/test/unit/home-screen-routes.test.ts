import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

describe('home screen authenticated HTTP routes', () => {
  const nativeFetch = globalThis.fetch
  let server: ReturnType<typeof createServer>
  let origin: string
  const upstreamCalls: Array<{ url: string, method: string, auth: string | null, body: unknown }> = []
  let blocked = false

  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
    const get = (await import('../../server/api/home-screen/index.get')).default
    const put = (await import('../../server/api/home-screen/index.put')).default
    const app = createApp()
    app.use('/api/home-screen', defineEventHandler(event => event.method === 'PUT' ? put(event) : get(event)))
    server = createServer(toNodeListener(app))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  })
  beforeEach(() => {
    vi.clearAllMocks()
    upstreamCalls.length = 0
    blocked = false
    vi.stubGlobal('fetch', vi.fn(async (url: string | URL, init?: RequestInit) => {
      const headers = new Headers(init?.headers)
      upstreamCalls.push({
        url: String(url),
        method: init?.method || 'GET',
        auth: headers.get('authorization'),
        body: init?.body ? JSON.parse(String(init.body)) : undefined,
      })
      if (blocked)
        return Response.json({ error: 'account_suspended', message: '账号受限' }, { status: 403 })
      return Response.json({
        schemaVersion: Number(new URL(String(url)).searchParams.get('schema') || 1),
        revision: null,
        configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 0 },
      })
    }))
  })
  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  it('returns no-store 401 without a token and does not query upstream', async () => {
    const response = await nativeFetch(`${origin}/api/home-screen`)
    expect(response.status).toBe(401)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(upstreamCalls).toHaveLength(0)
  })
  it('forwards bearer authorization without forwarding query UID to Guangzhou main-api', async () => {
    const response = await nativeFetch(`${origin}/api/home-screen?uid=victim`, { headers: { Authorization: 'Bearer test-only' } })
    expect(response.status).toBe(200)
    expect(upstreamCalls).toEqual([{
      url: 'https://api.yunle.fun/v1/apps/home-screen?schema=1',
      method: 'GET',
      auth: 'Bearer test-only',
      body: undefined,
    }])
    expect(response.headers.get('cache-control')).toBe('private, no-store')
  })
  it('negotiates schema 2 and schema 3 cleanly and normalizes unknown schema to 1', async () => {
    await nativeFetch(`${origin}/api/home-screen?schema=2`, { headers: { Authorization: 'Bearer test-only' } })
    expect(upstreamCalls.at(-1)?.url).toBe('https://api.yunle.fun/v1/apps/home-screen?schema=2')
    await nativeFetch(`${origin}/api/home-screen?schema=3&uid=victim`, { headers: { Authorization: 'Bearer test-only' } })
    expect(upstreamCalls.at(-1)?.url).toBe('https://api.yunle.fun/v1/apps/home-screen?schema=3')
    await nativeFetch(`${origin}/api/home-screen?schema=9`, { headers: { Authorization: 'Bearer test-only' } })
    expect(upstreamCalls.at(-1)?.url).toBe('https://api.yunle.fun/v1/apps/home-screen?schema=1')
  })
  it('forwards PUT payload with bearer and preserves 409 current snapshot', async () => {
    const body = { schemaVersion: 1, baseRevision: null, mutationId: 'test-only', configuration: { installedApps: [], dockApps: [], recentApps: [] } }
    const response = await nativeFetch(`${origin}/api/home-screen`, {
      method: 'PUT',
      headers: { 'Authorization': 'Bearer test-only', 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    })
    expect(response.status).toBe(200)
    expect(upstreamCalls.at(-1)).toEqual({
      url: 'https://api.yunle.fun/v1/apps/home-screen',
      method: 'PUT',
      auth: 'Bearer test-only',
      body,
    })

    const currentSnapshot = { schemaVersion: 1, revision: 'a'.repeat(64), configuration: { installedApps: [], dockApps: [], recentApps: [], updatedAt: 100 } }
    vi.mocked(fetch).mockResolvedValueOnce(Response.json({
      code: 'HOME_CONFLICT',
      message: '冲突',
      current: currentSnapshot,
    }, { status: 409 }))
    const conflict = await nativeFetch(`${origin}/api/home-screen`, {
      method: 'PUT',
      headers: { 'Authorization': 'Bearer test-only', 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    })
    expect(conflict.status).toBe(409)
    expect((await conflict.json()).data).toMatchObject({ code: 'HOME_CONFLICT', current: currentSnapshot })
  })
  it('propagates 403 for a blocked account', async () => {
    blocked = true
    const response = await nativeFetch(`${origin}/api/home-screen`, { headers: { Authorization: 'Bearer test-only' } })
    expect(response.status).toBe(403)
  })
})
