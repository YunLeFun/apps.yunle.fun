import { createError, getRouterParam, readBody } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'

export default defineEventHandler(async (event) => {
  const appId = getRouterParam(event, 'id')?.trim()
  if (!appId)
    throw createError({ statusCode: 400, statusMessage: '应用 ID 必填' })
  return proxyAppMarket(event, `/v1/apps/${encodeURIComponent(appId)}/submissions`, {
    method: 'POST',
    forwardAuth: 'required',
    forwardIfMatch: true,
    body: await readBody(event),
  })
})
