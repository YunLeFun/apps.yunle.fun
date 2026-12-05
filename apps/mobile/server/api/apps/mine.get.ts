import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler(event =>
  proxyAppMarket(event, '/v1/apps/mine', { forwardAuth: 'required' }),
)
