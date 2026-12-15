import type { WebBuildPage, WebBuildProject, WebBuildRoomMember, WebBuildRoomMessage, WebBuildSummary } from '~~/server/utils/web-build-page'
import type { ServerAuthUser } from './cloudbase-auth'
import { createHash, randomUUID } from 'node:crypto'
import { createError } from 'h3'
import { parseWebBuildPage } from '~~/server/utils/web-build-page'
import { moderateText } from './moderation'
import { storeWebBuildArtifact } from './web-build-artifacts'
import { webBuildIdPattern, webBuildShareUrl } from './web-build-config'
import { invitationUnavailable, webBuildInvitationClient } from './web-build-invitation-client'
import {
  casWriteWebBuildDoc,
  fetchPublicWebBuild,
  getWebBuildDoc,
  listWebBuildDocs,
  publishWebBuildReleaseDoc,
  reserveWebBuildQuota,
} from './web-build-ops-client'

type InvitationProject = Project & { _id: string }

function invitationProject(project: InvitationProject | undefined, uid: string, id?: string) {
  if (!project || typeof project._id !== 'string' || !webBuildIdPattern.test(project._id) || project.blockedAt
    || (id === undefined ? !roomActor(project, uid) : project._id !== id || project.ownerUid !== uid)) {
    throw invitationUnavailable()
  }
  return project
}

const dailyLimits = { generate: 8, publish: 12, chat: 120, friendInvite: 32 } as const
const limitMessages = {
  generate: '已达到今日网页生成次数上限',
  publish: '已达到今日网页发布次数上限',
  chat: '已达到今日项目聊天发送次数上限',
  friendInvite: '已达到今日好友邀请次数上限',
}
const roomCapacity = 8
const roomMessageLimit = 50
const inviteDuration = 24 * 60 * 60 * 1000
const CAS_MAX_ATTEMPTS = 5

interface RoomMember extends WebBuildRoomMember {
  uid: string
}

interface Room {
  owner: WebBuildRoomMember
  members: RoomMember[]
  messages: WebBuildRoomMessage[]
  invite: { digest: string, expiresAt: number } | null
  friendInvites?: { epoch: string, expiresAt: number } | null
}

interface Project {
  kind: 'project'
  ownerUid: string
  revision: number
  page: WebBuildPage
  prompts: string[]
  releaseId: string | null
  publishedRevision: number | null
  blockedAt?: number
  updatedAt: number
  room?: Room
  collaboratorUids?: string[]
}

interface Release {
  kind: 'release'
  projectId: string
  revision: number
  page: WebBuildPage
  artifactSha256: string
}

type Stored = Project | Release | { kind: 'quota', count: number }

function newId() {
  return randomUUID().replaceAll('-', '')
}

async function read(id: string): Promise<Stored | undefined> {
  const doc = await getWebBuildDoc(id)
  return (doc ?? undefined) as Stored | undefined
}

export function missingWebBuild(): never {
  throw createError({ statusCode: 404, statusMessage: '网页不存在或已停用' })
}

function assertRevision(project: Project, expected: unknown) {
  if (project.revision !== expected)
    throw createError({ statusCode: 409, statusMessage: '网页已有更新，请刷新后再试' })
}

function storedPage(page: unknown) {
  const parsed = parseWebBuildPage(page)
  if (!parsed)
    throw createError({ statusCode: 503, statusMessage: '网页内容暂不可用' })
  return parsed
}

async function readProject(id: string) {
  if (id.length !== 32 || !webBuildIdPattern.test(id))
    missingWebBuild()
  const project = await read(id)
  if (project?.kind !== 'project')
    missingWebBuild()
  return project
}

async function owned(id: string, uid: string) {
  const project = await readProject(id)
  if (project.ownerUid !== uid)
    missingWebBuild()
  return project
}

