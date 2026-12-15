const REJECTED_CLOUDBASE_HOST_SUFFIXES = [
  '.tcb.qcloud.la',
  '.tcb.qcloud.cn',
]

function isRejectedCloudbaseStorageUrl(source: string): boolean {
  if (source.startsWith('cloud://'))
    return true
  try {
    const url = new URL(source)
    return REJECTED_CLOUDBASE_HOST_SUFFIXES.some(suffix => url.hostname.endsWith(suffix))
  }
  catch {
    return false
  }
}

/**
 * 过滤并规范化应用图标 / 用户头像等公开媒体 URL。
 * 已下线 CloudBase Storage：`cloud://` 与 `.tcb.qcloud.la` / `.tcb.qcloud.cn` 地址一律返回 `null`，
 * 由调用方安全回退至本地首字母/Emoji；正式 CDN（`assets.yunle.fun`）、相对路径与第三方 HTTPS 原样返回。
 */
export function getPublicCloudbaseStorageUrl(source: string): string | null {
  if (!source || isRejectedCloudbaseStorageUrl(source))
    return null
  return source
}
