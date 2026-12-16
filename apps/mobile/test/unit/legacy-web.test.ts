import { createApp, createRouter, toWebHandler } from 'h3'
import { describe, expect, it } from 'vitest'
import legacyWeb from '../../server/middleware/00-legacy-web'
import callback from '../../server/routes/auth/callback.get'
import workshop from '../../server/routes/w/[id].get'

const serve = toWebHandler(createApp().use(legacyWeb).use(createRouter()
  .get('/auth/callback', callback)
  .get('/w/:id', workshop)))
const get = (path: string) => serve(new Request(`https://apps.yunle.fun${path}`))

describe('retired browser routes', () => {
  it.each(['GET', 'POST', 'OPTIONS'])('rejects retired ticket requests before the HTML fallback for %s', async (method) => {
    const response = await serve(new Request('https://apps.yunle.fun/api/auth/sso/resolve?state=secret', { method }))
    expect(response.status).toBe(404)
    expect(response.headers.get('cache-control')).toBe('no-store')
    expect(await response.json()).toEqual({ error: 'not_found' })
  })

  it.each(['/api', '/api/features', '/api/apps/public', '/api/home-screen', '/api/wx/auth/login/ticket', '/api/login', '/api/_auth/session'])('does not handle %s on the landing host', async (path) => {
    const response = await get(path)
    expect(response.status).toBe(404)
    expect(await response.json()).toEqual({ error: 'not_found' })
  })

  it('returns only the native callback parameters to the app', async () => {
    const response = await get('/auth/callback?code=a%26b&state=app-123&extra=secret')
    expect(response.headers.get('location')).toBe('yunlefun://auth/callback?code=a%26b&state=app-123')
    expect(response.headers.get('cache-control')).toContain('no-store')
  })

  it.each(['code=x&state=web', 'code=x&code=y&state=app-123', 'error=denied'])('restarts login without leaking %s', async (query) => {
    const response = await get(`/auth/callback?${query}`)
    expect(response.headers.get('location')).toBe('https://www.yunle.fun/login')
    expect(response.headers.get('referrer-policy')).toBe('no-referrer')
  })

  it.each(['contact', 'tickets', 'feedback', 'roadmap'])('falls back to the same Support page for %s', async (path) => {
    const response = await get(`/ulink/support/${path}?product=cook&access=secret&redirect=https://invalid.example`)
    expect(response.headers.get('location')).toBe(`https://support.yunle.fun/${path}${path === 'tickets' ? '' : '?product=cook'}`)
    expect(response.headers.get('referrer-policy')).toBe('no-referrer')
  })

  it('keeps the feedback entry connected to support', async () => {
    expect((await get('/feedback')).headers.get('location')).toBe('https://support.yunle.fun/')
  })

  it('validates workshop identifiers before embedding a native link', async () => {
    expect(await (await get('/w/abc234')).text()).toContain('yunlefun://workshop/ABC234')
    expect(await (await get('/w/abc234')).text()).toContain('https://www.yunle.fun/workshops/ABC234')
    expect((await get('/w/invalid')).status).toBe(404)
  })

  it.each([
    ['/tabs/apps/', '/apps'],
    ['/tabs/home', '/home'],
    ['/charts/weekly', '/charts/weekly'],
    ['/user/workshop', '/workshops'],
    ['/user/workshops', '/workshops'],
    ['/accounts', '/accounts'],
    ['/user/reports', '/reports'],
    ['/recent', '/recent'],
    ['/developer/console', '/developer/console'],
    ['/scan', '/scan'],
    ['/workshop/new', '/apps/new'],
    ['/workshop/card/edit', '/apps/card/edit'],
    ['/workshop/bad%2Fslug/edit', '/explore'],
    ['/login?redirect=https://example.com', '/login'],
  ])('maps %s to the official site', async (path, target) => {
    expect((await get(path)).headers.get('location')).toBe(`https://www.yunle.fun${target}`)
  })
})
