import { createApp, createRouter, defineEventHandler, getRequestURL, getRouterParam, toWebHandler } from 'h3'
import { describe, expect, it, vi } from 'vitest'
import { buildWwwAppRedirectUrl, buildWwwDeveloperRedirectUrl } from '../../server/utils/www-redirect'

vi.stubGlobal('defineEventHandler', defineEventHandler)
vi.stubGlobal('getRouterParam', getRouterParam)

const { default: appDetailRedirect } = await import('../../server/routes/app/[slug].get')
const { default: developerRedirect } = await import('../../server/routes/developer/[login].get')

const app = createApp()
const router = createRouter()
  .get('/app/:slug', appDetailRedirect)
  .get('/developer/:login', developerRedirect)
app.use(router)

const serve = toWebHandler(app)

describe('apps.yunle.fun retirement redirects to www.yunle.fun', () => {
  it('redirects public /app/:slug pages permanently to www.yunle.fun/apps/:slug', async () => {
    const response = await serve(new Request('https://apps.yunle.fun/app/todo?from=qr'))
    expect(response.status).toBe(301)
    expect(response.headers.get('location')).toBe('https://www.yunle.fun/apps/todo?from=qr')
  })

  it('reports the cloud region without changing the redirect', async () => {
    vi.stubEnv('TENCENTCLOUD_REGION', 'ap-guangzhou')
    try {
      const response = await serve(new Request('https://apps.yunle.fun/app/todo'))
      expect(response.headers.get('x-function-region')).toBe('ap-guangzhou')
      expect(response.status).toBe(301)
    }
    finally {
      vi.unstubAllEnvs()
    }
  })

  it('falls back to www.yunle.fun/explore when /app/:slug is invalid', async () => {
    const badChar = await serve(new Request('https://apps.yunle.fun/app/bad$slug'))
    expect(badChar.status).toBe(301)
    expect(badChar.headers.get('location')).toBe('https://www.yunle.fun/explore')

    expect(buildWwwAppRedirectUrl('..')).toBe('https://www.yunle.fun/explore')
    expect(buildWwwAppRedirectUrl('%2E%2E')).toBe('https://www.yunle.fun/explore')
    expect(buildWwwDeveloperRedirectUrl('..')).toBe('https://www.yunle.fun/explore')
  })

  it('redirects public /developer/:login pages permanently to www.yunle.fun/u/:login', async () => {
    const response = await serve(new Request('https://apps.yunle.fun/developer/YunYouJun'))
    expect(response.status).toBe(301)
    expect(response.headers.get('location')).toBe('https://www.yunle.fun/u/YunYouJun')
  })

  it('preserves getRequestURL helper compatibility', () => {
    expect(typeof getRequestURL).toBe('function')
  })
})
