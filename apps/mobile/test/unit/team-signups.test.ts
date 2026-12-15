import type { AddressInfo } from 'node:net'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

interface Signup {
  title: string
  capacity: number
  owner: string
  members: string[]
  revision: number
}

const id = '0ebd1cfc-e4cf-4a50-bf48-55c77709c04a'
const nativeFetch = globalThis.fetch
let server: ReturnType<typeof createServer>
let url: string
let failNextWrite = false
const signups = new Map<string, Signup>()
let queue: Promise<unknown> = Promise.resolve()

function identityKey(uid: string, docId: string) {
  return createHash('sha256').update(JSON.stringify([uid, docId])).digest('hex')
}

function snapshot(docId: string, signup: Signup, viewer: string) {
  return {
    schemaVersion: 1,
    signupId: docId,
    title: signup.title,
    capacity: signup.capacity,
    memberCount: signup.members.length,
    joined: signup.members.includes(viewer),
    revision: signup.revision,
  }
}

function runSerialized<T>(fn: () => T): Promise<T> {
  const next = queue.then(fn)
  queue = next.catch(() => undefined)
  return next
}

function request(method: string, uid?: string, body?: unknown, path = url) {
  return nativeFetch(path, {
    method,
    headers: { 'Content-Type': 'application/json', ...(uid && { Authorization: `Bearer ${uid}` }) },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
}

beforeAll(async () => {
  vi.stubGlobal('defineEventHandler', defineEventHandler)
  vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
  const route = (await import('../../server/api/team-signups/[id]')).default
  const path = '/api/team-signups/:id'
  const app = createApp()
  app.use(createRouter().get(path, route).put(path, route).patch(path, route))
  server = createServer(toNodeListener(app))
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
  url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/api/team-signups/${id}`
})

beforeEach(() => {
  signups.clear()
  failNextWrite = false
  vi.stubGlobal('fetch', vi.fn(async (target: string | URL, init?: RequestInit) => {
    const uid = new Headers(init?.headers).get('authorization')?.replace(/^Bearer /, '') || ''
    const method = (init?.method || 'GET').toUpperCase()
    const pathname = new URL(String(target)).pathname
    const docId = pathname.split('/').pop()!
    const body = init?.body ? JSON.parse(String(init.body)) as Record<string, unknown> : {}

    return runSerialized(() => {
      if (failNextWrite && method !== 'GET') {
        failNextWrite = false
        return Response.json({ ok: false, code: 'SERVICE_UNAVAILABLE', message: '暂时无法保存组队报名' }, { status: 503 })
      }
      const viewer = identityKey(uid, docId)
      const current = signups.get(docId)

      if (method === 'GET') {
        if (!current)
          return Response.json({ ok: false, code: 'SIGNUP_MISSING', message: '找不到这张组队报名卡' }, { status: 404 })
        return Response.json(snapshot(docId, current, viewer))
      }

      if (method === 'PUT') {
        const title = body.title
        const capacity = body.capacity
        if (typeof title !== 'string' || !title || typeof capacity !== 'number' || !Number.isInteger(capacity) || capacity < 2 || capacity > 16)
          return Response.json({ ok: false, code: 'SIGNUP_INVALID', message: '请填写标题和 2–16 人的队伍容量' }, { status: 400 })
        if (current) {
          if (current.owner !== viewer || current.title !== title || current.capacity !== capacity)
            return Response.json({ ok: false, code: 'SIGNUP_EXISTS', message: '这张报名卡的创建内容已变化' }, { status: 409 })
          return Response.json(snapshot(docId, current, viewer))
        }
        const created: Signup = { title, capacity, owner: viewer, members: [], revision: 1 }
        signups.set(docId, created)
        return Response.json(snapshot(docId, created, viewer))
      }

      if (method === 'PATCH') {
        if (!current)
          return Response.json({ ok: false, code: 'SIGNUP_MISSING', message: '找不到这张组队报名卡' }, { status: 404 })
        const joined = body.joined
        if (typeof joined !== 'boolean')
          return Response.json({ ok: false, code: 'SIGNUP_INVALID', message: '无效的报名状态' }, { status: 400 })
        if (current.members.includes(viewer) === joined)
          return Response.json(snapshot(docId, current, viewer))
        if (joined && current.members.length >= current.capacity)
          return Response.json({ ok: false, code: 'SIGNUP_FULL', message: '报名已满' }, { status: 409 })
        const members = joined ? [...current.members, viewer] : current.members.filter(m => m !== viewer)
        const next = { ...current, members, revision: current.revision + 1 }
        signups.set(docId, next)
        return Response.json(snapshot(docId, next, viewer))
      }

      return Response.json({}, { status: 405 })
    })
  }))
})

afterAll(async () => {
  vi.unstubAllGlobals()
  await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
})

describe('team signup HTTP contract', () => {
  it('requires identity and only queries valid signup documents', async () => {
    const anonymous = await request('GET')
    expect(anonymous.status).toBe(401)
    expect(anonymous.headers.get('cache-control')).toBe('private, no-store')
    expect((await request('PUT', 'owner', { title: '周末联机', capacity: 17 })).status).toBe(400)
    expect((await request('GET', 'owner')).status).toBe(404)
    expect(signups.size).toBe(0)
  })

  it('retries a creation by the same owner and preserves its existing seats', async () => {
    const body = { title: '周末联机', capacity: 4 }
    expect((await request('PUT', 'owner', body)).status).toBe(200)
    expect((await request('PATCH', 'member', { joined: true })).status).toBe(200)
    const repeated = await request('PUT', 'owner', body)
    expect(await repeated.json()).toEqual({
      schemaVersion: 1,
      signupId: id,
      title: '周末联机',
      capacity: 4,
      memberCount: 1,
      joined: false,
      revision: 2,
    })
    expect((await request('PUT', 'someone-else', body)).status).toBe(409)
    expect((await request('PUT', 'owner', { ...body, capacity: 6 })).status).toBe(409)
  })

  it('protects the last seat and supports idempotent cancellation and cross-account refresh', async () => {
    await request('PUT', 'owner', { title: '周末联机', capacity: 2 })
    await request('PATCH', 'first', { joined: true, uid: 'someone-else' })
    const results = await Promise.all(['second', 'third'].map(uid => request('PATCH', uid, { joined: true })))
    expect(results.map(result => result.status).sort()).toEqual([200, 409])
    expect(await results.find(result => result.status === 409)?.json()).toMatchObject({ data: { code: 'SIGNUP_FULL' } })
    expect(await (await request('GET', 'first')).json()).toMatchObject({ memberCount: 2, joined: true, revision: 3 })
    expect(await (await request('GET', 'owner')).json()).toMatchObject({ memberCount: 2, joined: false, revision: 3 })
    const cancel = await request('PATCH', 'first', { joined: false })
    expect(await cancel.json()).toMatchObject({ memberCount: 1, joined: false, revision: 4 })
    expect(await (await request('PATCH', 'first', { joined: false })).json()).toMatchObject({ memberCount: 1, revision: 4 })
  })

  it('propagates 503 when the upstream storage service fails to write', async () => {
    failNextWrite = true
    expect((await request('PUT', 'owner', { title: '周末联机', capacity: 4 })).status).toBe(503)
    expect(signups.size).toBe(0)
  })
})
