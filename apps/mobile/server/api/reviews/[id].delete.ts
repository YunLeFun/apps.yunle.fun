import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler((event) => {
  const id = getRouterParam(event, 'id')?.trim()
  if (!id)
    throw createError({ statusCode: 400, message: '缺少评论 ID' })
  return proxyAppMarket(event, `/v1/reviews/${encodeURIComponent(id)}`, {
    method: 'DELETE',
    forwardAuth: 'required',
  })
})
