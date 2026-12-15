import type { H3Event } from 'h3'
import type { HomeSchemaVersion, RemoteHomeScreen } from '../domain/home-screen'
import { proxyAppMarket } from './app-market-api'

export function getHomeScreen(event: H3Event, schemaVersion: HomeSchemaVersion = 1): Promise<RemoteHomeScreen> {
  return proxyAppMarket<RemoteHomeScreen>(event, '/v1/apps/home-screen', {
    method: 'GET',
    query: { schema: String(schemaVersion) },
    forwardAuth: 'required',
    privateCache: true,
  })
}

export function putHomeScreen(event: H3Event, body: unknown): Promise<RemoteHomeScreen> {
  return proxyAppMarket<RemoteHomeScreen>(event, '/v1/apps/home-screen', {
    method: 'PUT',
    body,
    forwardAuth: 'required',
    privateCache: true,
  })
}
