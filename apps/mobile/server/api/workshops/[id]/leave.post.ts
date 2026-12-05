import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'

export default defineEventHandler((event) => {
  const workshopId = getRouterParam(event, 'id')?.trim().toUpperCase() || ''
  if (!workshopId)
    throw createError({ statusCode: 400, message: '个人工坊 ID 必填' })
  return proxyAppMarket(event, `/v1/workshops/${encodeURIComponent(workshopId)}/leave`, {
    method: 'POST',
    forwardAuth: 'required',
  })
})
