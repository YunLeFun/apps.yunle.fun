import { getQuery } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler((event) => {
  const slug = String(getQuery(event).slug || '').trim().toLowerCase()
  return proxyAppMarket(event, '/v1/apps/slug', {
    forwardAuth: 'required',
    query: { slug },
  })
})
