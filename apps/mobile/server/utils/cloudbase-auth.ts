import type { H3Event } from 'h3'
import { Buffer } from 'node:buffer'
import { createHash } from 'node:crypto'
import process from 'node:process'
import { createError, getRequestHeader } from 'h3'
import { resolveCloudbaseEnvId } from './cloudbase-config'

const DEFAULT_AUTH_USERINFO_URL = 'https://auth.yunle.fun/api/auth/oauth2/userinfo'

interface CachedAuthUser {
  user: ServerAuthUser
  expiresAt: number
}

export interface ServerAuthUser {
  uid: string
  name?: string
  picture?: string
  handle?: string
  phoneVerified: boolean
  accountStatus: 'active' | 'suspended'
  anonymous: boolean
}

interface CloudbaseUserProfile {
  sub?: string
  uid?: string
  id?: string
  name?: string
  nickname?: string
  picture?: string
  avatar_url?: string
  username?: string
  preferred_username?: string
}

const CACHE_LIMIT = 500
const CACHE_MAX_TTL_MS = 5 * 60 * 1000
const authCache = new Map<string, CachedAuthUser>()

export function parseBearerToken(header: string | undefined | null): string | null {
  if (!header)
    return null
  const trimmed = header.trim()
  if (!trimmed.toLowerCase().startsWith('bearer '))
    return null
  return trimmed.slice(7).trim() || null
}

export function readJwtExpiry(token: string): number | null {
  const payloadPart = token.split('.')[1]
  if (!payloadPart)
    return null
  try {
    const payload = JSON.parse(base64UrlDecode(payloadPart)) as unknown
    if (!isRecord(payload) || typeof payload.exp !== 'number')
      return null
    return payload.exp * 1000
  }
  catch {
    return null
  }
}

export function clearCloudbaseAuthCache() {
  authCache.clear()
}

export async function requireCloudbaseUser(event: H3Event): Promise<ServerAuthUser> {
  const user = await verifyCloudbaseUser(event)
  if (!user) {
    throw createError({
      statusCode: 401,
      message: '请先登录',
    })
  }
  return user
}

/** 需要真实注册账号，但不强制手机号验证。 */
export async function requireRegisteredCloudbaseUser(event: H3Event): Promise<ServerAuthUser> {
  const user = await requireCloudbaseUser(event)
  if (user.anonymous) {
    throw createError({
      statusCode: 403,
      statusMessage: '请使用正式账号登录',
    })
  }
  if (user.accountStatus !== 'active') {
    throw createError({
      statusCode: 403,
      statusMessage: '当前账号状态不能执行此操作',
    })
  }
  return user
}

/** 应用提交等高信任操作要求已验证手机号、非匿名且账号状态正常。 */
export async function requireVerifiedCloudbaseUser(event: H3Event): Promise<ServerAuthUser> {
  const user = await requireRegisteredCloudbaseUser(event)
  assertVerifiedCloudbasePhone(user)
  return user
}

export function assertVerifiedCloudbasePhone(user: ServerAuthUser) {
  if (!user.phoneVerified) {
    throw createError({
      statusCode: 403,
      statusMessage: '提交应用前请先验证云乐坊手机号',
    })
  }
}

export async function tryGetCloudbaseUser(event: H3Event): Promise<ServerAuthUser | null> {
  return verifyCloudbaseUser(event)
}

type ProbeResult
  = | { status: 'ok', profile: CloudbaseUserProfile, rawRecord: Record<string, unknown> }
    | { status: 'invalid' }

function resolveAuthUserinfoUrl(config: Record<string, unknown>): string {
  const candidates = [config.authUserinfoUrl, process.env.NUXT_AUTH_USERINFO_URL, process.env.AUTH_USERINFO_URL]
  for (const candidate of candidates) {
    if (typeof candidate === 'string' && candidate.trim())
      return candidate.trim()
  }
  return DEFAULT_AUTH_USERINFO_URL
}

function resolveLegacyFallbackEnabled(config: Record<string, unknown>): boolean {
  if (typeof config.authLegacyCloudbaseFallback === 'boolean')
    return config.authLegacyCloudbaseFallback
  const raw = process.env.NUXT_AUTH_LEGACY_CLOUDBASE_FALLBACK ?? process.env.AUTH_LEGACY_CLOUDBASE_FALLBACK
  if (typeof raw === 'string' && raw.trim().toLowerCase() === 'false')
    return false
  return true
}

