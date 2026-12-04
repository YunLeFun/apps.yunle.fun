import type { AccountSnapshot, CoinTransaction } from '@yunlefun/types'
import consola from 'consola'
import { DEFAULT_CLOUDBASE_ENV_ID } from '~/constants/cloudbase'

const DEFAULT_FINANCE_ORIGIN = 'https://api.yunle.fun'
const DISABLED_FINANCE_ORIGINS = new Set(['sdk', 'disabled', 'off', 'false'])

function isAnonymousMobileSession(session: unknown): boolean {
  if (!session || typeof session !== 'object')
    return true
  const user = (session as { user?: unknown }).user
  if (!user || typeof user !== 'object')
    return false
  const u = user as { is_anonymous?: unknown, isAnonymous?: unknown, user_metadata?: { is_anonymous?: unknown, isAnonymous?: unknown } }
  return u.is_anonymous === true
    || u.isAnonymous === true
    || u.user_metadata?.is_anonymous === true
    || u.user_metadata?.isAnonymous === true
}

function resolveMobileFinanceOrigin(): string {
  try {
    const pub = useRuntimeConfig()?.public as { financeOrigin?: unknown, tcbEnvId?: unknown } | undefined
    const raw = typeof pub?.financeOrigin === 'string' ? pub.financeOrigin.trim().replace(/\/+$/, '') : ''
    if (raw)
      return DISABLED_FINANCE_ORIGINS.has(raw.toLowerCase()) ? '' : raw
    return pub?.tcbEnvId === DEFAULT_CLOUDBASE_ENV_ID ? DEFAULT_FINANCE_ORIGIN : ''
  }
  catch {
    return ''
  }
}

/** 账户快照本地缓存：启动时先展示上次余额，避免「0 → 真实值」闪烁 */
const ACCOUNT_CACHE_KEY = 'ylf_coin_account'

interface AccountCache {
  userId: string
  account: AccountSnapshot
}

function readAccountCache(userId: string | undefined): AccountSnapshot | null {
  if (!import.meta.client || !userId)
    return null
  try {
    const raw = localStorage.getItem(ACCOUNT_CACHE_KEY)
    if (!raw)
      return null
    const cache = JSON.parse(raw) as AccountCache
    // 缓存随用户绑定，避免切换账号后展示上一账号的余额
    return cache.userId === userId ? cache.account : null
  }
  catch {
    return null
  }
}

function writeAccountCache(userId: string | undefined, account: AccountSnapshot | null) {
  if (!import.meta.client)
    return
  try {
    if (userId && account)
      localStorage.setItem(ACCOUNT_CACHE_KEY, JSON.stringify({ userId, account } satisfies AccountCache))
    else
      localStorage.removeItem(ACCOUNT_CACHE_KEY)
  }
  catch {}
}

/**
 * 平台账户 composable（云币余额 + 会员状态 + 流水）。
 *
 * - 对接 www.yunle.fun 已部署的 `account-api` 云函数（共用同一 CloudBase 环境）
 * - 全局共享：通过 useState 在多个组件间复用同一份账户快照
 * - 与登录态联动：用户变化时自动刷新 / 清空
 * - 本地缓存兜底：快照按用户写入 localStorage，下次启动先展示再后台刷新
 *
 * 充值 / 开通会员的下单流程仍在 www 完成，App 端只读账户 + 按次扣费。
 */
