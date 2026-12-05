import { createError, getRouterParam } from 'h3'
import { resolveMainApiOrigin } from '../../../../utils/account-api'
import { requireDiagnosticAdmin } from '../../../../utils/diagnostic-admin'
import { getActiveDiagnosticLogUpload } from '../../../../utils/diagnostic-log-admin-service'

export default defineEventHandler(async (event) => {
  await requireDiagnosticAdmin(event)
  const uploadId = getRouterParam(event, 'id')?.trim() || ''
  if (!uploadId || uploadId.length > 128 || uploadId.includes('/')) {
    throw createError({
      statusCode: 400,
      message: '日志上传 ID 格式错误',
    })
  }

  const config = useRuntimeConfig(event) as Record<string, unknown>
  const upload = await getActiveDiagnosticLogUpload({
    origin: resolveMainApiOrigin(config),
    internalToken: typeof config.accountApiInternalToken === 'string' ? config.accountApiInternalToken : '',
  }, uploadId)
  if (!upload) {
    throw createError({
      statusCode: 404,
      message: '诊断日志不存在或已过期',
    })
  }

  return {
    code: 0,
    data: {
      upload,
    },
  }
})
