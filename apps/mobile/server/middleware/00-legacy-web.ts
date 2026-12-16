import { defineEventHandler, getRequestURL, sendRedirect, setResponseHeader, setResponseStatus } from 'h3'
import { buildWwwAppRedirectUrl } from '../utils/www-redirect'

const destinations = new Map([
  ['/tabs', '/explore'],
  ['/tabs/home', '/home'],
  ['/tabs/discovery', '/explore'],
  ['/tabs/apps', '/apps'],
  ['/tabs/me', '/profile'],
  ['/charts/weekly', '/charts/weekly'],
  ['/workshop', '/apps'],
  ['/workshop/new', '/apps/new'],
  ['/developer', '/developer'],
  ['/developer/console', '/developer/console'],
  ['/wallet', '/wallet'],
  ['/membership', '/pricing'],
  ['/accounts', '/accounts'],
  ['/user/profile', '/profile'],
  ['/user/settings', '/settings'],
  ['/login', '/login'],
  ['/wx/login', '/login'],
  ['/about', '/'],
  ['/recent', '/recent'],
  ['/scan', '/scan'],
  ['/user/reports', '/reports'],
  ['/user/workshop', '/workshops'],
  ['/user/workshops', '/workshops'],
])

export default defineEventHandler((event) => {
  const path = getRequestURL(event).pathname.replace(/\/$/, '')
  // Do not let the SPA fallback turn retired API calls into HTML successes.
  if (/^\/(?:api|auth\/sso)(?:\/|$)/i.test(path)) {
    setResponseStatus(event, 404)
    setResponseHeader(event, 'Cache-Control', 'no-store')
    return { error: 'not_found' }
  }
  if (event.method !== 'GET' && event.method !== 'HEAD')
    return

  // The associated apps domain handles explicit Safari opens from Support.
  const support = /^\/ulink\/support\/(contact|tickets|feedback|roadmap)$/.exec(path)
  if (support) {
    const target = new URL(`/${support[1]}`, 'https://support.yunle.fun')
    const products = getRequestURL(event).searchParams.getAll('product')
    if (support[1] !== 'tickets' && products.length === 1 && products[0] && /^[a-z][a-z0-9-]{0,31}$/.test(products[0]))
      target.searchParams.set('product', products[0])
    setResponseHeader(event, 'Referrer-Policy', 'no-referrer')
    setResponseHeader(event, 'Cache-Control', 'no-store')
    return sendRedirect(event, target.href, 302)
  }

  if (path === '/feedback' || path === '/help')
    return sendRedirect(event, 'https://support.yunle.fun/', 302)

  const destination = destinations.get(path)
  if (destination) {
    setResponseHeader(event, 'Referrer-Policy', 'no-referrer')
    return sendRedirect(event, `https://www.yunle.fun${destination}`, 302)
  }

  const workshop = /^\/workshop\/([^/]+)(\/edit)?$/.exec(path)
  if (workshop?.[1]) {
    const url = buildWwwAppRedirectUrl(workshop[1])
    const edit = workshop[2] && !url.endsWith('/explore')
    return sendRedirect(event, edit ? `${url}/edit` : url, 302)
  }
})
