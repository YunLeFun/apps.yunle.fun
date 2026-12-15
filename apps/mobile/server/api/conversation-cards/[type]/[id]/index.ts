import { Buffer } from 'node:buffer'
import { createError, getRouterParam, readRawBody, setResponseHeader } from 'h3'
import { proxyAppMarket } from '../../../../utils/app-market-api'
import { cardReference } from '../../../../utils/conversation-cards'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store')
  if (event.method !== 'GET' && event.method !== 'PATCH') {
    setResponseHeader(event, 'Allow', 'GET, PATCH')
    throw createError({ statusCode: 405, message: '请求方法不可用' })
  }

  const reference = cardReference(getRouterParam(event, 'type'), getRouterParam(event, 'id'))
  const upstreamPath = `/v1/apps/conversation-cards/${encodeURIComponent(reference.type)}/${reference.instanceId}`

  if (event.method === 'GET') {
    return proxyAppMarket(event, upstreamPath, {
      method: 'GET',
      forwardAuth: 'required',
      privateCache: true,
    })
  }

  const body = await readRawBody(event)
  if (!body || Buffer.byteLength(body) > 1024)
    throw createError({ statusCode: 400, message: '卡片动作格式错误' })
  let action: unknown
  try {
    action = JSON.parse(body)
  }
  catch {
    throw createError({ statusCode: 400, message: '卡片动作格式错误' })
  }

  return proxyAppMarket(event, upstreamPath, {
    method: 'PATCH',
    body: action,
    forwardAuth: 'required',
    privateCache: true,
  })
})
