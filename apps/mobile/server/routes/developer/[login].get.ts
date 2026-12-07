import { getRequestURL, sendRedirect } from 'h3'
import { buildWwwDeveloperRedirectUrl } from '../../utils/www-redirect'

export default defineEventHandler((event) => {
  const login = getRouterParam(event, 'login') ?? ''
  const requestUrl = getRequestURL(event)
  return sendRedirect(event, buildWwwDeveloperRedirectUrl(login, requestUrl.search), 301)
})
