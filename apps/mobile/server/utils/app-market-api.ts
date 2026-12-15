import type { H3Event } from 'h3'
import type { AppRecord } from '~/types/app'
import { createError, getRequestHeader, setResponseHeader } from 'h3'
import { resolveMainApiOrigin } from './account-api'
import { parseBearerToken } from './cloudbase-auth'

const APP_MARKET_TIMEOUT_MS = 10_000

export interface ProxyAppMarketOptions {
  method?: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE'
  query?: Record<string, string | number | undefined>
  body?: unknown
  forwardAuth?: 'none' | 'optional' | 'required'
  forwardIfMatch?: boolean
  privateCache?: boolean
  fetchImpl?: typeof globalThis.fetch
}

function resolveOriginFromEvent(event: H3Event): string {
  const config = typeof useRuntimeConfig === 'function'
    ? (useRuntimeConfig(event) as Record<string, unknown>)
    : {}
  return resolveMainApiOrigin(config)
}

function buildTargetUrl(origin: string, path: string, query?: Record<string, string | number | undefined>): string {
  const url = new URL(`${origin}${path}`)
  if (query) {
    for (const [key, value] of Object.entries(query)) {
      if (value !== undefined && value !== '')
        url.searchParams.set(key, String(value))
    }
  }
  return url.toString()
}

function isPlainRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function extractUpstreamError(statusCode: number, payload: unknown): { message: string, data?: Record<string, unknown> } {
  if (!isPlainRecord(payload))
    return { message: statusCode >= 500 ? '应用目录服务暂不可用' : '请求失败' }

  const message = typeof payload.message === 'string' && payload.message.trim()
    ? payload.message
    : (typeof payload.statusMessage === 'string' && payload.statusMessage.trim()
        ? payload.statusMessage
        : (statusCode >= 500 ? '应用目录服务暂不可用' : '请求失败'))

  const nestedData = isPlainRecord(payload.data) ? payload.data : null
  const extraData: Record<string, unknown> = {}
  if (nestedData)
    Object.assign(extraData, nestedData)
  if (typeof payload.code === 'string' && !('code' in extraData))
    extraData.code = payload.code
  if (typeof payload.reasonCode === 'string' && !('reasonCode' in extraData))
    extraData.reasonCode = payload.reasonCode
  if ('current' in payload && payload.current !== undefined && !('current' in extraData))
    extraData.current = payload.current

  return {
    message,
    ...(Object.keys(extraData).length ? { data: extraData } : {}),
  }
}

export async function proxyAppMarket<T = Record<string, unknown>>(
  event: H3Event,
  path: string,
  options: ProxyAppMarketOptions = {},
): Promise<T> {
  const forwardAuth = options.forwardAuth ?? 'none'
  const privateCache = options.privateCache ?? (forwardAuth !== 'none')
  if (!event.node?.res?.headersSent)
    setResponseHeader(event, 'Cache-Control', privateCache ? 'private, no-store' : 'no-store')

  const headers: Record<string, string> = {
    accept: 'application/json',
  }

  const rawAuth = getRequestHeader(event, 'authorization')
  if (forwardAuth === 'required') {
    const token = parseBearerToken(rawAuth)
    if (!token)
      throw createError({ statusCode: 401, message: '请先登录' })
    headers.authorization = `Bearer ${token}`
  }
  else if (forwardAuth === 'optional' && rawAuth !== undefined) {
    headers.authorization = rawAuth
  }

  if (options.forwardIfMatch) {
    const ifMatch = getRequestHeader(event, 'if-match')?.trim()
    if (ifMatch)
      headers['if-match'] = ifMatch
  }

  const method = options.method ?? 'GET'
  let bodyString: string | undefined
  if (options.body !== undefined && method !== 'GET' && method !== 'DELETE') {
    headers['content-type'] = 'application/json'
    bodyString = JSON.stringify(options.body)
  }

  const origin = resolveOriginFromEvent(event)
  const targetUrl = buildTargetUrl(origin, path, options.query)
  const fetcher = options.fetchImpl ?? globalThis.fetch

  let response: Response
  try {
    response = await fetcher(targetUrl, {
      method,
      headers,
      body: bodyString,
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(APP_MARKET_TIMEOUT_MS),
    })
  }
  catch {
    throw createError({ statusCode: 503, message: '应用目录服务暂不可用' })
  }

  const payload = await response.json().catch(() => null) as unknown
  if (!response.ok) {
    const extracted = extractUpstreamError(response.status, payload)
    throw createError({
      statusCode: response.status,
      statusMessage: extracted.message,
      message: extracted.message,
      ...(extracted.data ? { data: extracted.data } : {}),
    })
  }

  return payload as T
}

export async function fetchMainApiPublicAppByKey(
  key: string,
  origin: string,
  fetcher: typeof globalThis.fetch = globalThis.fetch,
): Promise<AppRecord | null> {
  const normalizedKey = key.trim()
  if (!normalizedKey)
    return null
  let response: Response
  try {
    response = await fetcher(`${origin.replace(/\/+$/, '')}/v1/apps/public/${encodeURIComponent(normalizedKey)}`, {
      method: 'GET',
      headers: { accept: 'application/json' },
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(APP_MARKET_TIMEOUT_MS),
    })
  }
  catch {
    throw createError({ statusCode: 503, message: '暂时无法核对应用权益，请稍后重试' })
  }

  if (response.status === 404)
    return null
  if (!response.ok)
    throw createError({ statusCode: 503, message: '暂时无法核对应用权益，请稍后重试' })

  const payload = await response.json().catch(() => null) as { app?: AppRecord } | null
  return payload?.app && isPlainRecord(payload.app) ? payload.app : null
}
