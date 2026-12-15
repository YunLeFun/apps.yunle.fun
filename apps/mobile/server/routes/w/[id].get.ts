import { defineEventHandler, getRouterParam } from 'h3'
import { WORKSHOP_ID_PATTERN } from '../../../app/utils/publicUrl'
import { conversationInvitePage } from '../../utils/conversation-invite-page'

export default defineEventHandler((event) => {
  const id = getRouterParam(event, 'id')?.toUpperCase() ?? ''
  const url = WORKSHOP_ID_PATTERN.test(id) ? `yunlefun://workshop/${id}` : null
  return conversationInvitePage(event, url, '个人工坊', '请在云乐坊 App 中查看或加入这个工坊。')
})
