import type { AddressInfo } from 'node:net'
import { createHash, randomUUID } from 'node:crypto'
import { createServer } from 'node:http'
import { createApp, createRouter, defineEventHandler, toNodeListener } from 'h3'
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { clearCloudbaseAuthCache } from '../../server/utils/cloudbase-auth'

interface Scene {
  schemaVersion: 1
  size: number
  palette: { board: string, grid: string, black: string, white: string }
  interaction: { gesture: 'drag-to-place', action: 'place' }
}

interface BoardDoc {
  scene: Scene
  black: string
  white: string | null
  moves: Array<{ row: number, column: number, actionId: string }>
}

interface SignupDoc {
  title: string
  capacity: number
  owner: string
  members: string[]
  revision: number
}

const defaultScene: Scene = {
  schemaVersion: 1,
  size: 9,
  palette: { board: '#e4b578', grid: '#583820', black: '#242027', white: '#fff7e9' },
  interaction: { gesture: 'drag-to-place', action: 'place' },
}

const boards = new Map<string, BoardDoc>()
const signups = new Map<string, SignupDoc>()
let queue: Promise<unknown> = Promise.resolve()

function serializeRun<T>(fn: () => T): Promise<T> {
  const next = queue.then(fn)
  queue = next.catch(() => undefined)
  return next
}

function keyOf(id: string, uid: string) {
  return createHash('sha256').update(JSON.stringify([id, uid])).digest('hex')
}

function seatOf(idx: number) {
  return idx % 2 === 0 ? 'black' as const : 'white' as const
}

function winnerOf(moves: BoardDoc['moves'], size: number): 'black' | 'white' | null {
  const last = moves.at(-1)
  if (!last || moves.length < 9)
    return null
  const winner = seatOf(moves.length - 1)
  const stones = new Set(moves.flatMap((m, i) => seatOf(i) === winner ? [m.row * size + m.column] : []))
  for (const [dy, dx] of [[0, 1], [1, 0], [1, 1], [1, -1]] as const) {
    let count = 1
    for (const dir of [-1, 1]) {
      let r = last.row + dy * dir
      let c = last.column + dx * dir
      while (r >= 0 && r < size && c >= 0 && c < size && stones.has(r * size + c)) {
        count += 1
        r += dy * dir
        c += dx * dir
      }
    }
    if (count >= 5)
      return winner
  }
  return null
}

function boardSnap(id: string, board: BoardDoc, viewer: string) {
  const seat = board.black === viewer ? 'black' as const : board.white === viewer ? 'white' as const : null
  const winner = winnerOf(board.moves, board.scene.size)
  const status = !board.white ? 'waiting' as const : winner ? 'won' as const : board.moves.length === board.scene.size ** 2 ? 'draw' as const : 'playing' as const
  return {
    schemaVersion: 1 as const,
    boardId: id,
    scene: board.scene,
    revision: 1 + Number(board.white !== null) + board.moves.length,
    status,
    seat,
    turn: status === 'playing' ? seatOf(board.moves.length) : null,
    winner,
    pieces: board.moves.map(({ row, column }, index) => ({ row, column, color: seatOf(index) })),
  }
}

function boardCard(id: string, board: BoardDoc, viewer: string) {
  const snap = boardSnap(id, board, viewer)
  const actions: Record<string, { label: string, enabled: boolean }> = {}
  if (snap.status === 'waiting' && snap.seat === null)
    actions['board.join'] = { label: '加入执白', enabled: true }
  if (snap.status === 'playing' && snap.seat === snap.turn)
    actions['board.place'] = { label: '落子', enabled: true }
  return {
    schemaVersion: 1,
    reference: { type: 'play.board', instanceId: id },
    revision: snap.revision,
    finished: snap.status === 'won' || snap.status === 'draw',
    fallbackText: '联机五子棋',
    template: {
      schemaVersion: 1,
      components: [
        { kind: 'title', field: 'title' },
        { kind: 'text', field: 'status' },
        { kind: 'gomoku', field: 'board', action: 'board.place' },
        { kind: 'text', field: 'hint' },
        { kind: 'button', action: 'board.join' },
      ],
    },
    data: { title: '联机五子棋', status: snap.status, hint: '', board: snap },
    actions,
  }
}

