import type { CardSnapshot } from '../../../../utils/conversation-cards'
import { getRouterParam, setResponseHeader } from 'h3'
import { proxyAppMarket } from '../../../../utils/app-market-api'
import { requireRegisteredCloudbaseUser } from '../../../../utils/cloudbase-auth'
import { cardReference } from '../../../../utils/conversation-cards'
import { streamConversationSnapshots } from '../../../../utils/conversation-snapshots'

export default defineEventHandler(async (event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store, no-transform')
  await requireRegisteredCloudbaseUser(event)
  const reference = cardReference(getRouterParam(event, 'type'), getRouterParam(event, 'id'))
  const upstreamPath = `/v1/apps/conversation-cards/${encodeURIComponent(reference.type)}/${reference.instanceId}`
  return streamConversationSnapshots(
    event,
    () => proxyAppMarket<CardSnapshot>(event, upstreamPath, {
      method: 'GET',
      forwardAuth: 'required',
      privateCache: true,
    }),
    snapshot => snapshot.finished,
    () => reference.type === 'play.board' ? 1_000 : 2_000,
  )
})
