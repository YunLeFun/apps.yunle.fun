import { getRequestURL, sendRedirect } from 'h3'
import { buildWwwAppRedirectUrl } from '../../utils/www-redirect'

export default defineEventHandler((event) => {
  const slug = getRouterParam(event, 'slug') ?? ''
  const requestUrl = getRequestURL(event)
  return sendRedirect(event, buildWwwAppRedirectUrl(slug, requestUrl.search), 301)
})