function signupSnap(id: string, doc: SignupDoc, viewer: string) {
  return {
    schemaVersion: 1,
    signupId: id,
    title: doc.title,
    capacity: doc.capacity,
    memberCount: doc.members.length,
    joined: doc.members.includes(viewer),
    revision: doc.revision,
  }
}

function signupCard(id: string, doc: SignupDoc, viewer: string) {
  const s = signupSnap(id, doc, viewer)
  const hasSpace = s.memberCount < s.capacity
  return {
    schemaVersion: 1,
    reference: { type: 'team.signup', instanceId: id },
    revision: s.revision,
    finished: false,
    fallbackText: s.title,
    template: {
      schemaVersion: 1,
      components: [
        { kind: 'title', field: 'title' },
        { kind: 'seats', filled: 'memberCount', total: 'capacity' },
        { kind: 'text', field: 'count' },
        { kind: 'text', field: 'status' },
        { kind: 'button', action: 'signup.join' },
        { kind: 'button', action: 'signup.cancel' },
      ],
    },
    data: { title: s.title, memberCount: s.memberCount, capacity: s.capacity, count: `${s.memberCount}/${s.capacity} 人已报名`, status: '' },
    actions: s.joined ? { 'signup.cancel': { label: '取消报名', enabled: true } } : { 'signup.join': { label: '报名', enabled: hasSpace } },
  }
}

function handleBoardAction(id: string, uid: string, command: Record<string, unknown>, joinRevision?: number) {
  const viewer = keyOf(id, uid)
  const current = boards.get(id)
  if (!current)
    return { status: 404, body: { code: 'BOARD_MISSING', message: '找不到这局五子棋' } }
  const before = boardSnap(id, current, viewer)
  if (command.action === 'join') {
    if (before.seat)
      return { status: 200, body: before }
    if (current.white)
      return { status: 409, body: { code: 'BOARD_FULL', message: '两席已满，可以观战' } }
    if (joinRevision !== undefined && joinRevision !== before.revision)
      return { status: 409, body: { code: 'BOARD_CONFLICT', message: '棋局已变化，请再试' } }
    const next = { ...current, white: viewer }
    boards.set(id, next)
    return { status: 200, body: boardSnap(id, next, viewer) }
  }
  if (command.action === 'place') {
    const row = command.row
    const column = command.column
    const actionId = command.actionId
    const expectedRevision = command.expectedRevision
    if (typeof row !== 'number' || typeof column !== 'number' || row < 0 || row >= current.scene.size || column < 0 || column >= current.scene.size || typeof actionId !== 'string' || typeof expectedRevision !== 'number' || expectedRevision < 2)
      return { status: 400, body: { code: 'BOARD_INVALID', message: '落子指令无效' } }
    if (!before.seat)
      return { status: 403, body: { code: 'BOARD_SPECTATOR', message: '观战者不能落子' } }
    const idx = current.moves.findIndex(m => m.actionId === actionId)
    if (idx >= 0) {
      const prev = current.moves[idx]!
      if (seatOf(idx) === before.seat && prev.row === row && prev.column === column && expectedRevision === idx + 2)
        return { status: 200, body: before }
      return { status: 409, body: { code: 'BOARD_CONFLICT', message: '落子指令已使用' } }
    }
    if (expectedRevision !== before.revision || before.status !== 'playing' || before.turn !== before.seat || current.moves.some(m => m.row === row && m.column === column))
      return { status: 409, body: { code: 'BOARD_CONFLICT', message: '棋局已变化，请重新落子' } }
    const next = { ...current, moves: [...current.moves, { row, column, actionId }] }
    boards.set(id, next)
    return { status: 200, body: boardSnap(id, next, viewer) }
  }
  return { status: 400, body: { code: 'BOARD_INVALID', message: '棋局指令无效' } }
}

const client = globalThis.fetch
let server: ReturnType<typeof createServer>
let base: string

