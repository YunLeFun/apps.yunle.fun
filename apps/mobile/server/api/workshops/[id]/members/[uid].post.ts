import { createError, getRouterParam, readBody } from 'h3'
import { proxyAppMarket } from '../../../../utils/app-market-api'

type MembershipDecision = 'approve' | 'reject' | 'remove' | 'block' | 'unblock'

export default defineEventHandler(async (event) => {
  const workshopId = getRouterParam(event, 'id')?.trim().toUpperCase() || ''
  const targetUid = getRouterParam(event, 'uid')?.trim() || ''
  const body = await readBody<unknown>(event)
  const rawAction = isRecord(body) ? (body.action ?? body.decision) : null
  const decision = isMembershipDecision(rawAction) ? rawAction : null
  if (!workshopId || !targetUid || !decision)
    throw createError({ statusCode: 400, message: '坊客操作参数无效' })

  return proxyAppMarket(event, `/v1/workshops/${encodeURIComponent(workshopId)}/members/${encodeURIComponent(targetUid)}`, {
    method: 'POST',
    forwardAuth: 'required',
    body: { decision },
  })
})

function isMembershipDecision(value: unknown): value is MembershipDecision {
  return value === 'approve'
    || value === 'reject'
    || value === 'remove'
    || value === 'block'
    || value === 'unblock'
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
