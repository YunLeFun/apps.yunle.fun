export interface Application {
  _id: string
  name: string
  marketShortName?: string
  websiteUrl?: string
  description?: string
  category?: string
  developerName?: string
  accessMode: string
  isUnavailable?: boolean
  requiresMembership?: boolean
  coinCost?: number
  isPublic: boolean
  isOfficial: boolean
  publicationStatus: string
  status: string
  audience: string
}

interface Feed { items: Application[] }

export function catalog(payload: string): Application[] {
  const feed = JSON.parse(payload) as Feed
  if (!Array.isArray(feed.items) || feed.items.length > 1000) throw new Error('invalid catalog')
  const ids = new Set<string>()
  return feed.items.filter((app: Application) => {
    if (!app || typeof app._id !== 'string' || !/^[a-zA-Z0-9_-]{1,128}$/.test(app._id) ||
      typeof app.name !== 'string' || !app.name.trim() || ids.has(app._id) || app.isPublic !== true ||
      app.audience !== 'public' || app.status !== 'approved' || app.publicationStatus !== 'published') return false
    ids.add(app._id)
    return true
  })
}

// Permit only known guest pages. Never infer trust from a catalog-provided host.
export function guestUrl(app: Application): string {
  if (app.isOfficial !== true || app.accessMode !== 'public' || app.isUnavailable ||
    app.requiresMembership || (app.coinCost !== undefined && app.coinCost !== 0) ||
    app.isPublic !== true || app.status !== 'approved' || app.publicationStatus !== 'published' ||
    app.audience !== 'public') return ''
  if (app.marketShortName === 'cook' && app.websiteUrl === 'https://cook.yunle.fun/home') return app.websiteUrl
  if (app.marketShortName === 'ai-sfc' && app.websiteUrl === 'https://ai-sfc.yunle.fun/') return app.websiteUrl
  return ''
}

export function permittedNavigation(start: string, next: string): boolean {
  if (!start) return false
  const origin = start.substring(0, start.indexOf('/', 8) + 1)
  return origin.length > 0 && next.startsWith(origin) && !/[\\\s]/.test(next)
}

export class GuestBridge {
  platform(): string { return 'yunlefun-harmony-guest' }
}
