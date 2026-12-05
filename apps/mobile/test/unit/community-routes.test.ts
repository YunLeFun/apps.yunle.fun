import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

describe('review and report proxy HTTP identity boundaries', () => {
  const nativeFetch = globalThis.fetch
  let server: ReturnType<typeof createServer>
  let origin: string
  const upstreamCalls: Array<{ url: string, method: string, auth: string | null }> = []

  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
    const getReviews = (await import('../../server/api/reviews/index.get')).default
    const postReview = (await import('../../server/api/reviews/index.post')).default
    const deleteReview = (await import('../../server/api/reviews/[id].delete')).default
    const getReports = (await import('../../server/api/reports/index.get')).default
    const postReport = (await import('../../server/api/reports/index.post')).default
    const router = createRouter()
      .get('/api/reviews', getReviews)
      .post('/api/reviews', postReview)
      .delete('/api/reviews/:id', deleteReview)
      .get('/api/reports', getReports)
      .post('/api/reports', postReport)
    const app = createApp()
    app.use(router)
    server = createServer(toNodeListener(app))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  })

  beforeEach(() => {
    vi.clearAllMocks()
    upstreamCalls.length = 0
    vi.stubGlobal('fetch', vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      const auth = new Headers(init?.headers).get('authorization')
      upstreamCalls.push({ url: String(url), method: init?.method || 'GET', auth })
      if (auth === 'Bearer invalid-test')
        return Response.json({ error: 'unauthorized', message: '请先登录' }, { status: 401 })
      if (String(url).includes('/v1/reviews'))
        return Response.json({ code: 0, data: { summary: { average: null, count: 0 }, reviews: [], myReview: null } })
      return Response.json({ code: 0, data: { reports: [] } })
    }))
  })

  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  it('forwards public review reads with optional auth and private no-store', async () => {
    const response = await nativeFetch(`${origin}/api/reviews?appKey=ai-sfc`)
    expect(response.status).toBe(200)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(upstreamCalls[0]).toEqual({
      url: 'https://api.yunle.fun/v1/reviews?appKey=ai-sfc',
      method: 'GET',
      auth: null,
    })
  })

  it('forwards invalid credentials to upstream and propagates 401 without downgrading', async () => {
    const response = await nativeFetch(`${origin}/api/reviews?appKey=ai-sfc`, { headers: { Authorization: 'Bearer invalid-test' } })
    expect(response.status).toBe(401)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
  })

  it('requires login before calling main API for report history or writes', async () => {
    for (const [path, method] of [['reports', 'GET'], ['reviews', 'POST'], ['reviews/review-one', 'DELETE'], ['reports', 'POST']] as const) {
      const response = await nativeFetch(`${origin}/api/${path}`, {
        method,
        ...(method === 'POST' ? { headers: { 'Content-Type': 'application/json' }, body: '{}' } : {}),
      })
      expect(response.status).toBe(401)
      expect(response.headers.get('cache-control')).toBe('private, no-store')
    }
    expect(upstreamCalls).toHaveLength(0)
  })
})
