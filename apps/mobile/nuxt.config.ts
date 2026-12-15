import { createRequire } from 'node:module'
import process from 'node:process'
import { defineNuxtConfig } from 'nuxt/config'

const appDescription = '让世界有趣多彩'

const configRequire = createRequire(import.meta.url)
const firstPartySubmitterUids = process.env.NUXT_APP_FIRST_PARTY_SUBMITTER_UIDS
  || '1978032370372050944'

export default defineNuxtConfig({
  ssr: false,
  srcDir: 'app',

  typescript: {
    tsConfig: {
      compilerOptions: {
        paths: {
          // Keep schema augmentations on this app's Nuxt instance in the workspace.
          'nuxt/schema': [configRequire.resolve('nuxt/schema')],
        },
      },
    },
  },

  devServer: {
    port: 8001,
  },

  modules: ['@nuxt/eslint', 'nuxt-auth-utils'],

  // Only server-side API handlers still use sessions.
  auth: { loadStrategy: 'none' },

  future: {
    compatibilityVersion: 4,
  },

  compatibilityDate: '2025-10-20',

  nitro: {
    esbuild: {
      options: {
        target: 'esnext',
      },
    },
    prerender: {
      crawlLinks: false,
      routes: ['/', '/mobile/wx/login/confirm'],
    },
  },

  app: {
    head: {
      link: [
        // { rel: 'icon', href: '/favicon.ico', sizes: 'any' },
        { rel: 'icon', type: 'image/svg+xml', href: '/ylf.svg' },
        { rel: 'apple-touch-icon', href: '/apple-touch-icon.png' },
      ],
      meta: [
        { name: 'viewport', content: 'viewport-fit=cover, width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no' },
        { name: 'description', content: appDescription },
        { name: 'color-scheme', content: 'light dark' },
        { name: 'format-detection', content: 'telephone: no' },
        { name: 'apple-mobile-web-app-status-bar-style', content: 'black-translucent' },
        // Open Graph（微信内分享卡片 / 通用爬虫）
        { property: 'og:type', content: 'website' },
        { property: 'og:site_name', content: '云乐坊' },
        { property: 'og:title', content: '云乐坊 · 云应用聚合平台' },
        { property: 'og:description', content: appDescription },
        { property: 'og:image', content: 'https://www.yunle.fun/og-image.png' },
        { property: 'og:url', content: 'https://www.yunle.fun' },
        { property: 'og:locale', content: 'zh_CN' },
        // Twitter / X Card
        { name: 'twitter:card', content: 'summary_large_image' },
        { name: 'twitter:title', content: '云乐坊 · 云应用聚合平台' },
        { name: 'twitter:description', content: appDescription },
        { name: 'twitter:image', content: 'https://www.yunle.fun/og-image.png' },
        { name: 'twitter:site', content: '@yunlefun' },
        // 浏览器顶栏主题色
        { name: 'theme-color', content: '#007AFF', media: '(prefers-color-scheme: light)' },
        { name: 'theme-color', content: '#0A84FF', media: '(prefers-color-scheme: dark)' },
      ],
    },
  },

  devtools: { enabled: false },

  eslint: {
    config: {
      standalone: false,
    },
  },

  runtimeConfig: {
    tencentApiSecretId: '',
    tencentApiSecretKey: '',
    authUserinfoUrl: process.env.NUXT_AUTH_USERINFO_URL || process.env.AUTH_USERINFO_URL || 'https://auth.yunle.fun/api/auth/oauth2/userinfo',
    weChatLoginVisible: process.env.NUXT_WECHAT_LOGIN_VISIBLE === 'true',
    // 第一阶段仅向内部第一方维护者开放；动态集合 app_submitters 优先，此处为迁移/故障兜底。
    appFirstPartySubmitterUids: firstPartySubmitterUids,
    // 诊断日志管理 API 独立白名单；默认沿用第一方维护者，可用逗号分隔多个 UID。
    diagnosticAdminUids: process.env.NUXT_DIAGNOSTIC_ADMIN_UIDS || firstPartySubmitterUids,
    // Private Apps-to-account-api acquisition credential; never expose it in public runtime config.
    appsAcquisitionInternalToken: process.env.NUXT_APPS_ACQUISITION_INTERNAL_TOKEN || process.env.APPS_ACQUISITION_INTERNAL_TOKEN || '',
    accountApiOrigin: process.env.NUXT_ACCOUNT_API_ORIGIN || '',
    accountApiInternalToken: process.env.NUXT_ACCOUNT_API_INTERNAL_TOKEN || process.env.ACCOUNT_API_INTERNAL_TOKEN || '',
    // 第三方模型与接口预留，但产品入口默认关闭并展示「敬请期待」。
    appThirdPartySubmissionsEnabled: process.env.NUXT_APP_THIRD_PARTY_SUBMISSIONS_ENABLED === 'true',
    // 原生 AI 助手入口灰度：off | members | signedIn | everyone，按账号稳定分桶放量；/api/features 公开下发。
    assistantAudience: process.env.NUXT_ASSISTANT_AUDIENCE || 'members',
    assistantRolloutPercent: process.env.NUXT_ASSISTANT_ROLLOUT_PERCENT || '100',
    tmsRegion: 'ap-guangzhou',
    tmsBizType: '',
    webBuildEnabled: false,
    webBuildCollaborationEnabled: false,
    webBuildCollaborationTestEnabled: true,
    webBuildWriteToken: '',
    webBuildInvitationSource: process.env.NUXT_WEB_BUILD_INVITATION_SOURCE || 'postgres',
    webBuildInvitationOrigin: process.env.NUXT_WEB_BUILD_INVITATION_ORIGIN || 'https://api.yunle.fun',
    webBuildInvitationToken: '',
    webBuildRuntimeOrigin: '',
    webBuildRuntimeSigningSecret: '',
    webBuildPilotUid: '',
  },
})
