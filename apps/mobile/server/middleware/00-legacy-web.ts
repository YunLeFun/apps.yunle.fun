import { defineEventHandler, getRequestURL, sendRedirect, setResponseHeader, setResponseStatus } from 'h3'
import { buildWwwAppRedirectUrl } from '../utils/www-redirect'

const destinations = new Map([
  ['/tabs', '/explore'],
  ['/tabs/home', '/explore'],
  ['/tabs/discovery', '/explore'],
  ['/tabs/apps', '/apps'],
  ['/tabs/me', '/profile'],
  ['/charts/weekly', '/explore'],
  ['/workshop', '/apps'],
  ['/workshop/new', '/apps/new'],
  ['/developer', '/developer'],
  ['/developer/console', '/developer'],
  ['/wallet', '/wallet'],
  ['/membership', '/pricing'],
  ['/accounts', '/profile'],
  ['/user/profile', '/profile'],
  ['/user/settings', '/settings'],
  ['/login', '/login'],
  ['/wx/login', '/login'],
  ['/about', '/'],
  ['/recent', '/explore'],
  ['/scan', '/download'],
  ['/user/reports', '/profile'],
  ['/user/workshop', '/download'],
  ['/user/workshops', '/download'],
])

export default defineEventHandler((event) => {
  const path = getRequestURL(event).pathname.replace(/\/$/, '')
  // Do not let the SPA fallback turn retired authentication calls into HTML successes.
  if (/^\/(?:api\/)?auth\/sso(?:\/|$)/i.test(path)) {
    setResponseStatus(event, 404)
    setResponseHeader(event, 'Cache-Control', 'no-store')
    return { error: 'not_found' }
  }
  if (event.method !== 'GET' && event.method !== 'HEAD')
    return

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
