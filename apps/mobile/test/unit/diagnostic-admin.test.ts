import { describe, expect, it, vi } from 'vitest'
import {
  isDiagnosticAdminUid,
  parseDiagnosticAdminUids,
} from '../../server/utils/diagnostic-admin'
import {
  getActiveDiagnosticLogUpload,
  listActiveDiagnosticLogUploads,
} from '../../server/utils/diagnostic-log-admin-service'

const now = Date.UTC(2026, 6, 29, 8)
const target = {
  origin: 'https://api.yunle.fun',
  internalToken: 'internal-diagnostics-secret-token-123456',
}

function storedUpload(overrides: Record<string, unknown> = {}) {
  return {
    _id: 'upload-1',
    schemaVersion: 1,
    supportCode: 'ABCDEF123456',
    ownerUid: 'uid-1',
    issueDescription: 'cloud sync failed',
    startTime: now - 60_000,
    endTime: now,
    logCount: 1,
    sizeBytes: 120,
    logs: [{ level: 'error', message: 'failed', timestamp: now - 1000 }],
    client: {},
    status: 'new',
    createdAt: now,
    updatedAt: now,
    expiresAt: now + 1000,
    ...overrides,
  }
}

describe('diagnostic admin allowlist', () => {
  it('parses comma-separated UIDs without accepting partial matches', () => {
    expect([...parseDiagnosticAdminUids(' uid-1,uid-2, uid-1 ')])
      .toEqual(['uid-1', 'uid-2'])
    expect(isDiagnosticAdminUid('uid-1', 'uid-1,uid-2')).toBe(true)
    expect(isDiagnosticAdminUid('uid', 'uid-1,uid-2')).toBe(false)
  })

  it('denies access when the server allowlist is absent', () => {
    expect(isDiagnosticAdminUid('uid-1', undefined)).toBe(false)
    expect(isDiagnosticAdminUid('', 'uid-1')).toBe(false)
  })
})

describe('diagnostic admin data service', () => {
  it('queries main-api admin diagnostics list with bearer token', async () => {
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({
      items: [storedUpload()],
      queriedAt: now,
    }), { status: 200 })) as unknown as typeof globalThis.fetch

    const uploads = await listActiveDiagnosticLogUploads(target, {
      uid: 'uid-1',
      supportCode: '',
      limit: 20,
    }, fetchMock)

    expect(fetchMock).toHaveBeenCalledWith(
      'https://api.yunle.fun/v1/diagnostics/admin/logs?uid=uid-1&limit=20',
      expect.objectContaining({
        method: 'GET',
        headers: expect.objectContaining({
          authorization: `Bearer ${target.internalToken}`,
        }),
      }),
    )
    expect(uploads).toHaveLength(1)
    expect(uploads[0]._id).toBe('upload-1')
  })

  it('passes supportCode filter and loads full log detail or null on 404', async () => {
    const listFetch = vi.fn(async () => new Response(JSON.stringify({
      items: [],
      queriedAt: now,
    }), { status: 200 })) as unknown as typeof globalThis.fetch

    await expect(
      listActiveDiagnosticLogUploads(target, {
        uid: 'uid-1',
        supportCode: 'ABCDEF123456',
        limit: 10,
      }, listFetch),
    ).resolves.toEqual([])
    expect(listFetch).toHaveBeenCalledWith(
      'https://api.yunle.fun/v1/diagnostics/admin/logs?supportCode=ABCDEF123456&uid=uid-1&limit=10',
      expect.anything(),
    )

    const detailFetch = vi.fn(async (url: string) => (
      url.endsWith('/upload-1')
        ? new Response(JSON.stringify(storedUpload()), { status: 200 })
        : new Response(JSON.stringify({ error: 'not_found' }), { status: 404 })
    )) as unknown as typeof globalThis.fetch

    await expect(
      getActiveDiagnosticLogUpload(target, 'upload-1', detailFetch),
    ).resolves.toMatchObject({
      _id: 'upload-1',
      logs: [{ level: 'error', message: 'failed', timestamp: now - 1000 }],
    })
    await expect(
      getActiveDiagnosticLogUpload(target, 'expired-upload', detailFetch),
    ).resolves.toBeNull()
  })
})
