import { expect, test } from '@playwright/test'

test('landing page links to the official site without the retired shell', async ({ page }) => {
  await page.goto('/?showcase', { waitUntil: 'domcontentloaded' })
  await expect(page.locator('a[href="https://www.yunle.fun/explore"]').first()).toBeAttached()
  await expect(page.locator('a[href^="/tabs/"]')).toHaveCount(0)
})

test('legacy routes redirect without swallowing local services', async ({ request }) => {
  for (const [path, destination] of [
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
    ['/workshop/todo/edit', '/apps/todo/edit'],
    ['/login?code=private', '/login'],
  ] as const) {
    const response = await request.get(path, { maxRedirects: 0 })
    expect(response.status()).toBe(302)
    expect(response.headers().location).toBe(`https://www.yunle.fun${destination}`)
  }
  const retired = await request.post('/api/auth/sso/resolve', { data: {} })
  expect(retired.status()).toBe(404)
  expect(await retired.json()).toEqual({ error: 'not_found' })
  for (const path of ['/api/login-options', '/api/apps/public', '/api/wx/auth/login/ticket']) {
    const response = await request.get(path)
    expect(response.status()).toBe(404)
    expect(response.headers()['cache-control']).toContain('no-store')
  }
  const workshop = await request.get('/w/abc234')
  expect(await workshop.text()).toContain('yunlefun://workshop/ABC234')
  expect((await request.get('/w/invalid')).status()).toBe(404)
})

test('WeChat confirmation page remains available', async ({ page }) => {
  await page.route('https://res.wx.qq.com/**', route => route.abort())
  await page.goto('/mobile/wx/login/confirm')
  await expect(page).toHaveTitle(/微信登录确认/)
  await expect(page.locator('.weui-msg__title')).toHaveText(/授权登录/)
})
