import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

const WORKSHOP_ID_PATTERN = /^[2-9A-HJKMNP-Z]{6}$/

export default defineEventHandler((event) => {
  const workshopId = getRouterParam(event, 'id')?.trim().toUpperCase() || ''
  if (!WORKSHOP_ID_PATTERN.test(workshopId))
    throw createError({ statusCode: 404, message: '个人工坊不存在' })
  return proxyAppMarket(event, `/v1/workshops/${encodeURIComponent(workshopId)}`, {
    forwardAuth: 'optional',
    privateCache: true,
  })
})