function isPrimaryIssuerToken(claims: Record<string, unknown> | null, userinfoUrl: string): boolean {
  const iss = claims && typeof claims.iss === 'string' ? claims.iss.trim() : ''
  if (!iss)
    return false
  try {
    return new URL(iss).origin === new URL(userinfoUrl).origin
  }
  catch {
    return false
  }
}

async function probeAuthEndpoint(endpoint: string, token: string): Promise<ProbeResult> {
  let response: Response
  try {
    response = await fetch(endpoint, {
      headers: { Authorization: `Bearer ${token}` },
      redirect: 'error',
      signal: AbortSignal.timeout(5000),
    })
  }
  catch {
    throw authServiceUnavailable()
  }

  if (!response.ok) {
    if (response.status === 401 || response.status === 403 || response.status === 404)
      return { status: 'invalid' }
    if (response.status === 400) {
      let failure: unknown
      try {
        failure = await response.json()
      }
      catch {
        throw authServiceUnavailable()
      }
      if (isRecord(failure)
        && ((failure.error === 'failed_precondition' && failure.error_code === 9)
          || ['invalid_token', 'invalid_grant', 'unauthenticated', 'access_token_expired', 'user_not_found'].includes(String(failure.error)))) {
        return { status: 'invalid' }
      }
    }
    throw authServiceUnavailable()
  }

  let rawProfile: unknown
  try {
    rawProfile = await response.json()
  }
  catch {
    throw authServiceUnavailable()
  }
  const profile = normalizeCloudbaseProfile(rawProfile)
  if (!profile?.sub)
    throw authServiceUnavailable()

  return {
    status: 'ok',
    profile,
    rawRecord: isRecord(rawProfile) ? rawProfile : {},
  }
}

async function verifyCloudbaseUser(event: H3Event): Promise<ServerAuthUser | null> {
  const authorization = getRequestHeader(event, 'authorization')
  const token = parseBearerToken(authorization)
  if (!token)
    return null

  const expiresAt = readJwtExpiry(token)
  if (expiresAt !== null && expiresAt <= Date.now())
    return null

  const cacheKey = hashToken(token)
  const cached = authCache.get(cacheKey)
  if (cached && cached.expiresAt > Date.now())
    return cached.user

  const config = useRuntimeConfig() as Record<string, unknown>
  const userinfoUrl = resolveAuthUserinfoUrl(config)
  const legacyFallbackEnabled = resolveLegacyFallbackEnabled(config)
  const claims = readJwtPayload(token)

  let matched = await probeAuthEndpoint(userinfoUrl, token)
  if (matched.status !== 'ok') {
    if (!legacyFallbackEnabled || isPrimaryIssuerToken(claims, userinfoUrl))
      return null
    const envId = resolveCloudbaseEnvId(config)
    const legacyEndpoint = `https://${envId}.api.tcloudbasegateway.com/auth/v1/user/me`
    matched = await probeAuthEndpoint(legacyEndpoint, token)
    if (matched.status !== 'ok')
      return null
  }

  const { profile, rawRecord } = matched
  const user: ServerAuthUser = {
    uid: profile.sub!,
    name: profile.name || profile.nickname,
    picture: profile.picture || profile.avatar_url,
    handle: profile.username || profile.preferred_username,
    phoneVerified: hasVerifiedPhone(rawRecord, claims),
    accountStatus: accountIsSuspended(rawRecord, claims) ? 'suspended' : 'active',
    anonymous: isAnonymousCloudbaseUser(rawRecord, claims),
  }

  const ttl = expiresAt === null
    ? CACHE_MAX_TTL_MS
    : Math.max(0, Math.min(expiresAt - Date.now(), CACHE_MAX_TTL_MS))
  setAuthCache(cacheKey, user, Date.now() + ttl)

  return user
}

function authServiceUnavailable() {
  return createError({
    statusCode: 503,
    statusMessage: 'Authentication service unavailable',
    message: '暂时无法验证登录状态，请稍后重试',
  })
}

function setAuthCache(cacheKey: string, user: ServerAuthUser, expiresAt: number) {
  if (authCache.size >= CACHE_LIMIT) {
    const oldestKey = authCache.keys().next().value as string | undefined
    if (oldestKey)
      authCache.delete(oldestKey)
  }
  authCache.set(cacheKey, { user, expiresAt })
}

function hashToken(token: string): string {
  return createHash('sha256').update(token).digest('hex')
}

