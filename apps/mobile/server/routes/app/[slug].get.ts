import process from 'node:process'
import { getRequestURL, sendRedirect, setResponseHeader } from 'h3'
import { buildWwwAppRedirectUrl } from '../../utils/www-redirect'

export default defineEventHandler((event) => {
  const region = process.env.TENCENTCLOUD_REGION || ''
  setResponseHeader(event, 'x-function-region', /^[a-z]{2}-[a-z]+$/.test(region) ? region : 'unknown')
  const slug = getRouterParam(event, 'slug') ?? ''
  const requestUrl = getRequestURL(event)
  return sendRedirect(event, buildWwwAppRedirectUrl(slug, requestUrl.search), 301)
})
