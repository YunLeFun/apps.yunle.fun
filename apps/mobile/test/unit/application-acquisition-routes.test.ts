import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

const state = vi.hoisted(() => ({
  application: vi.fn(),
  owned: false,
}))
vi.mock('../../server/utils/app-market-api', () => ({ fetchMainApiPublicAppByKey: state.application }))

describe('application acquisition authenticated route', () => {
  const nativeFetch = globalThis.fetch
  let server: ReturnType<typeof createServer>
  let origin: string
  let status = 'ACTIVE'
  const calls: { url: string, method: string, body: Record<string, unknown>, headers: Record<string, string>, redirect: string }[] = []
  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
    const route = (await import('../../server/api/apps/acquisition.post')).default
    const app = createApp()
    app.use('/api/apps/acquisition', route)
    server = createServer(toNodeListener(app))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    origin = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  })
  beforeEach(async () => {
    vi.clearAllMocks()
    calls.length = 0
    status = 'ACTIVE'
    state.owned = false
    const { clearCloudbaseAuthCache } = await import('../../server/utils/cloudbase-auth')
    clearCloudbaseAuthCache()
    state.application.mockResolvedValue({ _id: 'paid-app', name: '示例应用', coinCost: 10, requiresMembership: null, accessMode: 'public' })
    vi.stubGlobal('fetch', vi.fn(async (url: string, init: RequestInit) => {
      if (String(url) === 'https://auth.yunle.fun/api/auth/oauth2/userinfo')
        return Response.json({ sub: 'verified-user', status })
      const body = init.body ? JSON.parse(String(init.body)) : {}
      calls.push({ url: String(url), method: init.method || 'GET', body, headers: init.headers as Record<string, string>, redirect: String(init.redirect) })
      if (String(url) === 'https://api.yunle.fun/v1/account/me')
        return Response.json({ coin: 100, membership: { isActive: false, expireAt: null } })
      if (String(url) === 'https://api.yunle.fun/v1/billing/purchases/paid-app')
        return Response.json({ purchased: state.owned })
      state.owned = true
      return Response.json({ balance: 90, deduped: false })
    }))
  })
  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })
  const post = (body: unknown, token = 'fixture-only') => nativeFetch(`${origin}/api/apps/acquisition`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify(body),
  })
  it('returns private no-store 401 before reading any private data', async () => {
    const response = await post({ action: 'check', appId: 'paid-app' }, '')
    expect(response.status).toBe(401)
    expect(response.headers.get('cache-control')).toBe('private, no-store')
    expect(fetch).not.toHaveBeenCalled()
    expect(state.application).not.toHaveBeenCalled()
  })
  it('checks rights via Guangzhou billing API without calling deductCoin', async () => {
    const response = await post({ action: 'check', appId: 'paid-app' })
    expect(response.status).toBe(200)
    expect(await response.json()).toMatchObject({ userId: 'verified-user', state: 'purchase_required', coinCost: 10 })
    expect(calls.map(v => `${v.method} ${v.url}`)).toEqual([
      'GET https://api.yunle.fun/v1/account/me',
      'GET https://api.yunle.fun/v1/billing/purchases/paid-app',
    ])
    expect(response.headers.get('cache-control')).toBe('private, no-store')
  })
  it('delegates the verified bearer directly to Guangzhou main-api deductions and verifies entitlement', async () => {
    const response = await post({ action: 'purchase', appId: 'paid-app', expectedCoinCost: 10 })
    expect(response.status).toBe(200)
    expect(await response.json()).toMatchObject({ state: 'allowed', reason: 'purchased', balance: 90 })
    expect(calls[2]).toMatchObject({
      url: 'https://api.yunle.fun/v1/billing/coins/deductions',
      method: 'POST',
      redirect: 'error',
      headers: { Authorization: 'Bearer fixture-only' },
      body: { appId: 'paid-app', amount: 10, bizId: 'purchase:paid-app' },
    })
    expect(calls[2]!.body).not.toHaveProperty('userId')
    expect(calls[2]!.body).not.toHaveProperty('serviceToken')
  })
  it('rejects a suspended account before invoking the ledger', async () => {
    status = 'BLOCKED'
    const response = await post({ action: 'purchase', appId: 'paid-app', expectedCoinCost: 10 })
    expect(response.status).toBe(403)
    expect(calls).toEqual([])
  })
  it('rejects caller UID or price authority rather than forwarding it', async () => {
    const response = await post({ action: 'purchase', appId: 'paid-app', expectedCoinCost: 10, userId: 'victim', amount: 1 })
    expect(response.status).toBe(400)
    expect(calls).toEqual([])
  })
})