function roomActor(project: Project, uid: string): WebBuildRoomMember | undefined {
  if (!project.room)
    return
  if (project.ownerUid === uid)
    return project.room.owner
  const member = project.room.members.find(member => member.uid === uid)
  return member && { id: member.id, name: member.name }
}

async function editable(id: string, uid: string) {
  const project = await readProject(id)
  if (project.blockedAt || (project.ownerUid !== uid && !roomActor(project, uid)))
    missingWebBuild()
  return project
}

type ListedProject = Pick<Project, 'kind' | 'ownerUid' | 'releaseId' | 'blockedAt' | 'updatedAt' | 'collaboratorUids'> & {
  page: Pick<WebBuildPage, 'title'>
}

function summary(id: string, project: ListedProject, uid: string): WebBuildSummary {
  return {
    id,
    title: project.page.title,
    updatedAt: project.updatedAt,
    role: project.ownerUid === uid ? 'owner' : 'member',
    shareUrl: project.releaseId && !project.blockedAt ? webBuildShareUrl(id) : null,
  }
}

function serialize(id: string, project: Project, uid: string): WebBuildProject {
  const { title: _title, ...item } = summary(id, project, uid)
  const actor = roomActor(project, uid)
  const room = actor && project.room
  return {
    ...item,
    revision: project.revision,
    page: storedPage(project.page),
    prompts: item.role === 'owner' ? project.prompts : room?.messages.filter(message => message.kind === 'edit').slice(-8).map(message => message.text) ?? [],
    publishedRevision: item.shareUrl ? project.publishedRevision : null,
    ...(room && actor && { room: {
      members: [room.owner, ...room.members.map(({ id, name }) => ({ id, name }))],
      viewerId: actor.id,
      messages: room.messages,
      inviteExpiresAt: item.role === 'owner' && room.invite && room.invite.expiresAt > Date.now() ? room.invite.expiresAt : null,
      ...(item.role === 'owner' && room.friendInvites && room.friendInvites.expiresAt > Date.now()
        && { friendInvitesExpireAt: room.friendInvites.expiresAt }),
    } }),
  }
}

async function casUpdateProject<T>(
  id: string,
  transform: (project: Project) => Promise<{ next?: Project, result: T, write?: boolean }> | { next?: Project, result: T, write?: boolean },
): Promise<T> {
  for (let attempt = 1; attempt <= CAS_MAX_ATTEMPTS; attempt += 1) {
    const project = await readProject(id)
    const outcome = await transform(project)
    if (outcome.write === false || !outcome.next)
      return outcome.result
    const res = await casWriteWebBuildDoc({
      id,
      expectedRevision: project.revision,
      expectedUpdatedAt: project.updatedAt,
      doc: outcome.next as unknown as Record<string, unknown>,
    })
    if (res.ok)
      return outcome.result
    if (res.code === 'missing')
      missingWebBuild()
  }
  throw createError({ statusCode: 409, statusMessage: '网页已有更新，请刷新后再试' })
}

export async function listWebBuilds(uid: string, includeShared = false) {
  const docs = await listWebBuildDocs(uid, includeShared)
  return (docs as (ListedProject & { _id: string })[])
    .filter(project => project.kind === 'project' && !project.blockedAt && (project.ownerUid === uid || (includeShared && project.collaboratorUids?.includes(uid))))
    .sort((a, b) => b.updatedAt - a.updatedAt)
    .slice(0, 100)
    .map(project => summary(project._id, project, uid))
}

export async function getOwnedWebBuild(id: string, uid: string) {
  const project = await owned(id, uid)
  if (project.blockedAt)
    missingWebBuild()
  return serialize(id, project, uid)
}

export async function getEditableWebBuild(id: string, uid: string) {
  return serialize(id, await editable(id, uid), uid)
}

export async function reserveWebBuildAction(uid: string, action: keyof typeof dailyLimits) {
  const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Shanghai', dateStyle: 'short' }).format()
  const key = `quota_${createHash('sha256').update(JSON.stringify([uid, day, action])).digest('hex')}`
  const res = await reserveWebBuildQuota(key, dailyLimits[action])
  if (!res.ok)
    throw createError({ statusCode: 429, statusMessage: limitMessages[action] })
}

