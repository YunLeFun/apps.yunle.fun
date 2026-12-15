import type { BoardSnapshot } from '../../../utils/conversation-boards'
import { getRouterParam, setResponseHeader } from 'h3'
import { proxyAppMarket } from '../../../utils/app-market-api'
import { requireRegisteredCloudbaseUser } from '../../../utils/cloudbase-auth'
import { boardId } from '../../../utils/conversation-boards'
import { streamConversationSnapshots } from '../../../utils/conversation-snapshots'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store, no-transform')
  await requireRegisteredCloudbaseUser(event)
  const id = boardId(getRouterParam(event, 'id'))
  return streamConversationSnapshots(
    event,
    () => proxyAppMarket<BoardSnapshot>(event, `/v1/apps/boards/${id}`, {
      method: 'GET',
      forwardAuth: 'required',
      privateCache: true,
    }),
    snapshot => snapshot.status === 'won' || snapshot.status === 'draw',
    snapshot => snapshot.status === 'waiting' ? 2_000 : 1_000,
    'BOARD_UNAVAILABLE',
  )
})
