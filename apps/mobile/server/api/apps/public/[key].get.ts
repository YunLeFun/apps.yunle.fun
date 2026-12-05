import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'

const PUBLIC_APP_KEY_RE = /^[\w.-]{1,128}$/

export default defineEventHandler((event) => {
  const key = getRouterParam(event, 'key')?.trim() || ''
  if (!PUBLIC_APP_KEY_RE.test(key)) {
    throw createError({
      statusCode: 400,
      statusMessage: '应用标识无效',
    })
  }
  return proxyAppMarket(event, `/v1/apps/public/${encodeURIComponent(key)}`, { privateCache: false })
})