export async function saveWebBuildDraft(uid: string, page: WebBuildPage, prompt: string, prior?: Pick<WebBuildProject, 'id' | 'revision' | 'room'>) {
  if (!prior) {
    const id = newId()
    const project: Project = {
      kind: 'project',
      ownerUid: uid,
      revision: 1,
      page,
      prompts: [prompt],
      releaseId: null,
      publishedRevision: null,
      updatedAt: Date.now(),
    }
    const written = await casWriteWebBuildDoc({
      id,
      expectMissing: true,
      doc: project as unknown as Record<string, unknown>,
    })
    if (!written.ok)
      throw createError({ statusCode: 503, statusMessage: '暂时无法保存网页' })
    return serialize(id, project, uid)
  }

  return casUpdateProject(prior.id, (project) => {
    if (project.blockedAt || (project.ownerUid !== uid && !roomActor(project, uid)))
      missingWebBuild()
    assertRevision(project, prior.revision)
    const updated: Project = {
      ...project,
      page,
      revision: project.revision + 1,
      prompts: [...project.prompts, prompt].slice(-8),
      updatedAt: Math.max(Date.now(), project.updatedAt + 1),
    }
    const actor = roomActor(project, uid)
    if (prior.room && actor && project.room)
      updated.room = appendRoomMessage(project.room, actor, 'edit', prompt)
    return { next: updated, result: serialize(prior.id, updated, uid) }
  })
}

function appendRoomMessage(room: Room, author: WebBuildRoomMember, kind: WebBuildRoomMessage['kind'], text: string): Room {
  const message = { id: newId(), author, kind, text, createdAt: Date.now() }
  return { ...room, messages: [...room.messages, message].slice(-roomMessageLimit) }
}

function actorName(user: ServerAuthUser, fallback: string) {
  const name = user.name?.trim()
  return name && name.length <= 40 ? name : fallback
}

function inviteDigest(code: string) {
  return createHash('sha256').update(code).digest('hex')
}

function roomForInviting(project: Project, user: ServerAuthUser): Room {
  if (project.blockedAt)
    missingWebBuild()
  const room = project.room ?? { owner: { id: 'owner', name: actorName(user, '项目所有者') }, members: [], messages: [], invite: null }
  requireRoomSeat(room)
  return room
}

function requireRoomSeat(room: Room) {
  if (room.members.length >= roomCapacity - 1)
    throw createError({ statusCode: 409, statusMessage: '项目已满（最多 8 人）', data: { code: 'WEB_BUILD_ROOM_FULL' } })
}

export async function createWebBuildRoomInvite(id: string, user: ServerAuthUser) {
  return casUpdateProject(id, (project) => {
    if (project.ownerUid !== user.uid)
      missingWebBuild()
    const current = roomForInviting(project, user)
    const inviteCode = `${id}.${newId()}`
    const room = { ...current, invite: { digest: inviteDigest(inviteCode), expiresAt: Date.now() + inviteDuration } }
    const next: Project = { ...project, room, updatedAt: Math.max(Date.now(), project.updatedAt + 1) }
    return { next, result: { project: serialize(id, next, user.uid), inviteCode } }
  })
}

export async function revokeWebBuildRoomInvite(id: string, uid: string) {
  return casUpdateProject(id, (project) => {
    if (project.ownerUid !== uid || project.blockedAt || !project.room)
      missingWebBuild()
    const room = { ...project.room, invite: null, friendInvites: null }
    const next: Project = { ...project, room, updatedAt: Math.max(Date.now(), project.updatedAt + 1) }
    return { next, result: { project: serialize(id, next, uid) } }
  })
}

