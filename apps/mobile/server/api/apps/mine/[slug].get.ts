import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'

export default defineEventHandler((event) => {
  const slug = getRouterParam(event, 'slug')?.trim()
  if (!slug)
    throw createError({ statusCode: 400, statusMessage: 'slug 必填' })
  return proxyAppMarket(event, `/v1/apps/mine/${encodeURIComponent(slug)}`, { forwardAuth: 'required' })
})
