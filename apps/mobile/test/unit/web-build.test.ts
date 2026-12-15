import type { AddressInfo } from 'node:net'
import { createHash, createHmac } from 'node:crypto'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { clearCloudbaseAuthCache } from '../../server/utils/cloudbase-auth'
import { getWebBuildWriteToken } from '../../server/utils/web-build-config'
import { renderWebBuildPage } from '../../server/utils/web-build-html'
import { parseWebBuildPage } from '../../server/utils/web-build-page'
import {
  getOwnedWebBuild,
  getPublicWebBuild,
  getWebBuildForSubmission,
  publishWebBuild,
  reserveWebBuildAction,
  saveWebBuildDraft,
  withdrawWebBuild,
} from '../../server/utils/web-build-storage'

const documents = new Map<string, Record<string, unknown>>()
const { moderation } = vi.hoisted(() => ({
  moderation: vi.fn(),
}))
let opsQueue: Promise<unknown> = Promise.resolve()

function serializeOps<T>(work: () => T): Promise<T> {
  const result = opsQueue.then(work)
  opsQueue = result.catch(() => undefined)
  return result
}

function handleWebBuildsOps(payload: Record<string, unknown>): Response {
  const op = payload.op
  if (op === 'list') {
    const uid = String(payload.uid || '')
    const includeShared = Boolean(payload.includeShared)
    const items = [...documents.entries()]
      .map(([_id, doc]) => ({ ...structuredClone(doc), _id }))
      .filter(doc => doc.kind === 'project' && !doc.blockedAt && (doc.ownerUid === uid || (includeShared && Array.isArray(doc.collaboratorUids) && doc.collaboratorUids.includes(uid))))
      .sort((a, b) => Number(b.updatedAt || 0) - Number(a.updatedAt || 0))
    return Response.json({ items })
  }
  if (op === 'get') {
    const id = String(payload.id || '')
    const found = documents.get(id)
    return Response.json({ doc: found ? structuredClone({ ...found, _id: id }) : null })
  }
  if (op === 'reserveQuota') {
    const quotaId = String(payload.quotaId || '')
    const limit = Number(payload.limit || 0)
    const current = documents.get(quotaId)
    const count = current?.kind === 'quota' && typeof current.count === 'number' ? current.count : 0
    if (count >= limit)
      return Response.json({ ok: false, count })
    const nextCount = count + 1
    documents.set(quotaId, { _id: quotaId, kind: 'quota', count: nextCount })
    return Response.json({ ok: true, count: nextCount })
  }
  if (op === 'casWrite') {
    const id = String(payload.id || '')
    const existing = documents.get(id)
    if (payload.expectMissing) {
      if (existing)
        return Response.json({ ok: false, code: 'exists' })
    }
    else if (!existing) {
      return Response.json({ ok: false, code: 'missing' })
    }
    if (payload.expectedRevision !== undefined && Number(existing?.revision) !== Number(payload.expectedRevision))
      return Response.json({ ok: false, code: 'conflict' })
    if (payload.expectedUpdatedAt !== undefined && payload.expectedUpdatedAt !== null && Number(existing?.updatedAt) !== Number(payload.expectedUpdatedAt))
      return Response.json({ ok: false, code: 'conflict' })
    const next = structuredClone({ ...(payload.doc as Record<string, unknown>), _id: id })
    documents.set(id, next)
    return Response.json({ ok: true, doc: structuredClone(next) })
  }
  if (op === 'publishRelease') {
    const projectId = String(payload.projectId || '')
    const releaseId = String(payload.releaseId || '')
    const existing = documents.get(projectId)
    if (!existing)
      return Response.json({ ok: false, code: 'missing' })
    if (Number(existing.revision) !== Number(payload.expectedRevision))
      return Response.json({ ok: false, code: 'conflict' })
    documents.set(releaseId, structuredClone({ ...(payload.releaseDoc as Record<string, unknown>), _id: releaseId }))
    const nextProject = structuredClone({ ...(payload.projectDoc as Record<string, unknown>), _id: projectId })
    documents.set(projectId, nextProject)
    return Response.json({ ok: true, project: structuredClone(nextProject) })
  }
  return Response.json({ error: 'unsupported_op' }, { status: 400 })
}