export async function joinWebBuildRoom(code: string, user: ServerAuthUser) {
  if (code.length !== 65 || !/^[a-f0-9]{32}\.[a-f0-9]{32}$/.test(code))
    throw createError({ statusCode: 400, statusMessage: '请输入完整的项目邀请码' })
  const id = code.slice(0, 32)
  return casUpdateProject(id, (project) => {
    const current = project.room
    if (project.blockedAt || !current)
      missingWebBuild()
    if (roomActor(project, user.uid))
      return { write: false, result: { project: serialize(id, project, user.uid) } }
    if (!current.invite || current.invite.expiresAt <= Date.now() || current.invite.digest !== inviteDigest(code))
      missingWebBuild()
    requireRoomSeat(current)
    const member = { uid: user.uid, id: newId(), name: actorName(user, '成员') }
    const room = { ...current, members: [...current.members, member] }
    const collaboratorUids = room.members.map(m => m.uid)
    const next: Project = {
      ...project,
      room,
      collaboratorUids,
      updatedAt: Math.max(Date.now(), project.updatedAt + 1),
    }
    return { next, result: { project: serialize(id, next, user.uid) } }
  })
}

export async function sendWebBuildFriendInvite(id: string, user: ServerAuthUser, targetId: string, checkPeer: (target: string) => Promise<void>) {
  const call = webBuildInvitationClient<InvitationProject>()
  const args = { uid: user.uid, handle: id }
  const initial = invitationProject((await call('prepareSend', args)).project, user.uid, id)
  roomForInviting(initial, user)
  storedPage(initial.page)
  await checkPeer(targetId)
  const result = await call('send', { ...args, peer: targetId, name: actorName(user, '项目所有者') })
  return { project: serialize(id, invitationProject(result.project, user.uid, id), user.uid) }
}

export async function acceptWebBuildFriendInvite(noticeId: string, user: ServerAuthUser, checkPeer: (target: string) => Promise<void>) {
  const call = webBuildInvitationClient<InvitationProject>()
  const args = { uid: user.uid, handle: noticeId }
  const initial = await call('prepareAccept', args)
  let project = initial.project
  if (!project) {
    if (typeof initial.peer !== 'string' || !initial.peer || initial.peer === user.uid)
      throw invitationUnavailable()
    await checkPeer(initial.peer)
    project = (await call('accept', { ...args, peer: initial.peer, name: actorName(user, '成员') })).project
  }
  const memberProject = invitationProject(project, user.uid)
  return { project: serialize(memberProject._id, memberProject, user.uid) }
}

export async function changeWebBuildRoomMembers(id: string, uid: string, removeMemberId?: string) {
  return casUpdateProject(id, (project) => {
    if (project.blockedAt || (project.ownerUid !== uid && !roomActor(project, uid)))
      missingWebBuild()
    const current = project.room
    const isOwner = project.ownerUid === uid
    if (!current || (removeMemberId !== undefined) !== isOwner)
      missingWebBuild()
    const members = current.members.filter(member => isOwner ? member.id !== removeMemberId : member.uid !== uid)
    const room = {
      ...current,
      members,
      ...(isOwner && current.members.length !== members.length && { invite: null, friendInvites: null }),
    }
    const next: Project = {
      ...project,
      room,
      collaboratorUids: members.map(member => member.uid),
      updatedAt: Math.max(Date.now(), project.updatedAt + 1),
    }
    return { next, result: isOwner ? { project: serialize(id, next, uid) } : {} }
  })
}

export async function moderateWebBuildRoomMessage(id: string, uid: string, text: string) {
  const result = await moderateText({ content: text, userId: uid, dataId: `web-build-chat-${id}-${newId()}`, scene: 'web_build_chat' })
  if (result.error)
    throw createError({ statusCode: 503, statusMessage: '项目聊天审核暂不可用' })
  if (result.suggestion !== 'Pass')
    throw createError({ statusCode: 422, statusMessage: '消息未通过审核，请修改后重试' })
}

