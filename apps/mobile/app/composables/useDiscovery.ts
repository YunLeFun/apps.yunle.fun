import type { YlfAppInfo } from '@yunlefun/types'
import type { FeaturedAppRecord } from '~/types/homeScreen'
import { ALL_APPS, FEATURED_APP } from '~/constants/apps'

export interface DiscoveryFeaturedItem {
  appId: string
  title?: string
  subtitle?: string
  startsAt?: number
  expiresAt?: number
}

export interface DiscoveryWeeklyChartItem {
  appId: string
  rank: number
}

export interface DiscoverySnapshotResponse {
  schemaVersion: number
  generatedAt: number
  featured: DiscoveryFeaturedItem[]
  weeklyChart: {
    weekStart: number
    items: DiscoveryWeeklyChartItem[]
  } | null
}

let inflightDiscovery: Promise<DiscoverySnapshotResponse> | null = null

/**
 * 发现页数据 composable
 * 通过服务端投影 `/api/catalog/discovery` 获取推荐和周榜数据，支持 fallback 到静态数据
 */
export function useDiscovery() {
  const { $api } = useNuxtApp()
  const { getApp, ensureLoaded } = useAppCatalog()

  /** 今日推荐应用 */
  const featuredApp = useState<YlfAppInfo>('discovery:featured', () => FEATURED_APP)
  /** 今日推荐的 meta 信息 */
  const featuredMeta = useState<Partial<FeaturedAppRecord>>('discovery:featuredMeta', () => ({}))
  /** 本周热门列表 */
  const weeklyApps = useState<YlfAppInfo[]>('discovery:weekly', () => [])
  /** 加载状态 */
  const loading = useState('discovery:loading', () => false)
  /** 错误信息 */
  const error = useState<string | null>('discovery:error', () => null)

  /** 根据 appId（slug/id）解析完整应用信息（集合优先，内置兜底，由 catalog 内部保证） */
  function resolveApp(appId: string): YlfAppInfo | null {
    return getApp(appId) ?? null
  }

  function fetchDiscoverySnapshot(): Promise<DiscoverySnapshotResponse> {
    if (inflightDiscovery)
      return inflightDiscovery
    const run = $api<DiscoverySnapshotResponse>('/api/catalog/discovery')
      .finally(() => {
        if (inflightDiscovery === run)
          inflightDiscovery = null
      })
    inflightDiscovery = run
    return run
  }

  /** 加载今日推荐 */
  async function loadFeatured() {
    try {
      const discovery = await fetchDiscoverySnapshot()
      for (const item of discovery.featured || []) {
        const resolved = resolveApp(item.appId)
        if (!resolved)
          continue
        featuredMeta.value = {
          appId: item.appId,
          title: item.title,
          subtitle: item.subtitle,
          startDate: item.startsAt,
          endDate: item.expiresAt,
        }
        featuredApp.value = {
          ...resolved,
          name: item.title || resolved.name,
          subtitle: item.subtitle || resolved.subtitle,
        }
        return
      }
    }
    catch (e: any) {
      console.warn('[Discovery] loadFeatured failed, using fallback:', e?.error || e?.message || e)
    }
    featuredApp.value = FEATURED_APP
  }

  /** 加载本周热门 */
  async function loadWeeklyChart() {
    try {
      const discovery = await fetchDiscoverySnapshot()
      const items = [...(discovery.weeklyChart?.items ?? [])].sort((a, b) => a.rank - b.rank)
      if (items.length > 0) {
        const resolved = items.map(record => resolveApp(record.appId))
        weeklyApps.value = resolved.filter((a): a is YlfAppInfo => a !== null)
        return
      }
    }
    catch (e: any) {
      console.warn('[Discovery] loadWeeklyChart failed, using fallback:', e?.error || e?.message || e)
    }
    weeklyApps.value = ALL_APPS.slice(0, 5)
  }

  /** 加载所有发现页数据 */
  async function loadAll() {
    loading.value = true
    error.value = null
    try {
      // 确保应用目录已加载（集合优先，内置兜底），再解析 featured/weekly
      await ensureLoaded()
      await Promise.all([loadFeatured(), loadWeeklyChart()])
    }
    catch (e: any) {
      const msg = e?.error_description || e?.error || e?.message || '加载失败'
      error.value = msg
      if (!featuredApp.value || featuredApp.value === FEATURED_APP)
        featuredApp.value = FEATURED_APP
      if (!weeklyApps.value.length)
        weeklyApps.value = ALL_APPS.slice(0, 5)
    }
    finally {
      loading.value = false
    }
  }

  return {
    featuredApp,
    featuredMeta,
    weeklyApps,
    loading,
    error,
    loadFeatured,
    loadWeeklyChart,
    loadAll,
  }
}
