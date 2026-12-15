import type { AddressInfo } from 'node:net'
import { createServer } from 'node:http'
import { createApp, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

let weChatLoginVisible: unknown = false

describe('public login options', () => {
  let server: ReturnType<typeof createServer>
  let url: string
  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    vi.stubGlobal('useRuntimeConfig', () => ({ weChatLoginVisible }))
    const { default: handler } = await import('../../server/api/login-options.get')
    server = createServer(toNodeListener(createApp().use('/api/login-options', handler)))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/api/login-options`
  })
  beforeEach(() => {
    weChatLoginVisible = false
  })
  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  it.each([
    { value: true, expected: true },
    { value: false, expected: false },
    { value: 'true', expected: false },
    { value: undefined, expected: false },
  ])('only publishes the configured strict boolean ($expected)', async ({ value, expected }) => {
    weChatLoginVisible = value
    const response = await fetch(url)
    expect(response.headers.get('cache-control')).toBe('no-store')
    expect(await response.json()).toEqual({ weChatLoginVisible: expected })
  })
})
