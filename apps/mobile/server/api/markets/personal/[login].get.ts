import { createError, getRouterParam } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'

const LOGIN_PATTERN = /^[\w.-]{1,64}$/

export default defineEventHandler((event) => {
  const login = getRouterParam(event, 'login')?.trim() || ''
  if (!LOGIN_PATTERN.test(login))
    throw createError({ statusCode: 400, message: '用户标识无效' })
  return proxyAppMarket(event, `/v1/markets/personal/${encodeURIComponent(login)}`, { privateCache: false })
})