function handlePublicWebBuildLookup(pathname: string): Response {
  const parts = pathname.replace(/^\/v1\/apps\/web-builds\/public\//, '').split('/')
  const [id, version] = parts
  const project = id ? documents.get(id) : undefined
  if (!project || project.kind !== 'project' || project.blockedAt || typeof project.releaseId !== 'string' || !project.releaseId)
    return Response.json({ error: 'not_found' }, { status: 404 })
  const releaseId = version ?? project.releaseId
  const release = documents.get(releaseId)
  if (!release || release.kind !== 'release' || release.projectId !== id || typeof release.artifactSha256 !== 'string')
    return Response.json({ error: 'not_found' }, { status: 404 })
  return Response.json({ releaseId, sha256: release.artifactSha256, revision: release.revision, page: release.page })
}

vi.mock('../../server/utils/moderation', () => ({ moderateText: moderation }))
vi.mock('../../server/utils/web-build-market', () => ({
  submitWebBuildToMarket: vi.fn(async (user: { uid: string }, id: string, revision: unknown) => {
    await getWebBuildForSubmission(id, user.uid, revision)
    return { slug: 'submitted' }
  }),
}))

const origin = 'https://build.yunle.app'
const token = 'a'.repeat(64)
const artifacts = new Map<string, string>()
const upload = vi.fn(async (url: string, options: RequestInit) => {
  const path = new URL(url).pathname
  expect(url.startsWith(origin)).toBe(true)
  expect(options.method).toBe('PUT')
  expect(options.headers).toHaveProperty('Authorization', `Bearer ${token}`)
  expect(path).toMatch(/^\/_publish\/[a-f0-9]{32}\/[a-f0-9]{32}\.html$/)
  artifacts.set(path, String(options.body))
  return new Response(null, { status: 201 })
})
const page = {
  title: '读书会',
  description: '周日见',
  palette: 'indigo',
  sections: [{ title: '活动安排', text: '下午三点签到', expandable: true }],
} as const

const draftPage = parseWebBuildPage(page)!

beforeEach(() => {
  documents.clear()
  moderation.mockReset().mockResolvedValue({ suggestion: 'Pass' })
  artifacts.clear()
  upload.mockClear()
  vi.stubGlobal('useRuntimeConfig', () => ({
    webBuildWriteToken: token,
    webBuildInvitationToken: token,
    accountApiOrigin: 'https://api.yunle.fun',
  }))
  vi.stubGlobal('fetch', vi.fn(async (url: string | URL, options: RequestInit = {}) => {
    const parsedUrl = new URL(String(url))
    if (parsedUrl.origin === 'https://api.yunle.fun' && parsedUrl.pathname === '/v1/service/web-builds/ops') {
      expect(new Headers(options.headers).get('authorization')).toBe(`Bearer ${token}`)
      return serializeOps(() => handleWebBuildsOps(JSON.parse(String(options.body))))
    }
    if (parsedUrl.origin === 'https://api.yunle.fun' && parsedUrl.pathname.startsWith('/v1/apps/web-builds/public/'))
      return handlePublicWebBuildLookup(parsedUrl.pathname)
    return upload(String(url), options)
  }))
})

describe('web build content boundary', () => {
  it('accepts only the component schema and preserves its text as data', () => {
    const unsafe = '<script src="https://example.test/a.js"></script>'
    const parsed = parseWebBuildPage({
      ...page,
      title: unsafe.slice(0, 50),
      html: '<input type="password">',
      sections: [{ title: '详情', text: unsafe, expandable: true, href: 'https://example.test' }],
    })!
    expect(parsed).not.toHaveProperty('html')
    expect(parsed.sections[0]).not.toHaveProperty('href')
    expect(parsed.sections[0]?.text).toBe(unsafe)
    expect(renderWebBuildPage(parsed)).not.toContain('<script')
    expect(renderWebBuildPage(parsed)).toContain('&lt;script')
  })

  it('rejects invalid schemas and invalid write credentials', () => {
    expect(parseWebBuildPage({ ...page, palette: '__proto__' })).toBeNull()
    expect(parseWebBuildPage({ ...page, sections: [] })).toBeNull()
    expect(parseWebBuildPage({ ...page, sections: [{ title: 'A', text: 'a'.repeat(441), expandable: true }] })).toBeNull()
    expect(getWebBuildWriteToken()).toBe(token)
    vi.stubGlobal('useRuntimeConfig', () => ({ webBuildWriteToken: 'short' }))
    expect(getWebBuildWriteToken()).toBeNull()
  })
})

describe('web build release workflow', () => {
  it('keeps drafts private and never changes a previously released review version', async () => {
    const initial = await saveWebBuildDraft('author', draftPage, '创建邀请页')
    await expect(getPublicWebBuild(initial.id)).rejects.toMatchObject({ statusCode: 404 })
    await expect(getOwnedWebBuild(initial.id, 'another-user')).rejects.toMatchObject({ statusCode: 404 })
    await expect(getWebBuildForSubmission(initial.id, 'author', 1)).rejects.toMatchObject({ statusCode: 409 })

    const published = await publishWebBuild(initial.id, 'author', 1)
    expect(published.shareUrl).toBe(`${origin}/site/${initial.id}`)
    const pinned = await getWebBuildForSubmission(initial.id, 'author', 1)
    expect(pinned.page.title).toBe('读书会')

    const revised = await saveWebBuildDraft('author', { ...draftPage, title: '新版邀请' }, '换个标题', initial)
    await expect(publishWebBuild(initial.id, 'author', 1)).rejects.toMatchObject({ statusCode: 409 })
    expect((await getPublicWebBuild(initial.id)).releaseId).toBe(pinned.releaseId)
    const firstHTML = artifacts.get(`/_publish/${initial.id}/${pinned.releaseId}.html`)
    expect(firstHTML).toContain('读书会')
    await publishWebBuild(initial.id, 'author', revised.revision)
    const latest = await getPublicWebBuild(initial.id)
    expect(latest.releaseId).not.toBe(pinned.releaseId)
    expect(artifacts.get(`/_publish/${initial.id}/${latest.releaseId}.html`)).toContain('新版邀请')
    expect((await getPublicWebBuild(initial.id, pinned.releaseId)).releaseId).toBe(pinned.releaseId)
    expect(artifacts.get(`/_publish/${initial.id}/${pinned.releaseId}.html`)).toBe(firstHTML)

    await withdrawWebBuild(initial.id, 'author', revised.revision)
    await expect(getPublicWebBuild(initial.id)).rejects.toMatchObject({ statusCode: 404 })
    await expect(getPublicWebBuild(initial.id, pinned.releaseId)).rejects.toMatchObject({ statusCode: 404 })
  })

  it('refuses publication for content review rejection and review service failure', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '创建邀请页')
    moderation.mockResolvedValueOnce({ suggestion: 'Review' })
    await expect(publishWebBuild(id, 'author', 1)).rejects.toMatchObject({ statusCode: 422 })
    moderation.mockResolvedValueOnce({ suggestion: 'Review', error: 'unavailable' })
    await expect(publishWebBuild(id, 'author', 1)).rejects.toMatchObject({ statusCode: 503 })
    await expect(getPublicWebBuild(id)).rejects.toMatchObject({ statusCode: 404 })
  })

  it('keeps a release private when the HTML upload fails', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '创建邀请页')
    upload.mockResolvedValueOnce(new Response(null, { status: 503 }))
    await expect(publishWebBuild(id, 'author', 1)).rejects.toMatchObject({ statusCode: 503 })
    await expect(getPublicWebBuild(id)).rejects.toMatchObject({ statusCode: 404 })
    expect((await publishWebBuild(id, 'author', 1)).shareUrl).toBe(`${origin}/site/${id}`)
  })

  it('denies every released version on operational takedown and prevents republishing', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '创建邀请页')
    await publishWebBuild(id, 'author', 1)
    const { releaseId } = await getWebBuildForSubmission(id, 'author', 1)
    documents.set(id, { ...documents.get(id), blockedAt: Date.now() })
    await expect(getPublicWebBuild(id)).rejects.toMatchObject({ statusCode: 404 })
    await expect(getPublicWebBuild(id, releaseId)).rejects.toMatchObject({ statusCode: 404 })
    await expect(publishWebBuild(id, 'author', 1)).rejects.toMatchObject({ statusCode: 404 })
  })

  it('caps generation attempts per author', async () => {
    for (let attempt = 0; attempt < 8; attempt++)
      await reserveWebBuildAction('author', 'generate')
    await expect(reserveWebBuildAction('author', 'generate')).rejects.toMatchObject({ statusCode: 429 })
    await expect(reserveWebBuildAction('another-user', 'generate')).resolves.toBeUndefined()
  })
})

