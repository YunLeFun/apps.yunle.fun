/**
 * CloudBase SDK 初始化 composable（仅保留用于 useAgentChat.ts 的 app.ai() 调用）
 */
import cloudbase from '@cloudbase/js-sdk'

type TcbApp = ReturnType<typeof cloudbase.init>

export function useCloudbase() {
  const nuxtApp = useNuxtApp()
  const config = useRuntimeConfig()

  if (import.meta.server) {
    return { app: null as unknown as TcbApp }
  }

  const cachedApp = nuxtApp._cloudbaseApp as TcbApp | undefined
  if (cachedApp) {
    return { app: cachedApp }
  }

  const app: TcbApp = cloudbase.init({
    env: config.public.tcbEnvId as string,
    region: config.public.cloudbaseRegion as string || undefined,
    accessKey: config.public.cloudbaseAccessKey as string || undefined,
  })

  nuxtApp._cloudbaseApp = app

  return { app }
}

export type { TcbApp }
