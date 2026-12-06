import type { H3Event } from 'h3'
import process from 'node:process'
import { createError, getRequestHeader } from 'h3'
import { DEFAULT_CLOUDBASE_ENV_ID } from '~/constants/cloudbase'
import { parseBearerToken } from './cloudbase-auth'
import { resolveCloudbaseEnvId } from './cloudbase-config'

export const DEFAULT_ACCOUNT_API_ORIGIN = 'https://api.yunle.fun'
const CLOUDBASE_ORIGIN_FLAGS = new Set(['cloudbase', 'sdk'])

export type AccountApiTarget
  = { mode: 'guangzhou', origin: string }
    | { mode: 'cloudbase', url: string }

function normalizeHttpOrigin(raw: unknown): string | null {
  if (typeof raw !== 'string')
    return null
  const trimmed = raw.trim().replace(/\/+$/, '')
  if (!trimmed)
    return null
  try {
    const url = new URL(trimmed)
    const isLoopback = url.protocol === 'http:' && url.hostname === '127.0.0.1'
    if ((url.protocol !== 'https:' && !isLoopback) || url.username || url.password || url.pathname !== '/' || url.search || url.hash)
      return null
    return url.origin
  }
  catch {
    return null
  }
}

export function resolveAccountApiTarget(
  config: Record<string, unknown>,
  env: Record<string, string | undefined> = process.env,
): AccountApiTarget | null {
  const configured = typeof config.accountApiOrigin === 'string' && config.accountApiOrigin.trim()
    ? config.accountApiOrigin.trim()
    : (env.NUXT_ACCOUNT_API_ORIGIN || '').trim()
  const tcbEnv = resolveCloudbaseEnvId(config as Parameters<typeof resolveCloudbaseEnvId>[0], env)

  if (configured) {
    if (CLOUDBASE_ORIGIN_FLAGS.has(configured.toLowerCase())) {
      return /^[\w-]+$/.test(tcbEnv)
        ? { mode: 'cloudbase', url: `https://${tcbEnv}.api.tcloudbasegateway.com/v1/functions/account-api` }
        : null
    }
    const origin = normalizeHttpOrigin(configured)
    return origin ? { mode: 'guangzhou', origin } : null
  }

  if (tcbEnv === DEFAULT_CLOUDBASE_ENV_ID)
    return { mode: 'guangzhou', origin: DEFAULT_ACCOUNT_API_ORIGIN }

  return /^[\w-]+$/.test(tcbEnv)
    ? { mode: 'cloudbase', url: `https://${tcbEnv}.api.tcloudbasegateway.com/v1/functions/account-api` }
    : null
}

export function resolveMainApiOrigin(
  config: Record<string, unknown>,
  env: Record<string, string | undefined> = process.env,
): string {
  const configured = typeof config.accountApiOrigin === 'string' && config.accountApiOrigin.trim()
    ? config.accountApiOrigin.trim()
    : (env.NUXT_ACCOUNT_API_ORIGIN || '').trim()
  if (configured && !CLOUDBASE_ORIGIN_FLAGS.has(configured.toLowerCase())) {
    const origin = normalizeHttpOrigin(configured)
    if (origin)
      return origin
  }
  return DEFAULT_ACCOUNT_API_ORIGIN
}

function resolveGuangzhouRestRequest(
  origin: string,
  fields: Record<string, unknown>,
): { url: string, method: 'GET' | 'POST', body?: string } {
  const { action, ...rest } = fields
  switch (action) {
    case 'getAccount':
      return { url: `${origin}/v1/account/me`, method: 'GET' }
    case 'deductCoin':
      return { url: `${origin}/v1/billing/coins/deductions`, method: 'POST', body: JSON.stringify(rest) }
    case 'checkWebBuildInvitePeer':
      return { url: `${origin}/v1/social/room-invites/peers/${encodeURIComponent(String(rest.targetId ?? ''))}`, method: 'GET' }
    default:
      throw new Error(`Unsupported Guangzhou account action: ${String(action ?? '')}`)
  }
}

export async function invokeAccountApi(event: H3Event, fields: Record<string, unknown>, unavailableMessage: string): Promise<unknown> {
  const token = parseBearerToken(getRequestHeader(event, 'authorization'))
  if (!token)
    throw createError({ statusCode: 401 })
  const unavailable = () => createError({ statusCode: 503, message: unavailableMessage })
  const target = resolveAccountApiTarget(useRuntimeConfig(event) as Record<string, unknown>)
  if (!target)
    throw unavailable()

  const request = target.mode === 'guangzhou'
    ? resolveGuangzhouRestRequest(target.origin, fields)
    : { url: target.url, method: 'POST' as const, body: JSON.stringify(fields) }

  let response: Response
  try {
    response = await fetch(request.url, {
      method: request.method,
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(20000),
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: 'application/json',
        ...(request.body !== undefined ? { 'Content-Type': 'application/json' } : {}),
      },
      ...(request.body !== undefined ? { body: request.body } : {}),
    })
  }
  catch {
    throw unavailable()
  }
  if (response.status === 401 || response.status === 403)
    throw createError({ statusCode: response.status })
  if (!response.ok)
    throw unavailable()
  try {
    return await response.json() as unknown
  }
  catch {
    throw unavailable()
  }
}
