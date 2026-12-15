import type { MaybeRefOrGetter } from 'vue'
import { computed, toValue } from 'vue'
import { getPublicCloudbaseStorageUrl } from '~/utils/cloudbase-storage-url'

/**
 * 返回头像的稳定公共 URL，拦截已下线的 CloudBase Storage URL。
 */
export function useAvatarUrl(source: MaybeRefOrGetter<string | null | undefined>) {
  const resolvedSrc = computed(() => {
    const currentSource = toValue(source)
    return currentSource ? getPublicCloudbaseStorageUrl(currentSource) : null
  })

  return {
    resolvedSrc,
  }
}