function request(id: string, method: string, viewer?: string, body?: unknown, signal?: AbortSignal, ns = '/api/boards') {
  return client(`${base}${ns}/${id}`, {
    method,
    signal,
    headers: { 'Content-Type': 'application/json', ...(viewer && { Authorization: `Bearer ${viewer}` }) },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
}

function place(row: number, column: number, expectedRevision: number) {
  return { action: 'place', row, column, expectedRevision, actionId: randomUUID() }
}

async function watch(id: string, viewer: string, signal: AbortSignal, ns = '/api/boards') {
  const response = await request(`${id}/events`, 'GET', viewer, undefined, signal, ns)
  expect(response.headers.get('content-type')).toContain('text/event-stream')
  const reader = response.body!.pipeThrough(new TextDecoderStream()).getReader()
  let buffer = ''
  return async () => {
    while (true) {
      const end = buffer.indexOf('\n\n')
      if (end !== -1) {
        const frame = buffer.slice(0, end)
        buffer = buffer.slice(end + 2)
        if (frame.startsWith('data: '))
          return JSON.parse(frame.slice(6))
      }
      else {
        const { done, value } = await reader.read()
        if (done)
          throw new Error('SSE closed early')
        buffer += value
      }
    }
  }
}

beforeAll(async () => {
  vi.stubGlobal('defineEventHandler', defineEventHandler)
  vi.stubGlobal('useRuntimeConfig', () => ({ accountApiOrigin: 'https://api.yunle.fun' }))
  const handler = (await import('../../server/api/boards/[id]/index')).default
  const events = (await import('../../server/api/boards/[id]/events.get')).default
  const path = '/api/boards/:id'
  const common = (await import('../../server/api/conversation-cards/[type]/[id]/index')).default
  const commonEvents = (await import('../../server/api/conversation-cards/[type]/[id]/events.get')).default
  const signup = (await import('../../server/api/team-signups/[id]')).default
  const invite = (await import('../../server/routes/cards/[type]/[id].get')).default
  const cardPath = '/api/conversation-cards/:type/:id'
  const app = createApp()
  app.use(createRouter()
    .get(path, handler).put(path, handler).patch(path, handler).get(`${path}/events`, events)
    .put('/api/team-signups/:id', signup)
    .get(cardPath, common).patch(cardPath, common).get(`${cardPath}/events`, commonEvents)
    .get('/cards/:type/:id', invite))
  server = createServer(toNodeListener(app))
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve))
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
})

