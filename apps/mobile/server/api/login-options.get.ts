import { setResponseHeader } from 'h3'

/** Anonymous read model: never return operator metadata. */
export default defineEventHandler((event) => {
  setResponseHeader(event, 'Cache-Control', 'no-store')
  const config = typeof useRuntimeConfig === 'function'
    ? (useRuntimeConfig(event) as Record<string, unknown>)
    : {}
  return {
    weChatLoginVisible: config.weChatLoginVisible === true,
  }
})
