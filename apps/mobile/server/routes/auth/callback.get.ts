import { defineEventHandler, getQuery, sendRedirect, setResponseHeaders } from 'h3'

export default defineEventHandler((event) => {
  setResponseHeaders(event, { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' })
  const { code, state, error } = getQuery(event)
  if (!error && typeof code === 'string' && code && typeof state === 'string' && state.startsWith('app-')) {
    const params = new URLSearchParams({ code, state })
    return sendRedirect(event, `yunlefun://auth/callback?${params}`, 302)
  }

  // Old browser PKCE sessions cannot be resumed on another origin.
  return sendRedirect(event, 'https://www.yunle.fun/login', 302)
})
