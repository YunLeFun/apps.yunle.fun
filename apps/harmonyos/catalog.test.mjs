import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = readFileSync(new URL('./entry/src/main/ets/Catalog.ets', import.meta.url), 'utf8')
const { catalog, guestUrl, permittedNavigation, GuestBridge } =
  await import('data:text/javascript,' + encodeURIComponent(stripTypeScriptTypes(source)))
const url = 'https://cook.yunle.fun/home'
const app = {
  _id: 'one', name: '云食册', marketShortName: 'cook', websiteUrl: url,
  accessMode: 'public', isPublic: true, isOfficial: true, status: 'approved',
  publicationStatus: 'published', audience: 'public',
}
assert.deepEqual(catalog(JSON.stringify({ items: [{ ...app, isPublic: false }, app, app] })), [app])
assert.throws(() => catalog('{}'))
assert.equal(guestUrl(app), url)
for (const change of [{ accessMode: 'login_required' }, { coinCost: 1 }, { requiresMembership: true },
  { websiteUrl: 'https://cook.yunle.fun.example/' }, { isOfficial: false }, { isUnavailable: true }]) {
  assert.equal(guestUrl({ ...app, ...change }), '')
}
assert.equal(permittedNavigation(url, 'https://cook.yunle.fun/next'), true)
for (const next of ['file:///tmp', 'https://cook.yunle.fun@evil.com/', 'https://cook.yunle.fun.evil.com/', 'javascript:void(0)']) {
  assert.equal(permittedNavigation(url, next), false)
}
assert.equal(new GuestBridge().platform(), 'yunlefun-harmony-guest')
if (process.argv[2]) {
  const apps = catalog(readFileSync(process.argv[2], 'utf8'))
  assert.ok(apps.length > 0 && apps.some(guestUrl))
  console.log('Public entries', apps.length, 'guest entries', apps.filter(guestUrl).length)
}
