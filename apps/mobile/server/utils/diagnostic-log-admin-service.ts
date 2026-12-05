import type {
  DiagnosticLogAdminQuery,
  DiagnosticLogUploadDetail,
  DiagnosticLogUploadSummary,
} from './diagnostic-logs'
import { createError } from 'h3'
import {
  normalizeDiagnosticLogUploadDetail,
  normalizeDiagnosticLogUploadSummary,
} from './diagnostic-logs'

export interface DiagnosticMainApiTarget {
  origin: string
  internalToken: string
}

function buildAdminHeaders(internalToken: string): Record<string, string> {
  if (!internalToken)
    throw createError({ statusCode: 503, message: '诊断日志管理凭据未配置' })
  return {
    authorization: `Bearer ${internalToken}`,
    accept: 'application/json',
  }
}

export async function listActiveDiagnosticLogUploads(
  target: DiagnosticMainApiTarget,
  input: DiagnosticLogAdminQuery,
  fetchImpl: typeof globalThis.fetch = globalThis.fetch,
): Promise<DiagnosticLogUploadSummary[]> {
  const search = new URLSearchParams()
  if (input.supportCode)
    search.set('supportCode', input.supportCode)
  if (input.uid)
    search.set('uid', input.uid)
  search.set('limit', String(input.limit))

  const response = await fetchImpl(`${target.origin}/v1/diagnostics/admin/logs?${search.toString()}`, {
    method: 'GET',
    headers: buildAdminHeaders(target.internalToken),
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.timeout(10_000),
  })
  if (!response.ok)
    throw createError({ statusCode: 502, message: '查询诊断日志失败' })

  const payload = await response.json().catch(() => null) as { items?: unknown } | null
  const items = Array.isArray(payload?.items) ? payload.items : []
  return items
    .map(normalizeDiagnosticLogUploadSummary)
    .filter((upload): upload is DiagnosticLogUploadSummary => upload !== null)
}

export async function getActiveDiagnosticLogUpload(
  target: DiagnosticMainApiTarget,
  uploadId: string,
  fetchImpl: typeof globalThis.fetch = globalThis.fetch,
): Promise<DiagnosticLogUploadDetail | null> {
  const response = await fetchImpl(`${target.origin}/v1/diagnostics/admin/logs/${encodeURIComponent(uploadId)}`, {
    method: 'GET',
    headers: buildAdminHeaders(target.internalToken),
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.timeout(10_000),
  })
  if (response.status === 404)
    return null
  if (!response.ok)
    throw createError({ statusCode: 502, message: '获取诊断日志详情失败' })

  const payload = await response.json().catch(() => null) as unknown
  return normalizeDiagnosticLogUploadDetail(payload)
}
