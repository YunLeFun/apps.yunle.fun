import type { AccountSnapshot } from '@yunlefun/types'
import { mockNuxtImport } from '@nuxt/test-utils/runtime'
import { beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'

const ACCOUNT_CACHE_KEY = 'ylf_coin_account'

const getSession = vi.fn()
let mockUser: { id?: string, nickname: string }

mockNuxtImport('useYunleAuthClient', () => () => ({
  getSession,
}))

mockNuxtImport('useUserStore', () => () => ({
  get isLoggedIn() {
    return !!mockUser.id
  },
  get userInfo() {
    return mockUser
  },
}))

beforeAll(async () => {
  await useRouter().isReady()
  await import('~/pages/tabs/home.vue')
})

function makeSnapshot(coin: number): AccountSnapshot {
  return {
    coin,
    membership: { isActive: false, level: null, expireAt: null },
  }
}

beforeEach(() => {
  vi.clearAllMocks()
  localStorage.clear()
  mockUser = { id: 'user-1', nickname: 'tester' }
  getSession.mockResolvedValue({
    data: { session: { access_token: 'mobile-jwt', user: { id: 'user-1' } } },
    error: null,
  })
  ;(useRuntimeConfig().public as Record<string, unknown>).financeOrigin = 'https://api.yunle.fun'
  clearNuxtState('coin_account')
})

describe('useCoin 账户快照本地缓存与广州 HTTP', () => {
  it('无缓存时初始为 null（展示骨架而非 0）', () => {
    const { account, balance } = useCoin()
    expect(account.value).toBeNull()
    expect(balance.value).toBe(0)
  })

  it('命中同用户缓存：启动即展示上次余额', () => {
    localStorage.setItem(
      ACCOUNT_CACHE_KEY,
      JSON.stringify({ userId: 'user-1', account: makeSnapshot(1000) }),
    )

    const { account, balance } = useCoin()
    expect(account.value).not.toBeNull()
    expect(balance.value).toBe(1000)
  })

  it('缓存属于其他用户时不命中', () => {
    localStorage.setItem(
      ACCOUNT_CACHE_KEY,
      JSON.stringify({ userId: 'user-2', account: makeSnapshot(1000) }),
    )

    const { account } = useCoin()
    expect(account.value).toBeNull()
  })

  it('缓存数据损坏时安全降级为 null', () => {
    localStorage.setItem(ACCOUNT_CACHE_KEY, '{not-json')

    const { account } = useCoin()
    expect(account.value).toBeNull()
  })

  it('refresh 成功后回写缓存', async () => {
    const rawSpy = vi.spyOn($fetch, 'raw').mockResolvedValue({ ok: true, _data: makeSnapshot(800) } as never)
    try {
      const { refresh, balance } = useCoin()
      await refresh()

      expect(balance.value).toBe(800)
      const cached = JSON.parse(localStorage.getItem(ACCOUNT_CACHE_KEY)!)
      expect(cached).toEqual({ userId: 'user-1', account: makeSnapshot(800) })
    }
    finally {
      rawSpy.mockRestore()
    }
  })

  it('deduct 扣减后同步缓存余额', async () => {
    localStorage.setItem(
      ACCOUNT_CACHE_KEY,
      JSON.stringify({ userId: 'user-1', account: makeSnapshot(1000) }),
    )
    const rawSpy = vi.spyOn($fetch, 'raw').mockResolvedValue({ ok: true, _data: { balance: 900, deduped: false } } as never)
    try {
      const { deduct } = useCoin()
      await deduct({ appId: 'demo', amount: 100 })

      const cached = JSON.parse(localStorage.getItem(ACCOUNT_CACHE_KEY)!)
      expect(cached.account.coin).toBe(900)
    }
    finally {
      rawSpy.mockRestore()
    }
  })

  it('未登录时 refresh 不发起请求且账户为空', async () => {
    mockUser = { nickname: '' }
    const rawSpy = vi.spyOn($fetch, 'raw')
    try {
      const { refresh, account } = useCoin()
      await refresh()

      expect(rawSpy).not.toHaveBeenCalled()
      expect(account.value).toBeNull()
    }
    finally {
      rawSpy.mockRestore()
    }
  })

  it('routes refresh, deduct, reconcileOrders, and listTransactions to Guangzhou HTTP with OIDC Bearer token', async () => {
    const rawFetch = vi.fn()
      .mockResolvedValueOnce({ ok: true, _data: makeSnapshot(500) })
      .mockResolvedValueOnce({ ok: true, _data: { balance: 450, deduped: false } })
      .mockResolvedValueOnce({ ok: true, _data: { reconciled: 1, paid: 1 } })
      .mockResolvedValueOnce({ ok: true, _data: { items: [], nextSkip: null } })
    const rawSpy = vi.spyOn($fetch, 'raw').mockImplementation(rawFetch as never)
    try {
      const { refresh, deduct, reconcileOrders, listTransactions, balance } = useCoin()
      await refresh()
      expect(balance.value).toBe(500)
      await deduct({ appId: 'demo', amount: 50, bizId: 'b1' })
      expect(balance.value).toBe(450)
      await expect(reconcileOrders()).resolves.toEqual({ reconciled: 1, paid: 1 })
      await expect(listTransactions()).resolves.toEqual({ items: [], nextSkip: null })
      expect(rawFetch.mock.calls.map(([url, init]) => [url, init.method, init.headers.authorization, init.body?.appId ?? init.body])).toEqual([
        ['https://api.yunle.fun/v1/account/me', 'GET', 'Bearer mobile-jwt', undefined],
        ['https://api.yunle.fun/v1/billing/coins/deductions', 'POST', 'Bearer mobile-jwt', 'demo'],
        ['https://api.yunle.fun/v1/payments/wechat/orders/reconcile', 'POST', 'Bearer mobile-jwt', {}],
        ['https://api.yunle.fun/v1/billing/transactions?skip=0&limit=20', 'GET', 'Bearer mobile-jwt', undefined],
      ])
    }
    finally {
      rawSpy.mockRestore()
    }
  })
})
