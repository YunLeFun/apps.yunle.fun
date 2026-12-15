import type { H3Event } from 'h3'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { homeDocumentId, planHomeWrite, readHomeDocument, remoteHome, requestedHomeSchema, validateHomeWrite } from '../../server/domain/home-screen'
import { getHomeScreen, putHomeScreen } from '../../server/utils/home-screen'

const owner = 'test-owner'
const config = { installedApps: [{ appId: 'original' }], dockApps: [], recentApps: [] }
const legacy = { _id: 'legacy', _openid: owner, ...config, updatedAt: 100, createdAt: 1 }
const mutationId = '00000000-0000-4000-8000-000000000001'

function makeEvent(authorization = 'Bearer token-1'): H3Event {
  return {
    node: {
      req: { headers: authorization ? { authorization } : {} },
      res: { setHeader: vi.fn(), statusCode: 200 },
    },
  } as unknown as H3Event
}

describe('home screen domain rules & Guangzhou proxy', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
    vi.stubGlobal('fetch', vi.fn())
  })

  it('parses schema versions and projects schema 1/2/3 without leaking _openid', () => {
    expect(requestedHomeSchema('3')).toBe(3)
    expect(requestedHomeSchema('2')).toBe(2)
    expect(requestedHomeSchema('9')).toBe(1)

    const doc = readHomeDocument({
      ...legacy,
      folders: [{ id: 'f', name: '收藏', appIds: ['original'] }],
      applicationSources: [{ appId: 'original', ownerLogin: 'author' }],
    }, owner)
    const v1 = remoteHome(doc, 1)
    expect(v1.configuration.folders).toBeUndefined()
    expect(v1.configuration.applicationSources).toBeUndefined()
    expect(JSON.stringify(v1)).not.toContain('_openid')

    const v3 = remoteHome(doc, 3)
    expect(v3.configuration.folders).toEqual([{ id: 'f', name: '收藏', appIds: ['original'] }])
    expect(v3.configuration.applicationSources).toEqual([{ appId: 'original', ownerLogin: 'author' }])
  })

  it('rejects stale revisions and reused mutationIds, and supports idempotent replays', () => {
    const doc = readHomeDocument(legacy, owner)
    const base = remoteHome(doc, 2)
    const write = validateHomeWrite({
      schemaVersion: 2,
      baseRevision: base.revision,
      mutationId,
      configuration: { ...config, folders: [] },
    })

    const planned = planHomeWrite(owner, [doc], write, 200)
    expect(planned.document?._id).toBe(homeDocumentId(owner))
    expect(planned.document?._openid).toBe(owner)

    // Idempotent replay with same mutationId & payload returns no document write
    const savedDoc = planned.document!
    const replay = planHomeWrite(owner, [savedDoc], write, 300)
    expect(replay.document).toBeUndefined()
    expect(replay.response).toEqual(planned.response)

    // Reused mutationId with different payload -> HOME_MUTATION_REUSED (409)
    expect(() => planHomeWrite(owner, [savedDoc], validateHomeWrite({
      schemaVersion: 2,
      baseRevision: planned.response.revision,
      mutationId,
      configuration: { installedApps: [], dockApps: [], recentApps: [], folders: [] },
    }), 300)).toThrow()

    // Stale baseRevision with new mutationId -> HOME_CONFLICT (409)
    expect(() => planHomeWrite(owner, [savedDoc], validateHomeWrite({
      schemaVersion: 2,
      baseRevision: base.revision,
      mutationId: '00000000-0000-4000-8000-000000000002',
      configuration: { ...config, folders: [] },
    }), 300)).toThrow()
  })

  it('proxies getHomeScreen and putHomeScreen to Guangzhou main-api /v1/apps/home-screen', async () => {
    const expected = { schemaVersion: 3, revision: 'a'.repeat(64), configuration: { ...config, folders: [], applicationSources: [], updatedAt: 100 } }
    vi.mocked(fetch).mockResolvedValueOnce(Response.json(expected))

    expect(await getHomeScreen(makeEvent(), 3)).toEqual(expected)
    expect(fetch).toHaveBeenCalledWith(
      'https://api.yunle.fun/v1/apps/home-screen?schema=3',
      expect.objectContaining({ method: 'GET', headers: expect.objectContaining({ authorization: 'Bearer token-1' }) }),
    )

    const body = { schemaVersion: 3, baseRevision: null, mutationId, configuration: config }
    vi.mocked(fetch).mockResolvedValueOnce(Response.json(expected))
    expect(await putHomeScreen(makeEvent(), body)).toEqual(expected)
    expect(fetch).toHaveBeenLastCalledWith(
      'https://api.yunle.fun/v1/apps/home-screen',
      expect.objectContaining({
        method: 'PUT',
        body: JSON.stringify(body),
      }),
    )
  })
})