export async function sendWebBuildRoomMessage(id: string, uid: string, text: string) {
  const initial = await editable(id, uid)
  if (!initial.room)
    missingWebBuild()
  await reserveWebBuildAction(uid, 'chat')
  await moderateWebBuildRoomMessage(id, uid, text)

  return casUpdateProject(id, (project) => {
    const actor = roomActor(project, uid)
    if (project.blockedAt || !project.room || !actor)
      missingWebBuild()
    const room = appendRoomMessage(project.room, actor, 'chat', text)
    const next: Project = { ...project, room, updatedAt: Math.max(Date.now(), project.updatedAt + 1) }
    return { next, result: { project: serialize(id, next, uid) } }
  })
}

export async function publishWebBuild(id: string, uid: string, revision: unknown) {
  const project = await owned(id, uid)
  if (project.blockedAt)
    missingWebBuild()
  assertRevision(project, revision)
  if (project.releaseId && project.publishedRevision === revision)
    return serialize(id, project, uid)

  const page = storedPage(project.page)
  await reserveWebBuildAction(uid, 'publish')
  const result = await moderateText({
    content: [page.title, page.description, ...page.sections.flatMap(section => [section.title, section.text])].join('\n'),
    userId: uid,
    dataId: `web-build-${id}-${project.revision}`,
    scene: 'web_build',
  })
  if (result.error)
    throw createError({ statusCode: 503, statusMessage: '网页内容审核暂不可用' })
  if (result.suggestion !== 'Pass')
    throw createError({ statusCode: 422, statusMessage: '网页未通过发布审核，请修改内容后重试' })

  const { releaseId, sha256 } = await storeWebBuildArtifact(id, project.revision, page)
  const release: Release = { kind: 'release', projectId: id, revision: project.revision, page, artifactSha256: sha256 }
  const updatedFields = { releaseId, publishedRevision: project.revision, updatedAt: Math.max(Date.now(), project.updatedAt + 1) }
  const nextProject: Project = { ...project, ...updatedFields }
  const published = await publishWebBuildReleaseDoc({
    projectId: id,
    expectedRevision: Number(revision),
    releaseId,
    releaseDoc: release as unknown as Record<string, unknown>,
    projectDoc: nextProject as unknown as Record<string, unknown>,
  })
  if (!published.ok) {
    if (published.code === 'missing')
      missingWebBuild()
    throw createError({ statusCode: 409, statusMessage: '网页已有更新，请刷新后再试' })
  }
  return serialize(id, nextProject, uid)
}

export async function withdrawWebBuild(id: string, uid: string, revision: unknown) {
  return casUpdateProject(id, (project) => {
    if (project.ownerUid !== uid)
      missingWebBuild()
    assertRevision(project, revision)
    const next: Project = {
      ...project,
      releaseId: null,
      publishedRevision: null,
      revision: project.revision + 1,
      updatedAt: Math.max(Date.now(), project.updatedAt + 1),
    }
    return { next, result: serialize(id, next, uid) }
  })
}

export async function getWebBuildForSubmission(id: string, uid: string, revision: unknown) {
  const project = await owned(id, uid)
  if (project.blockedAt)
    missingWebBuild()
  assertRevision(project, revision)
  if (!project.releaseId || project.publishedRevision !== revision)
    throw createError({ statusCode: 409, statusMessage: '请先发布当前版本再投稿' })
  const release = await read(project.releaseId)
  if (!isStaticRelease(release, id) || release.revision !== revision)
    missingWebBuild()
  return { releaseId: project.releaseId, page: storedPage(release.page) }
}

function isStaticRelease(release: Stored | undefined, projectId: string): release is Release {
  return release?.kind === 'release' && release.projectId === projectId
    && typeof release.artifactSha256 === 'string' && /^[a-f0-9]{64}$/.test(release.artifactSha256)
}

export async function getPublicWebBuild(id: string, version?: string) {
  return fetchPublicWebBuild(id, version)
}
