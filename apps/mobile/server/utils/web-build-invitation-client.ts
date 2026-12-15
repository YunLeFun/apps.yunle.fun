import { createError } from 'h3'
import { resolveMainApiOrigin } from './account-api'

type Operation = 'prepareSend' | 'prepareAccept' | 'send' | 'accept'
interface Arguments { uid: string, handle: string, peer?: string, name?: string }
interface Result<T> { project?: T, peer?: string, code?: string }

export const invitationUnavailable = () => createError({ statusCode: 503, message: '项目邀请服务暂不可用' })

export function webBuildInvitationClient<T>() {
  const config = useRuntimeConfig() as Record<string, unknown>
  const source = config.webBuildInvitationSource
  const token = config.webBuildInvitationToken
  const rawOrigin = typeof config.webBuildInvitationOrigin === 'string' && config.webBuildInvitationOrigin.trim()
    ? config.webBuildInvitationOrigin.trim()
    : resolveMainApiOrigin(config)

  if ((source !== undefined && source !== 'postgres')
    || typeof token !== 'string'
    || token.trim() !== token
    || token.length < 32
    || !URL.canParse(rawOrigin)) {
    throw invitationUnavailable()
  }
  const url = new URL(rawOrigin)
  const isLoopback = url.protocol === 'http:' && url.hostname === '127.0.0.1'
  if ((url.protocol !== 'https:' && !isLoopback) || rawOrigin.replace(/\/+$/, '') !== url.origin)
    throw invitationUnavailable()

  return async (operation: Operation, args: Arguments): Promise<Result<T>> => {
    let result: Result<T>
    try {
      const response = await fetch(new URL('/v1/service/web-build/invitations', url), {
        method: 'POST',
        headers: { 'Authorization': `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ operation, ...args }),
        redirect: 'error',
        signal: AbortSignal.timeout(8000),
      })
      if (!response.ok)
        throw invitationUnavailable()
      result = await response.json()
      if (!result || typeof result !== 'object')
        throw invitationUnavailable()
    }
    catch {
      throw invitationUnavailable()
    }
    switch (result.code) {
      case undefined: return result
      case 'missing': throw createError({ statusCode: 404, message: '网页不存在或已停用' })
      case 'joined': throw createError({ statusCode: 409, message: '对方已加入项目', data: { code: 'WEB_BUILD_ALREADY_JOINED' } })
      case 'full': throw createError({ statusCode: 409, message: '项目已满（最多 8 人）', data: { code: 'WEB_BUILD_ROOM_FULL' } })
      case 'quota': throw createError({ statusCode: 429, message: '已达到今日好友邀请次数上限' })
      case 'not_mutual': throw createError({ statusCode: 403, message: '互关好友才能接受邀请', data: { code: 'WEB_BUILD_INVITE_NOT_MUTUAL' } })
      case 'recipient_unavailable': throw createError({ statusCode: 403, message: '对方当前无法参与项目协作', data: { code: 'WEB_BUILD_INVITE_PEER_UNAVAILABLE' } })
      default: throw invitationUnavailable()
    }
  }
}
