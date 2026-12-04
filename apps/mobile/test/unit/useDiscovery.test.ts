import type { YlfAppInfo } from '@yunlefun/types'
import { beforeEach, describe, expect, it, vi } from 'vitest'

const { mockAllApps, mockFeaturedApp } = vi.hoisted(() => {
  function make(slug: string) {
    return {
      id: slug,
      slug,
      name: `App ${slug}`,
      emoji: '📱',
      themeColor: '#000000',
      websiteUrl: `https://example.com/${slug}`,
      category: '整活',
    }
  }
  return {
    mockFeaturedApp: {
      id: 'valaxy',
      slug: 'valaxy',
      name: 'Valaxy',
      emoji: '🌌',
      themeColor: '#0078e7',
      websiteUrl: 'https://valaxy.yyj.moe',
      category: '应用',
      subtitle: '编辑精选',
      tagline: '新一代静态博客框架',
    },
    mockAllApps: ['a1', 'a2', 'a3', 'a4', 'a5', 'a6'].map(make),
  }
})

vi.mock('~/constants/apps', () => ({
  ALL_APPS: mockAllApps,
  FEATURED_APP: mockFeaturedApp,
}))

function makeApp(slug: string, overrides: Partial<YlfAppInfo> = {}): YlfAppInfo {
  return {
    id: slug,
    slug,
    name: `App ${slug}`,
    emoji: '📱',
    themeColor: '#000000',
    websiteUrl: `https://example.com/${slug}`,
    category: '整活',
    ...overrides,
  }
}

const api = vi.fn()
vi.stubGlobal('useNuxtApp', () => ({ $api: api }))
vi.stubGlobal('useState', (_key: string, init: () => any) => ref(init()))

interface CatalogStub {
  getApp: ReturnType<typeof vi.fn>
  ensureLoaded: ReturnType<typeof vi.fn>
}

let catalogApps: YlfAppInfo[]
let catalogStub: CatalogStub

vi.stubGlobal('useAppCatalog', () => catalogStub)

