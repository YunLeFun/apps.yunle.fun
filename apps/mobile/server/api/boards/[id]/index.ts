import { Buffer } from 'node:buffer'
import { createError, getRouterParam, readRawBody, setResponseHeader } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'
import { boardId } from '../../../utils/conversation-boards'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store')
  const { method } = event
  if (method !== 'GET' && method !== 'PUT' && method !== 'PATCH') {
    setResponseHeader(event, 'Allow', 'GET, PUT, PATCH')
    throw createError({ statusCode: 405, message: '请求方法不可用' })
  }

  const id = boardId(getRouterParam(event, 'id'))
  if (method === 'GET') {
    return proxyAppMarket(event, `/v1/apps/boards/${id}`, {
      method: 'GET',
      forwardAuth: 'required',
      privateCache: true,
    })
  }

  const body = await readRawBody(event)
  if (!body || Buffer.byteLength(body) > 1024)
    throw createError({ statusCode: 400, message: '棋局请求格式错误' })
  let input: unknown
  try {
    input = JSON.parse(body)
  }
  catch {
    throw createError({ statusCode: 400, message: '棋局请求格式错误' })
  }

  return proxyAppMarket(event, `/v1/apps/boards/${id}`, {
    method,
    body: input,
    forwardAuth: 'required',
    privateCache: true,
  })
})
