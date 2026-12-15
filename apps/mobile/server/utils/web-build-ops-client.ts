import { createError } from 'h3'
import { resolveMainApiOrigin } from './account-api'

export interface CasWriteWebBuildInput {
  id: string
  expectMissing?: boolean
  expectedRevision?: number
  expectedUpdatedAt?: number | null
  doc: Record<string, unknown>
}

export type CasWriteWebBuildResult
  = { ok: true, doc: Record<string, unknown> }
    | { ok: false, code: 'exists' | 'missing' | 'conflict' }

export interface PublishWebBuildReleaseInput {
  projectId: string
  expectedRevision: number
  releaseId: string
  releaseDoc: Record<string, unknown>
  projectDoc: Record<string, unknown>
}

export type PublishWebBuildReleaseResult
  = { ok: true, project: Record<string, unknown> }
    | { ok: false, code: 'missing' | 'conflict' }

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

function resolveOpsConfig(): { origin: string, token: string } {
  const config = typeof useRuntimeConfig === 'function'
    ? (useRuntimeConfig() as Record<string, unknown>)
    : {}
  const origin = normalizeHttpOrigin(config.webBuildInvitationOrigin) || resolveMainApiOrigin(config)
  const token = typeof config.webBuildInvitationToken === 'string' && config.webBuildInvitationToken.trim() === config.webBuildInvitationToken
    ? config.webBuildInvitationToken
    : ''
  if (token.length < 32)
    throw createError({ statusCode: 503, statusMessage: '网页存储服务暂未配置' })
  return { origin, token }
}

async function callWebBuildOps<T>(payload: Record<string, unknown>): Promise<T> {
  const { origin, token } = resolveOpsConfig()
  let response: Response
  try {
    response = await fetch(`${origin}/v1/service/web-builds/ops`, {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${token}`,
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: JSON.stringify(payload),
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(10_000),
    })
  }
  catch {
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })
  }
  if (!response.ok)
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })
  try {
    return await response.json() as T
  }
  catch {
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })
  }
}

export async function listWebBuildDocs(uid: string, includeShared: boolean): Promise<Record<string, unknown>[]> {
  const result = await callWebBuildOps<{ items?: unknown }>({ op: 'list', uid, includeShared })
  if (!Array.isArray(result?.items))
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })
  return result.items as Record<string, unknown>[]
}

export async function getWebBuildDoc(id: string): Promise<Record<string, unknown> | null> {
  const result = await callWebBuildOps<{ doc?: unknown }>({ op: 'get', id })
  return result?.doc && typeof result.doc === 'object' && !Array.isArray(result.doc)
    ? result.doc as Record<string, unknown>
    : null
}

export async function reserveWebBuildQuota(quotaId: string, limit: number): Promise<{ ok: boolean, count: number }> {
  const result = await callWebBuildOps<{ ok?: unknown, count?: unknown }>({ op: 'reserveQuota', quotaId, limit })
  if (typeof result?.ok !== 'boolean' || typeof result.count !== 'number')
    throw createError({ statusCode: 503, statusMessage: '暂时无法核对网页配额' })
  return { ok: result.ok, count: result.count }
}

export async function casWriteWebBuildDoc(input: CasWriteWebBuildInput): Promise<CasWriteWebBuildResult> {
  return callWebBuildOps<CasWriteWebBuildResult>({
    op: 'casWrite',
    ...input,
  })
}

export async function publishWebBuildReleaseDoc(input: PublishWebBuildReleaseInput): Promise<PublishWebBuildReleaseResult> {
  return callWebBuildOps<PublishWebBuildReleaseResult>({
    op: 'publishRelease',
    ...input,
  })
}

export async function fetchPublicWebBuild(
  id: string,
  version?: string,
): Promise<{ releaseId: string, sha256: string }> {
  const config = typeof useRuntimeConfig === 'function'
    ? (useRuntimeConfig() as Record<string, unknown>)
    : {}
  const origin = resolveMainApiOrigin(config)
  const path = version
    ? `/v1/apps/web-builds/public/${id}/${version}`
    : `/v1/apps/web-builds/public/${id}`

  let response: Response
  try {
    response = await fetch(`${origin}${path}`, {
      method: 'GET',
      headers: { Accept: 'application/json' },
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(10_000),
    })
  }
  catch {
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })
  }

  if (response.status === 404)
    throw createError({ statusCode: 404, statusMessage: '网页不存在或已停用' })
  if (!response.ok)
    throw createError({ statusCode: 503, statusMessage: '暂时无法读取网页' })

  const payload = await response.json().catch(() => null) as Record<string, unknown> | null
  if (
    !payload
    || typeof payload.releaseId !== 'string'
    || typeof payload.sha256 !== 'string'
    || !/^[a-f0-9]{64}$/.test(payload.sha256)
  ) {
    throw createError({ statusCode: 404, statusMessage: '网页不存在或已停用' })
  }

  return {
    releaseId: payload.releaseId,
    sha256: payload.sha256,
  }
}