describe('web build membership at the HTTP routes', () => {
  const nativeFetch = globalThis.fetch
  const runtimeOrigin = 'https://runtime.example.test'
  const signingSecret = 'b'.repeat(64)
  const fixtureBearer = 'Bearer fixture-member'
  let server: ReturnType<typeof createServer>
  let api: string
  let enabled: boolean
  let collaborationEnabled: boolean
  let collaborationTestEnabled: boolean
  let pilotUid: string
  let profile: { sub: string, phone_verified: boolean, status: string }
  let membership: unknown
  const peers = new Map<string, { uid: string, verified: boolean, active: boolean }>()
  const account = vi.fn()
  const model = vi.fn()
  const checkInvitePeer = vi.fn()

  beforeAll(async () => {
    vi.stubGlobal('defineEventHandler', defineEventHandler)
    const [availability, list, detail, write, manifest] = await Promise.all([
      import('../../server/api/web-builds/availability.get'),
      import('../../server/api/web-builds/index.get'),
      import('../../server/api/web-builds/[id].get'),
      import('../../server/api/web-builds/index.post'),
      import('../../server/api/web-builds/public/[...parts].get'),
    ])
    const router = createRouter()
    router.get('/api/web-builds/availability', availability.default)
    router.get('/api/web-builds', list.default)
    router.get('/api/web-builds/public/**', manifest.default)
    router.get('/api/web-builds/:id', detail.default)
    router.post('/api/web-builds', write.default)
    server = createServer(toNodeListener(createApp().use(router)))
    await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
    api = `http://127.0.0.1:${(server.address() as AddressInfo).port}/api/web-builds`
  })

  beforeEach(() => {
    clearCloudbaseAuthCache()
    peers.clear()
    checkInvitePeer.mockReset().mockResolvedValue({ ok: false, code: 'not_mutual' })
    enabled = true
    collaborationEnabled = true
    collaborationTestEnabled = false
    pilotUid = ''
    profile = { sub: 'author', phone_verified: true, status: 'ACTIVE' }
    membership = { isActive: true, expireAt: Date.now() + 86_400_000 }
    account.mockReset().mockImplementation(async () => Response.json({ coin: 0, membership }))
    model.mockReset().mockImplementation(async () => Response.json({ result: { content: JSON.stringify(page) } }))
    vi.stubGlobal('useRuntimeConfig', () => ({
      webBuildEnabled: enabled,
      webBuildCollaborationEnabled: collaborationEnabled,
      webBuildCollaborationTestEnabled: collaborationTestEnabled,
      webBuildWriteToken: token,
      webBuildInvitationToken: token,
      webBuildInvitationSource: 'postgres',
      webBuildRuntimeOrigin: runtimeOrigin,
      webBuildRuntimeSigningSecret: signingSecret,
      webBuildPilotUid: pilotUid,
      accountApiOrigin: 'https://api.yunle.fun',
    }))
    vi.stubGlobal('fetch', vi.fn(async (url: string | URL, options: RequestInit) => {
      const auth = options.headers && new Headers(options.headers).get('Authorization')
      const peer = auth ? peers.get(auth) : undefined
      const parsedUrl = new URL(String(url))
      if (String(url) === 'https://auth.yunle.fun/api/auth/oauth2/userinfo')
        return Response.json(peer ? { sub: peer.uid, name: peer.uid, phone_verified: peer.verified, status: 'ACTIVE' } : profile)
      if (String(url) === 'https://api.yunle.fun/v1/account/me') {
        expect(auth === fixtureBearer || peer !== undefined).toBe(true)
        expect(options.method).toBe('GET')
        expect(options.redirect).toBe('error')
        return peer && !peer.active ? Response.json({ membership: { isActive: false, expireAt: null } }) : account()
      }
      if (parsedUrl.origin === 'https://api.yunle.fun' && parsedUrl.pathname.startsWith('/v1/social/room-invites/peers/')) {
        expect(options.method).toBe('GET')
        expect(options.redirect).toBe('error')
        const targetId = decodeURIComponent(parsedUrl.pathname.slice('/v1/social/room-invites/peers/'.length))
        return Response.json(await checkInvitePeer(auth, targetId))
      }
      if (parsedUrl.pathname === '/v1/service/web-builds/ops') {
        expect(auth).toBe(`Bearer ${token}`)
        return serializeOps(() => handleWebBuildsOps(JSON.parse(String(options.body))))
      }
      if (parsedUrl.pathname.startsWith('/v1/apps/web-builds/public/'))
        return handlePublicWebBuildLookup(parsedUrl.pathname)
      if (String(url) === `${runtimeOrigin}/v1/ai/chat`) {
        expect(auth === fixtureBearer || peer !== undefined).toBe(true)
        expect(options.headers).toMatchObject({ 'X-Application-Id': 'web-build', 'Origin': 'https://apps.yunle.fun' })
        expect(options.redirect).toBe('error')
        const requestId = (options.headers as Record<string, string>)['Idempotency-Key']!
        const { applicationId, messages, attestation } = JSON.parse(String(options.body))
        expect(applicationId).toBe('web-build')
        expect(messages).toMatchObject([{ role: 'system' }, { role: 'user' }])
        const digest = createHash('sha256').update(JSON.stringify(messages)).digest('hex')
        expect(attestation.signature).toBe(createHmac('sha256', signingSecret)
          .update(['v1', applicationId, requestId, String(attestation.timestamp), digest].join('\n')).digest('hex'))
        return model()
      }
      return upload(String(url), options)
    }))
  })

  afterAll(async () => {
    vi.unstubAllGlobals()
    await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
  })

  function request(path = '', body?: Record<string, unknown>, authorization = fixtureBearer, testSession?: string) {
    return nativeFetch(api + path, {
      method: body ? 'POST' : 'GET',
      headers: {
        'Accept': 'application/json',
        'Content-Type': 'application/json',
        ...(authorization ? { Authorization: authorization } : {}),
        ...(testSession ? { 'X-Yunle-Web-Build-Test-Session': testSession } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    })
  }

  function peerBearer(uid: string, verified = true, active = true) {
    const bearer = `Bearer fixture-${uid}`
    peers.set(bearer, { uid, verified, active })
    return bearer
  }

  it('uses the private project service after authentication and peer checks, including cached invitations', async () => {
    const id = 'd'.repeat(32)
    const inviteId = 'b'.repeat(24)
    const owner = { _id: id, ownerUid: 'author', revision: 2, page, updatedAt: 12, prompts: ['owner only'] }
    const member = { ...owner, room: {
      owner: { id: 'owner', name: 'Owner' },
      members: [{ uid: 'friend', id: 'member', name: 'Friend' }],
      messages: [],
      invite: null,
      friendInvites: { epoch: 'private', expiresAt: Date.now() + 1000 },
    } }
    const baseConfig = useRuntimeConfig()
    vi.stubGlobal('useRuntimeConfig', () => ({
      ...baseConfig,
      webBuildInvitationSource: 'postgres',
      webBuildInvitationToken: token,
      webBuildInvitationOrigin: 'https://invite.test',
    }))
    const outside = globalThis.fetch
    const seen: string[] = []
    let offline = false
    vi.stubGlobal('fetch', async (url: string | URL, options: RequestInit) => {
      if (String(url) !== 'https://invite.test/v1/service/web-build/invitations')
        return outside(url, options)
      expect(new Headers(options.headers).get('authorization')).toBe(`Bearer ${token}`)
      expect(options.redirect).toBe('error')
      if (offline)
        return new Response(null, { status: 409 })
      const args = JSON.parse(String(options.body))
      seen.push(args.operation)
      if (args.operation === 'prepareSend' || args.operation === 'send') {
        expect(args.uid).toBe('author')
        expect(args.handle).toBe(id)
        if (args.operation === 'send')
          expect(args.peer).toBe('friend')
        return Response.json({ project: owner })
      }
      expect(args.uid).toBe('friend')
      expect(args.handle).toBe(inviteId)
      if (args.operation === 'prepareAccept')
        return Response.json({ peer: 'author' })
      expect(args.peer).toBe('author')
      return Response.json({ project: member })
    })
    const action = { action: 'room.inviteFriend', id, targetId: 'friend' }
    expect((await request('', action)).status).toBe(403)
    expect(seen).toEqual(['prepareSend'])
    checkInvitePeer.mockResolvedValue({ ok: true })
    expect((await request('', action)).status).toBe(200)
    const result = await request('', { action: 'room.acceptInvite', inviteId }, peerBearer('friend'))
    expect(result.status).toBe(200)
    const joined = await result.json()
    expect(joined.project).toMatchObject({ id, role: 'member', prompts: [], room: { viewerId: 'member' } })
    expect(JSON.stringify(joined)).not.toMatch(/private|owner only|ownerUid|epoch/)
    expect(seen).toEqual(['prepareSend', 'prepareSend', 'send', 'prepareAccept', 'accept'])
    offline = true
    expect((await request('', action)).status).toBe(503)
    expect(documents.size).toBe(0)
  })

  it('fails closed for friend invitations when service credentials or invitation source are invalid', async () => {
    const id = 'e'.repeat(32)
    const inviteId = 'c'.repeat(24)
    const baseConfig = useRuntimeConfig()
    vi.stubGlobal('useRuntimeConfig', () => ({
      ...baseConfig,
      webBuildInvitationToken: 'too-short',
    }))
    expect((await request('', { action: 'room.inviteFriend', id, targetId: 'friend' })).status).toBe(503)
    expect((await request('', { action: 'room.acceptInvite', inviteId }, peerBearer('friend'))).status).toBe(503)

    vi.stubGlobal('useRuntimeConfig', () => ({
      ...baseConfig,
      webBuildInvitationSource: 'cloudbase',
    }))
    expect((await request('', { action: 'room.inviteFriend', id, targetId: 'friend' })).status).toBe(503)
  })

  it('invites eligible members to one private room with eight seats including the owner', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '最早的个人提示词')
    const invited = await request('', { action: 'room.invite', id })
    expect(invited.status).toBe(200)
    const { inviteCode } = await invited.json()
    expect(inviteCode).toMatch(new RegExp(`^${id}\\.[a-f0-9]{32}$`))
    expect(JSON.stringify(documents.get(id))).not.toContain(inviteCode)
    expect((await request('', { action: 'room.join', inviteCode }, '')).status).toBe(401)
    expect((await request('', { action: 'room.join', inviteCode }, peerBearer('unverified', false))).status).toBe(403)
    expect((await request('', { action: 'room.join', inviteCode }, peerBearer('nonmember', true, false))).status).toBe(403)
    const bearers = Array.from({ length: 9 }, (_, i) => peerBearer(`peer-${i}`))
    const joins = await Promise.all(bearers.map(bearer => request('', { action: 'room.join', inviteCode }, bearer)))
    expect(joins.filter(response => response.status === 200)).toHaveLength(7)
    expect(joins.filter(response => response.status === 409)).toHaveLength(2)
    const admitted = bearers[joins.findIndex(response => response.status === 200)]!
    const outside = bearers[joins.findIndex(response => response.status === 409)]!
    const owner = await (await request(`/${id}`)).json()
    expect(owner.room.members).toHaveLength(8)
    expect(await (await request('', { action: 'room.join', inviteCode }, admitted)).json()).toMatchObject({
      project: { id, role: 'member', prompts: [], room: { inviteExpiresAt: null } },
    })
    const member = await (await request(`/${id}`, undefined, admitted)).json()
    expect(member.room.members).toHaveLength(8)
    expect(member.room.members[1]).not.toHaveProperty('uid')
    expect(JSON.stringify(member)).not.toContain('最早的个人提示词')
    expect((await request(`/${id}`, undefined, outside)).status).toBe(404)
    expect(await (await request('?includeShared=true', undefined, admitted)).json()).toMatchObject([{ id, role: 'member' }])
    expect(await (await request('', undefined, admitted)).json()).toEqual([])
    expect((await request(`/public/${id}`, undefined, '')).status).toBe(404)
  })

  it('shares chat and new revisions while preserving owner-only publishing and removal', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '私有项目说明')
    const { inviteCode } = await (await request('', { action: 'room.invite', id })).json()
    const peer = peerBearer('editor')
    const { project: joined } = await (await request('', { action: 'room.join', inviteCode }, peer)).json()
    expect((await request('', { action: 'room.invite', id }, peer)).status).toBe(404)
    moderation.mockResolvedValueOnce({ suggestion: 'Block' })
    expect((await request('', { action: 'room.chat', id, text: '待审核消息' }, peer)).status).toBe(422)
    expect((await request('', { action: 'room.chat', id, text: '建议改成海蓝配色' }, peer)).status).toBe(200)
    let completeGeneration: ((generated: Response) => void) | undefined
    model.mockImplementationOnce(() => new Promise<Response>((resolve) => {
      completeGeneration = resolve
    }))
    const firstEdit = request('', { action: 'generate', id, revision: 1, prompt: '调整配色' }, peer)
    await vi.waitFor(() => expect(completeGeneration).toBeDefined())
    const secondEdit = await request('', { action: 'generate', id, revision: 1, prompt: '调整标题' })
    expect(secondEdit.status).toBe(200)
    completeGeneration!(Response.json({ result: { content: JSON.stringify(page) } }))
    expect((await firstEdit).status).toBe(409)
    const updated = await (await request(`/${id}`, undefined, peer)).json()
    expect(updated.revision).toBe(2)
    expect(updated.room.messages).toMatchObject([
      { kind: 'chat', text: '建议改成海蓝配色', author: { id: joined.room.viewerId } },
      { kind: 'edit', text: '调整标题', author: { id: 'owner' } },
    ])
    const revised = await request('', { action: 'generate', id, revision: 2, prompt: '补充日程' }, peer)
    expect(revised.status).toBe(200)
    expect(await revised.json()).toMatchObject({
      revision: 3,
      prompts: ['调整标题', '补充日程'],
      room: { messages: expect.arrayContaining([{ id: expect.any(String), kind: 'edit', text: '补充日程', author: { id: joined.room.viewerId, name: 'editor' }, createdAt: expect.any(Number) }]) },
    })
    for (const action of ['publish', 'withdraw', 'submit'])
      expect((await request('', { action, id, revision: 3 }, peer)).status).toBe(404)
    expect((await request('', { action: 'publish', id, revision: 3 })).status).toBe(200)
    const manifest = await (await request(`/public/${id}`, undefined, '')).json()
    expect(Object.keys(manifest).sort()).toEqual(['releaseId', 'sha256'])
    expect((await request('', { action: 'room.remove', id, memberId: joined.room.viewerId })).status).toBe(200)
    expect((await request(`/${id}`, undefined, peer)).status).toBe(404)
    expect((await request('', { action: 'room.join', inviteCode }, peer)).status).toBe(404)
    expect(await (await request('?includeShared=true', undefined, peer)).json()).toEqual([])
  })

  it('revokes an invitation without removing members already in the room', async () => {
    const { id } = await saveWebBuildDraft('author', draftPage, '创建')
    const { inviteCode } = await (await request('', { action: 'room.invite', id })).json()
    const peer = peerBearer('editor')
    expect((await request('', { action: 'room.join', inviteCode }, peer)).status).toBe(200)
    expect((await request('', { action: 'room.revoke', id })).status).toBe(200)
    expect((await request('', { action: 'room.join', inviteCode }, peerBearer('late'))).status).toBe(404)
    expect((await request(`/${id}`, undefined, peer)).status).toBe(200)
    expect((await request('', { action: 'room.leave', id }, peer)).status).toBe(200)
    expect((await request(`/${id}`, undefined, peer)).status).toBe(404)
    expect(await (await request('?includeShared=true', undefined, peer)).json()).toEqual([])
  })

  it('keeps the feature off by default and requires login and phone verification when enabled', async () => {
    enabled = false
    const off = await request('/availability', undefined, '')
    expect(await off.json()).toEqual({ enabled: false })
    expect(off.headers.get('cache-control')).toBe('private, no-store')
    expect((await request('', { action: 'generate', prompt: '读书会' })).status).toBe(503)
    enabled = true
    expect((await request('/availability', undefined, '')).status).toBe(401)
    profile.phone_verified = false
    expect((await request('/availability')).status).toBe(403)
    expect(account).not.toHaveBeenCalled()
    expect(documents.size).toBe(0)
    expect(model).not.toHaveBeenCalled()
  })

  it.each([false, true])('rejects inactive and expired memberships on every author route (active flag %s)', async (isActive) => {
    membership = { isActive, expireAt: Date.now() - 1 }
    const id = '1'.repeat(32)
    const requests = [request('/availability'), request(), request(`/${id}`), ...['generate', 'publish', 'withdraw', 'submit'].map(action =>
      request('', { action, id, revision: 1, prompt: '读书会' }))]
    for (const response of await Promise.all(requests)) {
      expect(response.status).toBe(403)
      expect(response.headers.get('cache-control')).toBe('private, no-store')
      expect(await response.json()).toMatchObject({ data: { code: 'MEMBERSHIP_REQUIRED' } })
    }
    expect(documents.size).toBe(0)
    expect(model).not.toHaveBeenCalled()
    expect(upload).not.toHaveBeenCalled()
  })

  it('does not start generation when the account service is unavailable or returns an invalid expiry', async () => {
    account.mockResolvedValueOnce(new Response(null, { status: 502 }))
    expect((await request('', { action: 'generate', prompt: '读书会' })).status).toBe(503)
    membership = { isActive: true, expireAt: 'invalid' }
    expect((await request('', { action: 'generate', prompt: '读书会' })).status).toBe(503)
    expect(model).not.toHaveBeenCalled()
    expect(documents.size).toBe(0)
  })

  it('admits only the configured member during a production pilot', async () => {
    enabled = false
    pilotUid = 'different-user'
    expect((await request('/availability')).status).toBe(503)
    expect(account).not.toHaveBeenCalled()
    pilotUid = 'author'
    expect(await (await request('/availability')).json()).toEqual({ enabled: true })
    membership = { isActive: false, expireAt: null }
    expect((await request('', { action: 'generate', prompt: '读书会' })).status).toBe(403)
    expect(model).not.toHaveBeenCalled()
  })

  it('fails closed for deprecated synthetic CloudBase test-session headers', async () => {
    enabled = false
    const session = 'c'.repeat(64)
    expect((await request('/availability', undefined, fixtureBearer, session)).status).toBe(403)
    expect((await request('', { action: 'generate', prompt: '读书会' }, fixtureBearer, session)).status).toBe(403)
    expect(account).not.toHaveBeenCalled()
    expect(model).not.toHaveBeenCalled()
  })

  it('allows a verified member to generate, revise and publish and serves published versions without login', async () => {
    const availability = await request('/availability')
    expect(await availability.json()).toEqual({ enabled: true })
    expect(availability.headers.get('cache-control')).toBe('private, no-store')
    const generated = await request('', { action: 'generate', prompt: '做一个读书会邀请页' })
    expect(generated.status).toBe(200)
    const { id } = await generated.json()
    expect(await (await request()).json()).toEqual([expect.objectContaining({ id, title: page.title })])
    expect(await (await request(`/${id}`)).json()).toMatchObject({ id, page })
    model.mockResolvedValueOnce(Response.json({ result: { content: `\`\`\`json\n${JSON.stringify({ ...page, title: '海边读书会' })}\n\`\`\`` } }))
    const revised = await request('', { action: 'generate', id, revision: 1, prompt: '修改标题' })
    expect(await revised.json()).toMatchObject({ id, revision: 2, page: { title: '海边读书会' } })
    const published = await request('', { action: 'publish', id, revision: 2 })
    expect(await published.json()).toMatchObject({ id, shareUrl: `${origin}/site/${id}`, publishedRevision: 2 })
    expect(await (await request('', { action: 'submit', id, revision: 2 })).json()).toEqual({ slug: 'submitted' })

    account.mockClear()
    enabled = false
    const manifest = await request(`/public/${id}`, undefined, '')
    expect(manifest.status).toBe(200)
    expect(await manifest.json()).toMatchObject({ releaseId: expect.stringMatching(/^[0-9a-f]{32}$/), sha256: expect.stringMatching(/^[0-9a-f]{64}$/) })
    expect(account).not.toHaveBeenCalled()
  })
})
