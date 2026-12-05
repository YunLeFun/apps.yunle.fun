import { getQuery } from 'h3'
import { resolveMainApiOrigin } from '../../../utils/account-api'
import { requireDiagnosticAdmin } from '../../../utils/diagnostic-admin'
import { listActiveDiagnosticLogUploads } from '../../../utils/diagnostic-log-admin-service'
import { validateDiagnosticLogAdminQuery } from '../../../utils/diagnostic-logs'

export default defineEventHandler(async (event) => {
  await requireDiagnosticAdmin(event)
  const input = validateDiagnosticLogAdminQuery(getQuery(event))
  const config = useRuntimeConfig(event) as Record<string, unknown>
  const uploads = await listActiveDiagnosticLogUploads({
    origin: resolveMainApiOrigin(config),
    internalToken: typeof config.accountApiInternalToken === 'string' ? config.accountApiInternalToken : '',
  }, input)

  return {
    code: 0,
    data: {
      uploads,
    },
  }
})
