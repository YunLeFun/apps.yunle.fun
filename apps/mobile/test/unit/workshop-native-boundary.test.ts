import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

describe('workshop proxy identity boundary', () => {
  const nativeFetch = globalThis.fetch
  let server: ReturnType<typeof createServer>
  let origin: string
  const upstreamCalls: Array<{ url: string, auth: string | null }> = []

  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
    const route = (await import('../../server/api/workshops/[id].get')).default
    const middleware = (await import('../../server/middleware/workshop-no-store')).default
    const app = createApp()
    app.use(middleware)
    app.use(createRouter().get('/api/workshops/:id', route))
    server = createServer(toNodeListener(app))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  })

  beforeEach(() => {
    vi.clearAllMocks()
    upstreamCalls.length = 0
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const auth = new Headers(init?.headers).get('authorization')
      upstreamCalls.push({ url: String(url), auth })
      if (auth === 'Bearer invalid-test')
        return Response.json({ error: 'unauthorized', message: '请先登录' }, { status: 401 })
      if (auth === 'Bearer offline-test')
        throw new Error('upstream unavailable')
      return Response.json({ surface: 'workshop', access: auth ? 'active' : 'anonymous', workshop: { _id: 'ABC234' }, apps: [] })
    }))
  })

  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  it('keeps anonymous lookup public, normalizes ID casing, and sets private no-store', async () => {
    const result = await nativeFetch(`${origin}/api/workshops/abc234`)
    expect(result.status).toBe(200)
    expect(result.headers.get('cache-control')).toBe('private, no-store')
    expect(upstreamCalls).toEqual([{ url: 'https://api.yunle.fun/v1/workshops/ABC234', auth: null }])
  })

  it('propagates 401 on invalid bearer and 503 when upstream offline', async () => {
    const invalid = await nativeFetch(`${origin}/api/workshops/ABC234`, { headers: { Authorization: 'Bearer invalid-test' } })
    expect(invalid.status).toBe(401)
    expect(invalid.headers.get('cache-control')).toBe('private, no-store')

    const offline = await nativeFetch(`${origin}/api/workshops/ABC234`, { headers: { Authorization: 'Bearer offline-test' } })
    expect(offline.status).toBe(503)
    expect(offline.headers.get('cache-control')).toBe('private, no-store')
  })

  it('rejects invalid workshop IDs locally before calling upstream', async () => {
    const result = await nativeFetch(`${origin}/api/workshops/AB0123`)
    expect(result.status).toBe(404)
    expect(result.headers.get('cache-control')).toBe('private, no-store')
    expect(upstreamCalls).toHaveLength(0)
  })
})
