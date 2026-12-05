import { readBody } from 'h3'
import { proxyAppMarket } from '../../utils/app-market-api'

export default defineEventHandler(async event =>
  proxyAppMarket(event, '/v1/apps/submissions', {
    method: 'POST',
    forwardAuth: 'required',
    body: await readBody(event),
  }),
)