export function useCoin() {
  const { app, auth } = useCloudbase()
  const userStore = useUserStore()

  async function callFinance<T>(fnName: 'account-api' | 'wxpay-order', data: Record<string, unknown>): Promise<T> {
    const origin = resolveMobileFinanceOrigin()
    if (!origin || typeof auth?.getSession !== 'function') {
      if (!app)
        throw new Error('账户服务暂不可用')
      const res = await app.callFunction({ name: fnName, data })
      return res.result as T
    }
    const credentials = await auth.getSession()
    const session = credentials?.data?.session as { access_token?: unknown, user?: unknown } | undefined
    const token = session && !isAnonymousMobileSession(session) && typeof session.access_token === 'string'
      ? session.access_token.trim()
      : ''
    if (!token)
      throw new Error('请先登录')
    const response = await ($fetch.raw as unknown as (url: string, init: Record<string, unknown>) => Promise<{ ok: boolean, _data?: unknown }>)(`${origin}/${fnName}`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'authorization': `Bearer ${token}`,
      },
      body: data,
      ignoreResponseError: true,
      timeout: 15_000,
      retry: 0,
    })
    if (!response.ok) {
      const errBody = response._data && typeof response._data === 'object' ? response._data as { error?: unknown } : null
      throw new Error(typeof errBody?.error === 'string' && errBody.error ? errBody.error : '请求失败')
    }
    return response._data as T
  }

  const account = useState<AccountSnapshot | null>('coin_account', () => readAccountCache(userStore.userInfo?.id))
  const loading = ref(false)
  const error = ref<string | null>(null)

  const balance = computed(() => account.value?.coin ?? 0)
  const membership = computed(() => account.value?.membership ?? null)
  const isMember = computed(() => !!account.value?.membership.isActive)

  /** 拉取账户全貌（余额 + 会员） */
  async function refresh(): Promise<AccountSnapshot | null> {
    if (!userStore.isLoggedIn || !app) {
      account.value = null
      return null
    }
    loading.value = true
    error.value = null
    try {
      account.value = await callFinance<AccountSnapshot>('account-api', { action: 'getAccount' })
      writeAccountCache(userStore.userInfo?.id, account.value)
      return account.value
    }
    catch (err) {
      error.value = err instanceof Error ? err.message : '获取账户失败'
      consola.warn('[useCoin] refresh failed:', err)
      return account.value
    }
    finally {
      loading.value = false
    }
  }

  /**
   * 扣减云币（供各子应用按次消费调用）。
   *
   * params：appId 业务应用标识、amount 扣减云币数（正整数）、
   * bizId 业务幂等键（同一 bizId 只扣一次）、meta 业务自定义信息。
   */
  async function deduct(params: {
    appId: string
    amount: number
    bizId?: string
    meta?: Record<string, unknown>
  }): Promise<{ balance: number, deduped: boolean }> {
    if (!app)
      throw new Error('账户服务暂不可用')
    const result = await callFinance<{ balance: number, deduped: boolean }>('account-api', { action: 'deductCoin', ...params })
    // 同步本地余额
    if (account.value) {
      account.value = { ...account.value, coin: result.balance }
      writeAccountCache(userStore.userInfo?.id, account.value)
    }
    return result
  }

  /**
   * 兜底对账：让服务端把当前用户卡在 pending 的订单逐一向微信核对并补发权益。
   *
   * 用于「支付成功但前端轮询窗口已关闭 / 异步回调漏达」的自愈：进入钱包页或
   * 从 www 支付页返回 App 时调用一次，把漏发的云币 / 会员补回来。
   */
  async function reconcileOrders(): Promise<{ reconciled: number, paid: number }> {
    if (!userStore.isLoggedIn || !app)
      return { reconciled: 0, paid: 0 }
    try {
      return await callFinance<{ reconciled: number, paid: number }>('wxpay-order', { action: 'reconcileOrders' })
    }
    catch (err) {
      consola.warn('[useCoin] reconcile failed:', err)
      return { reconciled: 0, paid: 0 }
    }
  }

  /** 云币流水分页（按时间倒序） */
  async function listTransactions(params: { skip?: number, limit?: number } = {}): Promise<{
    items: CoinTransaction[]
    nextSkip: number | null
  }> {
    if (!app)
      return { items: [], nextSkip: null }
    return await callFinance<{ items: CoinTransaction[], nextSkip: number | null }>('account-api', {
      action: 'listTransactions',
      skip: params.skip ?? 0,
      limit: params.limit ?? 20,
    })
  }

  // 用户变化时自动刷新
  watch(
    () => userStore.userInfo?.id,
    (newId, oldId) => {
      if (newId !== oldId) {
        if (newId) {
          // 先丢弃上一账号的余额（尝试命中新账号缓存），再后台刷新
          account.value = readAccountCache(newId)
          refresh()
        }
        else {
          account.value = null
          writeAccountCache(undefined, null)
        }
      }
    },
    { immediate: false },
  )

  return {
    account: readonly(account),
    balance,
    membership,
    isMember,
    loading: readonly(loading),
    error: readonly(error),
    refresh,
    deduct,
    reconcileOrders,
    listTransactions,
  }
}
