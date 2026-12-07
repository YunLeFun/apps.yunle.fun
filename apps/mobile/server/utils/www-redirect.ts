const SAFE_SEGMENT_PATTERN = /^[\w.-]+$/
const WWW_ORIGIN = 'https://www.yunle.fun'

function decodeSegment(raw: string): string | null {
  try {
    const decoded = decodeURIComponent(raw).trim()
    if (!decoded || decoded === '.' || decoded === '..' || !SAFE_SEGMENT_PATTERN.test(decoded))
      return null
    return decoded
  }
  catch {
    return null
  }
}

export function sanitizeRedirectQuery(search: string | undefined): string {
  if (!search)
    return ''
  const raw = search.startsWith('?') ? search.slice(1) : search
  if (!raw)
    return ''
  const params = new URLSearchParams(raw)
  const serialized = params.toString()
  return serialized ? `?${serialized}` : ''
}

export function buildWwwAppRedirectUrl(rawSlug: string, search?: string): string {
  const slug = decodeSegment(rawSlug)
  if (!slug)
    return `${WWW_ORIGIN}/explore`
  return `${WWW_ORIGIN}/apps/${encodeURIComponent(slug)}${sanitizeRedirectQuery(search)}`
}

export function buildWwwDeveloperRedirectUrl(rawLogin: string, search?: string): string {
  const login = decodeSegment(rawLogin)
  if (!login)
    return `${WWW_ORIGIN}/explore`
  return `${WWW_ORIGIN}/u/${encodeURIComponent(login)}${sanitizeRedirectQuery(search)}`
}