beforeEach(() => {
  boards.clear()
  signups.clear()
  clearCloudbaseAuthCache()
  vi.stubGlobal('fetch', vi.fn(async (target: string | URL, init?: RequestInit) => {
    const url = new URL(String(target))
    const uid = new Headers(init?.headers).get('authorization')?.replace(/^Bearer /, '') || ''
    if (url.origin === 'https://auth.yunle.fun')
      return Response.json({ sub: uid, status: 'ACTIVE' })

    const method = (init?.method || 'GET').toUpperCase()
    const body = init?.body ? JSON.parse(String(init.body)) as Record<string, unknown> : {}
    const parts = url.pathname.split('/').filter(Boolean)

    return serializeRun(() => {
      if (parts[2] === 'boards') {
        const id = parts[3]!
        if (method === 'GET') {
          const doc = boards.get(id)
          if (!doc)
            return Response.json({ code: 'BOARD_MISSING', message: '找不到这局五子棋' }, { status: 404 })
          return Response.json(boardSnap(id, doc, keyOf(id, uid)))
        }
        if (method === 'PUT') {
          const rawScene = body.scene as Scene | undefined
          const template = rawScene ?? defaultScene
          if (!template || template.schemaVersion !== 1 || typeof template.size !== 'number' || !Number.isInteger(template.size) || template.size < 5 || template.size > 15 || template.interaction?.gesture !== 'drag-to-place')
            return Response.json({ code: 'BOARD_INVALID', message: '棋盘模板格式无效' }, { status: 400 })
          const viewer = keyOf(id, uid)
          const existing = boards.get(id)
          if (existing) {
            if (existing.black !== viewer || (rawScene && JSON.stringify(existing.scene) !== JSON.stringify(template)))
              return Response.json({ code: 'BOARD_CONFLICT', message: '棋盘已存在' }, { status: 409 })
            return Response.json(boardSnap(id, existing, viewer))
          }
          const created: BoardDoc = { scene: template, black: viewer, white: null, moves: [] }
          boards.set(id, created)
          return Response.json(boardSnap(id, created, viewer))
        }
        const res = handleBoardAction(id, uid, body)
        return Response.json(res.body, { status: res.status })
      }

      if (parts[2] === 'team-signups') {
        const id = parts[3]!
        if (method === 'PUT') {
          const owner = keyOf(id, uid)
          const created: SignupDoc = { title: String(body.title), capacity: Number(body.capacity), owner, members: [], revision: 1 }
          signups.set(id, created)
          return Response.json(signupSnap(id, created, owner))
        }
      }

      if (parts[2] === 'conversation-cards') {
        const type = decodeURIComponent(parts[3]!)
        const id = parts[4]!
        const viewer = keyOf(id, uid)
        if (type === 'team.signup') {
          const current = signups.get(id)
          if (!current)
            return Response.json({ code: 'SIGNUP_MISSING' }, { status: 404 })
          if (method === 'GET')
            return Response.json(signupCard(id, current, viewer))
          const { action, expectedRevision } = body
          if (action !== 'signup.join' && action !== 'signup.cancel')
            return Response.json({ code: 'CARD_INVALID', message: '不支持该动作' }, { status: 400 })
          const joined = action === 'signup.join'
          if (current.members.includes(viewer) !== joined) {
            if (expectedRevision !== current.revision)
              return Response.json({ code: 'SIGNUP_CONFLICT', message: '报名状态已变化' }, { status: 409 })
            const members = joined ? [...current.members, viewer] : current.members.filter(m => m !== viewer)
            const next = { ...current, members, revision: current.revision + 1 }
            signups.set(id, next)
            return Response.json(signupCard(id, next, viewer))
          }
          return Response.json(signupCard(id, current, viewer))
        }
        if (type === 'play.board') {
          const current = boards.get(id)
          if (!current)
            return Response.json({ code: 'BOARD_MISSING' }, { status: 404 })
          if (method === 'GET')
            return Response.json(boardCard(id, current, viewer))
          const { action, expectedRevision, actionId, input } = body
          if (action === 'board.join') {
            const res = handleBoardAction(id, uid, { action: 'join' }, Number(expectedRevision))
            return res.status === 200 ? Response.json(boardCard(id, boards.get(id)!, viewer)) : Response.json(res.body, { status: res.status })
          }
          if (action === 'board.place' && input && typeof input === 'object') {
            const { row, column } = input as { row: unknown, column: unknown }
            const res = handleBoardAction(id, uid, { action: 'place', row, column, expectedRevision, actionId })
            return res.status === 200 ? Response.json(boardCard(id, boards.get(id)!, viewer)) : Response.json(res.body, { status: res.status })
          }
          return Response.json({ code: 'CARD_INVALID', message: '不支持该动作' }, { status: 400 })
        }
      }

      return Response.json({}, { status: 404 })
    })
  }))
})

afterAll(async () => {
  vi.unstubAllGlobals()
  server.closeAllConnections()
  await new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve()))
})

