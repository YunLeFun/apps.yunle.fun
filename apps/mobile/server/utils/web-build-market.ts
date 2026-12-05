import type { H3Event } from 'h3'
import type { ServerAuthUser } from './cloudbase-auth'
import type { AppRecord } from '~/types/app'
import { createError, getRequestHeader } from 'h3'
import { resolveMainApiOrigin } from './account-api'
import { parseBearerToken } from './cloudbase-auth'
import { webBuildVersionUrl } from './web-build-config'
import { getWebBuildForSubmission } from './web-build-storage'

const RESERVED_SHORT_NAMES = new Set(['admin', 'api', 'apps', 'app', 'new', 'edit', 'login', 'logout', 'signup', 'register', 'settings', 'account', 'support', 'help', 'market', 'workshop', 'public', 'official', 'yunlefun', 'u'])
const MAIN_API_TIMEOUT_MS = 10_000

function normalizeMarketShortName(value: unknown): string {
  const name = typeof value === 'string' ? value.trim().toLowerCase() : ''
  if (!/^[a-z][a-z0-9-]{1,49}$/.test(name) || RESERVED_SHORT_NAMES.has(name)) {
    throw createError({
      statusCode: 400,
      statusMessage: '市场短名须为 2–50 位小写字母、数字或连字符，以字母开头，且不能使用系统保留名称',
      data: { code: 'MARKET_SHORT_NAME_INVALID' },
    })
  }
  return name
}

interface OwnedAppResponse {
  app: AppRecord & {
    writeVersion?: string
    yunlefunListing?: { shortName?: string } | null
  }
}

async function callMainApi<T>(
  origin: string,
  path: string,
  token: string,
  options: { method?: 'GET' | 'POST', body?: unknown, ifMatch?: string, allowNotFound?: boolean } = {},
): Promise<T | null> {
  const headers: Record<string, string> = {
    authorization: `Bearer ${token}`,
    accept: 'application/json',
  }
  if (options.ifMatch)
    headers['if-match'] = options.ifMatch
  if (options.body !== undefined)
    headers['content-type'] = 'application/json'

  let response: Response
  try {
    response = await fetch(`${origin}${path}`, {
      method: options.method ?? 'GET',
      headers,
      body: options.body !== undefined ? JSON.stringify(options.body) : undefined,
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(MAIN_API_TIMEOUT_MS),
    })
  }
  catch {
    throw createError({ statusCode: 503, message: '应用目录服务暂不可用' })
  }

  if (options.allowNotFound && response.status === 404)
    return null

  const payload = await response.json().catch(() => null) as Record<string, unknown> | null
  if (!response.ok) {
    const message = typeof payload?.message === 'string' && payload.message.trim()
      ? payload.message
      : '应用投稿失败'
    throw createError({
      statusCode: response.status,
      statusMessage: message,
      message,
      ...(payload?.data && typeof payload.data === 'object' ? { data: payload.data } : {}),
    })
  }

  return payload as T
}

export async function submitWebBuildToMarket(
  user: ServerAuthUser,
  id: string,
  revision: unknown,
  shortName: unknown,
  event?: H3Event,
) {
  const token = event ? parseBearerToken(getRequestHeader(event, 'authorization')) : ''
  if (!token)
    throw createError({ statusCode: 401, message: '请先登录' })

  const { page, releaseId } = await getWebBuildForSubmission(id, user.uid, revision)
  const origin = resolveMainApiOrigin(event ? (useRuntimeConfig(event) as Record<string, unknown>) : {})
  const slug = `web-build-${id}`

  const existingRes = await callMainApi<OwnedAppResponse>(
    origin,
    `/v1/apps/mine/${encodeURIComponent(slug)}`,
    token,
    { allowNotFound: true },
  )
  const existing = existingRes?.app ?? null
  const reservedName = existing?.yunlefunListing?.shortName ?? normalizeMarketShortName(shortName)
  const websiteUrl = webBuildVersionUrl(id, releaseId)
  const input = {
    name: page.title,
    description: page.description,
    slug,
    websiteUrl,
    privacyPolicyUrl: 'https://www.yunle.fun/docs/privacy-policy',
    supportUrl: 'https://apps.yunle.fun/feedback',
    emoji: '🌐',
    category: '其他',
    audience: 'public',
    webBuildId: id,
  }

  let app: OwnedAppResponse['app']
  if (!existing) {
    const created = await callMainApi<OwnedAppResponse>(origin, '/v1/apps/submissions', token, {
      method: 'POST',
      body: input,
    })
    app = created!.app
  }
  else if (existing.websiteUrl !== websiteUrl || existing.publicationStatus !== 'published') {
    const updated = await callMainApi<OwnedAppResponse>(
      origin,
      `/v1/apps/${encodeURIComponent(existing._id)}/submissions`,
      token,
      {
        method: 'POST',
        ifMatch: existing.writeVersion ? `"${existing.writeVersion}"` : undefined,
        body: input,
      },
    )
    app = updated!.app
  }
  else {
    app = existing
  }

  await callMainApi(origin, `/v1/apps/${encodeURIComponent(app._id)}/public-market`, token, {
    method: 'POST',
    ifMatch: app.writeVersion ? `"${app.writeVersion}"` : undefined,
    body: {
      shortName: reservedName,
      webBuildId: id,
      expectedReleaseId: releaseId,
    },
  })
  return { slug }
}
