import { Buffer } from 'node:buffer'
import { createError, readRawBody, setResponseHeader } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store')
  const raw = await readRawBody(event)
  if (!raw || Buffer.byteLength(raw, 'utf8') > 512 * 1024)
    throw createError({ statusCode: 400, message: '云居同步参数不正确' })

  let body: unknown
  try {
    body = JSON.parse(raw)
  }
  catch {
    throw createError({ statusCode: 400, message: '云居同步参数不正确' })
  }

  return proxyAppMarket(event, '/v1/apps/home-screen', {
    method: 'PUT',
    body,
    forwardAuth: 'required',
    privateCache: true,
  })
})