describe('conversation board HTTP and SSE', () => {
  it('delivers a validated custom scene and keeps it on idempotent creation', async () => {
    const id = randomUUID()
    const scene = {
      schemaVersion: 1,
      size: 11,
      palette: { board: '#eedddd', grid: '#111111', black: '#000000', white: '#ffffff' },
      interaction: { gesture: 'drag-to-place', action: 'place' },
    }
    expect((await request(id, 'PUT', undefined, { scene })).status).toBe(401)
    expect((await request(`${id}/events`, 'GET')).status).toBe(401)
    expect((await request(id, 'PUT', 'black', { scene: { ...scene, size: 25 } })).status).toBe(400)
    expect((await request(id, 'PUT', 'black', { scene: { ...scene, interaction: { gesture: 'script', action: 'place' } } })).status).toBe(400)
    const created = await request(id, 'PUT', 'black', { scene })
    expect(created.headers.get('cache-control')).toBe('private, no-store')
    expect(await created.json()).toEqual({
      schemaVersion: 1,
      boardId: id,
      scene,
      revision: 1,
      status: 'waiting',
      seat: 'black',
      turn: null,
      winner: null,
      pieces: [],
    })
    expect(await (await request(id, 'PUT', 'black', {})).json()).toMatchObject({ scene, revision: 1 })
    expect((await request(id, 'PUT', 'white', { scene })).status).toBe(409)
  })

  it('pushes both turns to independent viewers, catches up after reconnect, and guards conflicting moves', async () => {
    const id = randomUUID()
    const close = new AbortController()
    const blackConnection = new AbortController()
    const timeout = setTimeout(() => close.abort(), 8_000)
    try {
      expect((await request(id, 'PUT', 'black', {})).status).toBe(200)
      const readBlack = await watch(id, 'black', AbortSignal.any([close.signal, blackConnection.signal]))
      expect(await readBlack()).toMatchObject({ revision: 1, status: 'waiting', seat: 'black' })
      const joiners = ['guest-a', 'guest-b']
      const joins = await Promise.all(joiners.map(viewer => request(id, 'PATCH', viewer, { action: 'join' })))
      expect(joins.map(result => result.status).sort()).toEqual([200, 409])
      const white = joiners[joins.findIndex(result => result.ok)]!
      const third = joiners[joins.findIndex(result => !result.ok)]!
      expect(await readBlack()).toMatchObject({ revision: 2, status: 'playing', turn: 'black' })
      const readWhite = await watch(id, white, close.signal)
      expect(await readWhite()).toMatchObject({ revision: 2, seat: 'white' })

      const first = place(4, 4, 2)
      expect((await request(id, 'PATCH', third, first)).status).toBe(403)
      expect((await request(id, 'PATCH', white, first)).status).toBe(409)
      expect((await request(id, 'PATCH', 'black', first)).status).toBe(200)
      expect(await readBlack()).toMatchObject({ revision: 3, turn: 'white', pieces: [{ row: 4, column: 4, color: 'black' }] })
      expect(await readWhite()).toMatchObject({ revision: 3, turn: 'white' })

      expect((await request(id, 'PATCH', white, place(9, 0, 3))).status).toBe(400)
      expect((await request(id, 'PATCH', white, place(4, 4, 3))).status).toBe(409)
      expect((await request(id, 'PATCH', white, place(4, 5, 2))).status).toBe(409)
      expect((await request(id, 'PATCH', white, place(4, 5, 3))).status).toBe(200)
      expect(await readBlack()).toMatchObject({ revision: 4, turn: 'black' })
      expect(await readWhite()).toMatchObject({ revision: 4, turn: 'black' })
      expect(await (await request(id, 'PATCH', 'black', first)).json()).toMatchObject({ revision: 4 })
      blackConnection.abort()
      const recovered = await watch(id, 'black', close.signal)
      expect(await recovered()).toMatchObject({
        revision: 4,
        seat: 'black',
        pieces: [
          { row: 4, column: 4, color: 'black' },
          { row: 4, column: 5, color: 'white' },
        ],
      })
      expect(await (await request(id, 'GET', third)).json()).toMatchObject({ revision: 4, seat: null })
    }
    finally {
      clearTimeout(timeout)
      close.abort()
    }
  }, 10_000)

  it('ends the game after five contiguous stones and rejects later moves', async () => {
    const id = randomUUID()
    await request(id, 'PUT', 'black', {})
    await request(id, 'PATCH', 'white', { action: 'join' })
    for (let i = 0; i < 4; i++) {
      expect((await request(id, 'PATCH', 'black', place(i, i, 2 + 2 * i))).status).toBe(200)
      expect((await request(id, 'PATCH', 'white', place(i, 8, 3 + 2 * i))).status).toBe(200)
    }
    const winning = await request(id, 'PATCH', 'black', place(4, 4, 10))
    expect(await winning.json()).toMatchObject({ revision: 11, status: 'won', turn: null, winner: 'black' })
    expect((await request(id, 'PATCH', 'white', place(4, 8, 11))).status).toBe(409)
  })
})

