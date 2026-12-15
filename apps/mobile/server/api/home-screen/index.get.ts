import { getQuery, setResponseHeader } from 'h3'
import { requestedHomeSchema } from '../../domain/home-screen'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler((event) => {
  setResponseHeader(event, 'Cache-Control', 'private, no-store')
  // Clients that understand folders ask for `?schema=2` or `?schema=3`; older ones keep schema 1.
  return proxyAppMarket(event, '/v1/apps/home-screen', {
    method: 'GET',
    query: { schema: String(requestedHomeSchema(getQuery(event).schema)) },
    forwardAuth: 'required',
    privateCache: true,
  })
})