describe('useDiscovery', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    catalogApps = [
      makeApp('valaxy', { name: 'Valaxy', themeColor: '#0078e7', subtitle: '编辑精选', tagline: '新一代静态博客框架' }),
      makeApp('air-conditioner', { name: '云空调' }),
    ]
    catalogStub = {
      getApp: vi.fn((idOrSlug: string) =>
        catalogApps.find(a => a.slug === idOrSlug || a.id === idOrSlug)),
      ensureLoaded: vi.fn().mockResolvedValue(undefined),
    }
  })

  async function loadDiscovery() {
    const { useDiscovery } = await import('../../app/composables/useDiscovery')
    return useDiscovery()
  }

  describe('loadFeatured', () => {
    it('从 /api/catalog/discovery 加载今日推荐并通过 catalog.getApp 解析', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [{
          appId: 'valaxy',
          title: '推荐标题',
          subtitle: '今日精选',
          startsAt: Date.now() - 1000,
          expiresAt: Date.now() + 86400_000,
        }],
        weeklyChart: null,
      })

      const { loadFeatured, featuredApp, featuredMeta } = await loadDiscovery()
      await loadFeatured()

      expect(api).toHaveBeenCalledExactlyOnceWith('/api/catalog/discovery')
      expect(catalogStub.getApp).toHaveBeenCalledWith('valaxy')
      expect(featuredMeta.value).toMatchObject({
        appId: 'valaxy',
        title: '推荐标题',
        subtitle: '今日精选',
      })
      expect(featuredApp.value.name).toBe('推荐标题')
      expect(featuredApp.value.subtitle).toBe('今日精选')
      expect(featuredApp.value.slug).toBe('valaxy')
    })

    it('推荐记录未填写覆盖字段时保留目录应用原值', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [{ appId: 'valaxy' }],
        weeklyChart: null,
      })

      const { loadFeatured, featuredApp } = await loadDiscovery()
      await loadFeatured()

      expect(featuredApp.value.name).toBe('Valaxy')
      expect(featuredApp.value.themeColor).toBe('#0078e7')
    })

    it('discovery 无推荐数据时回退到静态 FEATURED_APP', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [],
        weeklyChart: null,
      })

      const { loadFeatured, featuredApp } = await loadDiscovery()
      await loadFeatured()

      expect(featuredApp.value).toEqual(mockFeaturedApp)
    })

    it('catalog.getApp 解析失败时回退到 FEATURED_APP', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [{ appId: 'nonexistent' }],
        weeklyChart: null,
      })

      const { loadFeatured, featuredApp } = await loadDiscovery()
      await loadFeatured()

      expect(catalogStub.getApp).toHaveBeenCalledWith('nonexistent')
      expect(featuredApp.value).toEqual(mockFeaturedApp)
    })

    it('请求失败时静默回退到 FEATURED_APP', async () => {
      const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {})
      api.mockRejectedValue(new Error('network down'))

      const { loadFeatured, featuredApp } = await loadDiscovery()
      await loadFeatured()

      expect(featuredApp.value).toEqual(mockFeaturedApp)
      warnSpy.mockRestore()
    })
  })

  describe('loadWeeklyChart', () => {
    it('从 /api/catalog/discovery 加载周榜并按 rank 排序通过 catalog 解析', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [],
        weeklyChart: {
          weekStart: 1000,
          items: [
            { appId: 'valaxy', rank: 2 },
            { appId: 'air-conditioner', rank: 1 },
          ],
        },
      })

      const { loadWeeklyChart, weeklyApps } = await loadDiscovery()
      await loadWeeklyChart()

      expect(api).toHaveBeenCalledExactlyOnceWith('/api/catalog/discovery')
      expect(weeklyApps.value).toHaveLength(2)
      expect(weeklyApps.value.map(a => a.id)).toEqual(['air-conditioner', 'valaxy'])
    })

    it('过滤掉目录中无法解析的应用', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [],
        weeklyChart: {
          weekStart: 1000,
          items: [
            { appId: 'air-conditioner', rank: 1 },
            { appId: 'nonexistent-app', rank: 2 },
          ],
        },
      })

      const { loadWeeklyChart, weeklyApps } = await loadDiscovery()
      await loadWeeklyChart()

      expect(weeklyApps.value).toHaveLength(1)
      expect(weeklyApps.value[0]!.id).toBe('air-conditioner')
    })

    it('discovery 无周榜数据时回退到静态 ALL_APPS 前 5 个', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [],
        weeklyChart: null,
      })

      const { loadWeeklyChart, weeklyApps } = await loadDiscovery()
      await loadWeeklyChart()

      expect(weeklyApps.value).toEqual(mockAllApps.slice(0, 5))
    })

    it('请求失败时静默回退到 ALL_APPS 前 5 个', async () => {
      const warnSpy = vi.spyOn(console, 'warn').mockImplementation(() => {})
      api.mockRejectedValue(new Error('network down'))

      const { loadWeeklyChart, weeklyApps } = await loadDiscovery()
      await loadWeeklyChart()

      expect(weeklyApps.value).toEqual(mockAllApps.slice(0, 5))
      warnSpy.mockRestore()
    })
  })

  describe('loadAll', () => {
    it('先 ensureLoaded 应用目录，且复用单次 /api/catalog/discovery 请求', async () => {
      api.mockResolvedValue({
        schemaVersion: 1,
        generatedAt: Date.now(),
        featured: [],
        weeklyChart: null,
      })

      const { loadAll, loading, error } = await loadDiscovery()

      expect(loading.value).toBe(false)
      await loadAll()

      expect(catalogStub.ensureLoaded).toHaveBeenCalledTimes(1)
      expect(api).toHaveBeenCalledTimes(1)
      expect(catalogStub.ensureLoaded.mock.invocationCallOrder[0])
        .toBeLessThan(api.mock.invocationCallOrder[0]!)
      expect(loading.value).toBe(false)
      expect(error.value).toBeNull()
    })

    it('ensureLoaded 抛错时记录 error 并保证 fallback 数据', async () => {
      catalogStub.ensureLoaded.mockRejectedValue(new Error('boom'))

      const { loadAll, loading, error, featuredApp, weeklyApps } = await loadDiscovery()
      await loadAll()

      expect(error.value).toBe('boom')
      expect(featuredApp.value).toEqual(mockFeaturedApp)
      expect(weeklyApps.value).toEqual(mockAllApps.slice(0, 5))
      expect(loading.value).toBe(false)
    })
  })
})