describe('common native conversation card contract', () => {
  const ns = '/api/conversation-cards'
  const command = (action: string, expectedRevision: number, input?: Record<string, number>) =>
    ({ schemaVersion: 1, action, actionId: randomUUID(), expectedRevision, input })

  it('supplies the signup template and pushes revisioned actions to a second viewer', async () => {
    const id = randomUUID()
    const card = `team.signup/${id}`
    const stream = new AbortController()
    const timeout = setTimeout(() => stream.abort(), 8_000)
    try {
      expect((await request(id, 'PUT', 'owner', { title: '开黑报名', capacity: 2 }, undefined, '/api/team-signups')).status).toBe(200)
      expect((await request(card, 'GET', undefined, undefined, undefined, ns)).status).toBe(401)
      const readOwner = await watch(card, 'owner', stream.signal, ns)
      const initial = await readOwner()
      expect(initial).toMatchObject({
        reference: { type: 'team.signup', instanceId: id },
        revision: 1,
        data: { title: '开黑报名', memberCount: 0, capacity: 2 },
        actions: { 'signup.join': { label: '报名', enabled: true } },
      })
      expect(initial.template.components).toContainEqual({ kind: 'seats', filled: 'memberCount', total: 'capacity' })
      const act = (body: unknown) => request(card, 'PATCH', 'member', body, undefined, ns)
      const join = command('signup.join', 1)
      expect(await (await act(join)).json()).toMatchObject({ revision: 2, actions: { 'signup.cancel': { enabled: true } } })
      expect(await (await act(join)).json()).toMatchObject({ revision: 2 })
      expect((await act(command('signup.cancel', 1))).status).toBe(409)
      expect(await readOwner()).toMatchObject({ revision: 2, data: { memberCount: 1 }, actions: { 'signup.join': { enabled: true } } })
      expect(await (await act(command('signup.cancel', 2))).json()).toMatchObject({ revision: 3, data: { memberCount: 0 } })
      expect(await readOwner()).toMatchObject({ revision: 3, data: { memberCount: 0 } })
    }
    finally {
      clearTimeout(timeout)
      stream.abort()
    }
  }, 10_000)

  it('shares the same action and snapshot envelopes for Canvas and rejects app-specific actions on another card', async () => {
    const id = randomUUID()
    await request(id, 'PUT', 'black', {})
    const card = `play.board/${id}`
    const response = await request(card, 'GET', 'white', undefined, undefined, ns)
    const state = await response.json()
    expect(state.template.components).toContainEqual({ kind: 'gomoku', field: 'board', action: 'board.place' })
    expect(state.actions).toEqual({ 'board.join': { label: '加入执白', enabled: true } })
    expect((await request(card, 'PATCH', 'white', command('signup.join', 1), undefined, ns)).status).toBe(400)
    expect((await request(card, 'PATCH', 'white', command('board.join', 1), undefined, ns)).status).toBe(200)
    const move = command('board.place', 2, { row: 4, column: 4 })
    const played = await request(card, 'PATCH', 'black', move, undefined, ns)
    expect(await played.json()).toMatchObject({ revision: 3, data: { board: { pieces: [{ row: 4, column: 4, color: 'black' }] } } })
    expect(await (await request(card, 'PATCH', 'black', move, undefined, ns)).json()).toMatchObject({ revision: 3 })

    const landing = await request(card, 'GET', undefined, undefined, undefined, '/cards')
    expect(landing.status).toBe(200)
    expect(landing.headers.get('referrer-policy')).toBe('no-referrer')
    expect(await landing.text()).toContain(`href="yunlefun://card/${card}"`)
    expect((await request(`${card}?role=player`, 'GET', undefined, undefined, undefined, '/cards')).status).toBe(404)
  })
})
