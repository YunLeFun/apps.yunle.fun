import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { useAppsAuthAcquisition } from '~/composables/auth/useAppsAcquisition'
import { useYunleAuthClient } from '~/composables/auth/useYunleAuthClient'

const { begin, record, resume, dispose } = vi.hoisted(() => ({
  begin: vi.fn(() => ({ id: 'attempt-1' })),
  record: vi.fn(async () => {}),
  resume: vi.fn(async () => {}),
  dispose: vi.fn(),
}))

vi.mock('~/composables/auth/useAppsAcquisition', () => ({
  useAppsAcquisitionStorage: () => ({
    beginAuthentication: begin,
    captureEntry: vi.fn(),
  }),
  useAppsAuthAcquisition: () => ({
    beginAuthentication: begin,
    bindOAuthState: vi.fn(),
    recordAfterAuthentication: record,
    resume,
    dispose,
  }),
}))

beforeAll(async () => {
  await useRouter().isReady()
  await import('~/pages/tabs/home.vue')
})

beforeEach(() => {
  vi.clearAllMocks()
  localStorage.clear()
  sessionStorage.clear()
  const nuxtApp = useNuxtApp() as unknown as Record<string, unknown>
  nuxtApp._yunleOidcSession = undefined
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('apps OIDC authentication acquisition hooks', () => {
  it('freezes acquisition attempt with the OIDC state before redirecting to auth.yunle.fun', async () => {
    const assign = vi.spyOn(window.location, 'assign').mockImplementation(() => {})
    const client = useYunleAuthClient()

    await client.startLogin({ redirect: '/tabs/me' })

    expect(assign).toHaveBeenCalledOnce()
    const authorizeUrl = new URL(assign.mock.calls[0]![0]!)
    const state = authorizeUrl.searchParams.get('state')!
    expect(begin).toHaveBeenCalledExactlyOnceWith('unknown', state)
    expect(begin.mock.invocationCallOrder[0]).toBeLessThan(assign.mock.invocationCallOrder[0]!)
  })

  it('records acquisition after OIDC callback authentication completes', async () => {
    const core = useCloudbaseAuthCore()
    const { recordAfterAuthentication } = useAppsAuthAcquisition(core)
    await recordAfterAuthentication('web-state-123')
    expect(record).toHaveBeenCalledExactlyOnceWith('web-state-123')
  })
})
