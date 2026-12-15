import { describe, expect, it } from 'vitest'
import { getPublicCloudbaseStorageUrl } from '../../app/utils/cloudbase-storage-url'

describe('public media URL guard', () => {
  it('allows official assets CDN, relative paths, and third-party HTTPS URLs', () => {
    expect(getPublicCloudbaseStorageUrl('https://assets.yunle.fun/avatars/user.webp')).toBe(
      'https://assets.yunle.fun/avatars/user.webp',
    )
    expect(getPublicCloudbaseStorageUrl('/app-icons/cms.png')).toBe('/app-icons/cms.png')
    expect(getPublicCloudbaseStorageUrl('https://avatars.githubusercontent.com/u/1?size=200')).toBe(
      'https://avatars.githubusercontent.com/u/1?size=200',
    )
  })

  it('rejects decommissioned cloud:// and .tcb.qcloud.* URLs so callers fall back cleanly', () => {
    expect(getPublicCloudbaseStorageUrl('cloud://env.bucket/avatars/user.jpg')).toBeNull()
    expect(getPublicCloudbaseStorageUrl('https://bucket-env.tcb.qcloud.la/avatars/user.jpg')).toBeNull()
    expect(getPublicCloudbaseStorageUrl('https://bucket-env.tcb.qcloud.cn/app-icons/icon.png')).toBeNull()
  })

  it('returns null for empty inputs and preserves arbitrary non-URL fallback tokens', () => {
    expect(getPublicCloudbaseStorageUrl('')).toBeNull()
    expect(getPublicCloudbaseStorageUrl('not-a-url')).toBe('not-a-url')
  })
})
