import { createError, getRequestHeader, readBody } from 'h3'
import { resolveMainApiOrigin } from '../../utils/account-api'
import { parseBearerToken } from '../../utils/cloudbase-auth'
import { validateDiagnosticLogUpload } from '../../utils/diagnostic-logs'

export default defineEventHandler(async (event) => {
  const token = parseBearerToken(getRequestHeader(event, 'authorization'))
  if (!token)
    throw createError({ statusCode: 401, message: '请先登录' })

  const now = Date.now()
  const input = validateDiagnosticLogUpload(await readBody(event), now)
  const origin = resolveMainApiOrigin(useRuntimeConfig(event) as Record<string, unknown>)

  let response: Response
  try {
    response = await fetch(`${origin}/v1/diagnostics/logs`, {
      method: 'POST',
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(15_000),
      headers: {
        'authorization': `Bearer ${token}`,
        'content-type': 'application/json',
        'accept': 'application/json',
      },
      body: JSON.stringify(input),
    })
  }
  catch {
    throw createError({ statusCode: 503, message: '诊断日志服务暂时不可用，请稍后重试' })
  }

  const payload = await response.json().catch(() => null) as { message?: unknown } | null
  if (!response.ok) {
    const message = typeof payload?.message === 'string' && payload.message.trim()
      ? payload.message.trim()
      : '诊断日志上传失败，请稍后重试'
    const statusCode = response.status === 400 || response.status === 401 || response.status === 413 || response.status === 429
      ? response.status
      : 503
    throw createError({ statusCode, message })
  }

  return payload
})
