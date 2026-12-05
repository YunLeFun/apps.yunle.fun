import { createError, getQuery } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler((event) => {
  const appKey = String(getQuery(event).appKey || '').trim()
  if (!appKey)
    throw createError({ statusCode: 400, message: '缺少应用标识' })
  return proxyAppMarket(event, '/v1/reviews', {
    query: { appKey },
    forwardAuth: 'optional',
    privateCache: true,
  })
})
