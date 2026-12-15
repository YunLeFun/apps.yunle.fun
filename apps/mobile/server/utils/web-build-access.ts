import type { H3Event } from 'h3'
import { createError } from 'h3'
import { invokeAccountApi } from './account-api'
import { assertVerifiedCloudbasePhone, requireRegisteredCloudbaseUser } from './cloudbase-auth'
import { getWebBuildTestSession } from './web-build-config'

const unavailableMessage = '暂时无法核对会员状态，请稍后重试'

export async function requireWebBuildMember(event: H3Event) {
  const personalTestSession = getWebBuildTestSession(event)
  if (personalTestSession)
    throw createError({ statusCode: 403, message: '网页验收会话无效或已结束' })

  const user = await requireRegisteredCloudbaseUser(event)
  const config = useRuntimeConfig(event)
  assertVerifiedCloudbasePhone(user)
  if (config.webBuildEnabled !== true && config.webBuildPilotUid !== user.uid)
    throw createError({ statusCode: 503, message: 'AI 网页服务暂未开放' })
  const snapshot = await invokeAccountApi(event, { action: 'getAccount' }, unavailableMessage) as {
    membership?: { isActive?: unknown, expireAt?: unknown } | null
  } | null
  const membership = snapshot?.membership
  if (typeof membership?.isActive !== 'boolean'
    || (membership.isActive && !Number.isFinite(membership.expireAt))) {
    throw createError({ statusCode: 503, message: unavailableMessage })
  }
  if (!membership.isActive || Number(membership.expireAt) <= Date.now()) {
    throw createError({
      statusCode: 403,
      message: 'AI 制作网页需要有效的云乐坊会员',
      data: { code: 'MEMBERSHIP_REQUIRED' },
    })
  }
  const canCollaborate = config.webBuildCollaborationEnabled === true
  return { user, personalTestSession: false, testPeerUid: undefined, canCollaborate }
}

export async function requireWebBuildInvitePeer(event: H3Event, targetId: string, testPeerUid?: string) {
  if (testPeerUid && targetId !== testPeerUid)
    throw createError({ statusCode: 403, message: '测试账号只能邀请同一场景的测试好友' })
  const message = '暂时无法核对好友关系'
  const result = await invokeAccountApi(event, { action: 'checkWebBuildInvitePeer', targetId }, message) as {
    ok?: boolean
    code?: string
  } | null
  if (result?.ok === true)
    return
  if (result?.code === 'not_mutual' || result?.code === 'recipient_unavailable') {
    throw createError({
      statusCode: 403,
      message: result.code === 'not_mutual' ? '互关好友才能接受邀请' : '对方当前无法参与项目协作',
      data: { code: result.code === 'not_mutual' ? 'WEB_BUILD_INVITE_NOT_MUTUAL' : 'WEB_BUILD_INVITE_PEER_UNAVAILABLE' },
    })
  }
  throw createError({ statusCode: 503, statusMessage: message })
}