function base64UrlDecode(value: string): string {
  const normalized = value.replace(/-/g, '+').replace(/_/g, '/')
  const padded = normalized.padEnd(Math.ceil(normalized.length / 4) * 4, '=')
  return Buffer.from(padded, 'base64').toString('utf8')
}

function normalizeCloudbaseProfile(value: unknown): CloudbaseUserProfile | null {
  if (!isRecord(value))
    return null
  return {
    sub: stringProp(value, 'sub') || stringProp(value, 'uid') || stringProp(value, 'id'),
    uid: stringProp(value, 'uid'),
    id: stringProp(value, 'id'),
    name: stringProp(value, 'name'),
    nickname: stringProp(value, 'nickname'),
    picture: stringProp(value, 'picture'),
    avatar_url: stringProp(value, 'avatar_url'),
    username: stringProp(value, 'username'),
    preferred_username: stringProp(value, 'preferred_username'),
  }
}

function readJwtPayload(token: string): Record<string, unknown> | null {
  const payloadPart = token.split('.')[1]
  if (!payloadPart)
    return null
  try {
    const payload = JSON.parse(base64UrlDecode(payloadPart)) as unknown
    return isRecord(payload) ? payload : null
  }
  catch {
    return null
  }
}

function nestedRecords(...values: unknown[]): Record<string, unknown>[] {
  return values.filter(isRecord)
}

function booleanProp(value: Record<string, unknown>, key: string): boolean | undefined {
  const prop = value[key]
  return typeof prop === 'boolean' ? prop : undefined
}

function firstBoolean(records: Record<string, unknown>[], ...keys: string[]): boolean | undefined {
  for (const record of records) {
    for (const key of keys) {
      const value = booleanProp(record, key)
      if (value !== undefined)
        return value
    }
  }
}

export function hasVerifiedPhone(profile: Record<string, unknown>, claims: Record<string, unknown> | null): boolean {
  const records = nestedRecords(
    profile,
    claims,
    profile.user_metadata,
    profile.app_metadata,
    claims?.user_metadata,
    claims?.app_metadata,
  )
  const verified = firstBoolean(records, 'phoneVerified', 'phone_verified', 'phone_number_verified')
  if (verified !== undefined)
    return verified
  if (records.some((record) => {
    const phone = record.phone
    return isRecord(phone) && firstBoolean([phone], 'verified', 'is_verified') === true
  })) {
    return true
  }

  // CloudBase phone-number sessions currently expose the authenticated
  // provider and normalized number without a separate `phone_verified` claim.
  return records.some((record) => {
    const provider = (
      stringProp(record, 'provider_type')
      || stringProp(record, 'providerType')
      || ''
    ).toLowerCase()
    const phoneNumber = stringProp(record, 'phone_number') || stringProp(record, 'phoneNumber')
    return provider === 'phone_number' && Boolean(phoneNumber)
  })
}

function accountIsSuspended(profile: Record<string, unknown>, claims: Record<string, unknown> | null): boolean {
  const records = nestedRecords(profile, claims, profile.app_metadata, claims?.app_metadata)
  return records.some((record) => {
    const status = (
      stringProp(record, 'accountStatus')
      || stringProp(record, 'account_status')
      || stringProp(record, 'status')
      || ''
    ).toLowerCase()
    return firstBoolean([record], 'disabled', 'banned', 'suspended') === true
      || ['blocked', 'disabled', 'banned', 'suspended', 'deleted'].includes(status)
  })
}

function isAnonymousCloudbaseUser(profile: Record<string, unknown>, claims: Record<string, unknown> | null): boolean {
  const metadata = isRecord(profile.app_metadata)
    ? profile.app_metadata
    : isRecord(claims?.app_metadata)
      ? claims.app_metadata
      : {}
  const loginType = stringProp(profile, 'loginType') || stringProp(profile, 'login_type')
  return booleanProp(profile, 'is_anonymous') === true
    || booleanProp(profile, 'isAnonymous') === true
    || booleanProp(claims ?? {}, 'is_anonymous') === true
    || booleanProp(claims ?? {}, 'isAnonymous') === true
    || loginType?.toUpperCase() === 'ANONYMOUS'
    || stringProp(profile, 'scope') === 'anonymous'
    || stringProp(claims ?? {}, 'scope') === 'anonymous'
    || stringProp(metadata, 'provider') === 'anonymous'
}

function stringProp(value: Record<string, unknown>, key: string): string | undefined {
  const prop = value[key]
  return typeof prop === 'string' && prop ? prop : undefined
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null
}
