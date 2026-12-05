import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler(event =>
  proxyAppMarket(event, '/v1/workshops/joined', { forwardAuth: 'required' }),
)
