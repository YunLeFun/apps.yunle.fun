import { createError, getRequestHeader, readMultipartFormData, setResponseHeader } from 'h3'
import { resolveMainApiOrigin } from '../../utils/account-api'
import { normalizeAppIconRole, validateNormalizedAppIcon } from '../../utils/app-icon-upload'
import { parseBearerToken } from '../../utils/cloudbase-auth'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store')
  const token = parseBearerToken(getRequestHeader(event, 'authorization'))
  if (!token)
    throw createError({ statusCode: 401, message: '请先登录' })

  const parts = await readMultipartFormData(event)
  const file = parts?.find(part => part.name === 'file' && part.filename)
  const rolePart = parts?.find(part => part.name === 'assetRole')
  if (!file || !rolePart)
    throw createError({ statusCode: 400, statusMessage: '请选择图标文件和图标类型' })

  const role = normalizeAppIconRole(rolePart.data.toString('utf8'))
  validateNormalizedAppIcon(file.data, file.type)

  const form = new FormData()
  form.append('file', new Blob([new Uint8Array(file.data)], { type: file.type || 'image/png' }), file.filename || 'icon.png')
  form.append('assetRole', role)

  const config = typeof useRuntimeConfig === 'function'
    ? (useRuntimeConfig(event) as Record<string, unknown>)
    : {}
  const origin = resolveMainApiOrigin(config)

  let response: Response
  try {
    response = await fetch(`${origin}/v1/apps/icon-assets`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${token}`,
        Accept: 'application/json',
      },
      body: form,
      redirect: 'error',
      cache: 'no-store',
      signal: AbortSignal.timeout(15_000),
    })
  }
  catch {
    throw createError({ statusCode: 503, message: '图标上传服务暂不可用' })
  }

  const payload = await response.json().catch(() => null) as Record<string, unknown> | null
  if (!response.ok) {
    const message = typeof payload?.message === 'string' && payload.message.trim()
      ? payload.message
      : '图标上传失败，请稍后重试'
    const code = typeof payload?.code === 'string' ? payload.code : undefined
    throw createError({
      statusCode: response.status,
      statusMessage: message,
      message,
      ...(code ? { data: { code } } : {}),
    })
  }

  return payload
})
