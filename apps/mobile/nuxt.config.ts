import { createRequire } from 'node:module'
import path from 'node:path'
import process from 'node:process'
import tailwindcss from '@tailwindcss/vite'
import { defineNuxtConfig } from 'nuxt/config'
import {
  DEFAULT_CLOUDBASE_ENV_ID,
  DEFAULT_CLOUDBASE_STORAGE_PUBLIC_ORIGIN,
} from './app/constants/cloudbase'
import { appDescription } from './app/constants/index'

const configRequire = createRequire(import.meta.url)
const firstPartySubmitterUids = process.env.NUXT_APP_FIRST_PARTY_SUBMITTER_UIDS
  || '1978032370372050944'

export default defineNuxtConfig({
  ssr: false,
  srcDir: 'app',

  alias: {
    '@yunlefun/auth': path.resolve(__dirname, '../../packages/auth/src/index.ts'),
  },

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

  modules: [
    '@vueuse/nuxt',
    '@unocss/nuxt',
    '@pinia/nuxt',
    '@nuxtjs/color-mode',
    '@nuxt/eslint',
    '@nuxt/icon',
    'nuxt-auth-utils',
    // '@prisma/nuxt',
    '@nuxt/test-utils/module',
  ],

  icon: {
    // SSR false 模式下使用 client bundle 避免网络请求
    clientBundle: {
      scan: true,
      includeCustomCollections: true,
      sizeLimitKb: 256,
    },
  },

  css: [
    '~/styles/css/index.css',
    '~/styles/css/css-vars.css',

    '~/styles/scss/vars.scss',
    '~/styles/scss/index.scss',
    '~/styles/scss/override.scss',
    'markstream-vue/index.css',

    /**
     * Ionic 结构样式 — large title (collapse="condense") 等组件布局所需
     * 不引入 normalize/typography 以避免和 Tailwind 冲突
     */
    '@ionic/vue/css/core.css',
    '@ionic/vue/css/structure.css',

    /**
     * ionic dark mode
     * @see https://ionicframework.com/docs/theming/dark-mode#system
     */
    '@ionic/vue/css/palettes/dark.class.css',
    '~/styles/ionic.css',
    '~/styles/konsta.css',
  ],

  vite: {
    plugins: [
      tailwindcss() as any,
    ],
  },

  colorMode: {
    preference: 'system',
    fallback: 'light',
    classPrefix: 'ion-palette-',
    classSuffix: '',
    storage: 'localStorage',
    storageKey: 'ylf-color-mode',
  },

  future: {
    compatibilityVersion: 4,
  },

  compatibilityDate: '2025-10-20',

  experimental: {
    // when using generate, payload js assets included in sw precache manifest
    // but missing on offline, disabling extraction it until fixed
    payloadExtraction: false,
    renderJsonPayloads: true,
    typedPages: true,
  },

  nitro: {
    esbuild: {
      options: {
        target: 'esnext',
      },
    },
    // cloudbase-admin loads the CJS SDK lazily so Nuxt prerender does not
    // execute it from a virtual entry. Explicit tracing keeps the package in
    // the serverless output even though Rollup cannot see the dynamic require.
    externals: {
      traceInclude: [configRequire.resolve('@cloudbase/node-sdk')],
    },
    prerender: {
      crawlLinks: false,
      routes: ['/', '/mobile/wx/login/confirm'],
      ignore: ['/hi'],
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

  // prisma: {
  //   generateClient: false,
  // },

  devtools: {
    enabled: true,
  },

  // Ionic uses IonRouterOutlet, disable Nuxt layouts
  dir: {
    layouts: '',
  },

  features: {
    // For UnoCSS
    inlineStyles: false,
  },

  eslint: {
    config: {
      standalone: false,
    },
  },

  runtimeConfig: {
    tcbEnvId: DEFAULT_CLOUDBASE_ENV_ID,
    cloudbaseRegion: process.env.NUXT_CLOUDBASE_REGION || process.env.NUXT_PUBLIC_CLOUDBASE_REGION || '',
    tencentApiSecretId: '',
    tencentApiSecretKey: '',
    authUserinfoUrl: process.env.NUXT_AUTH_USERINFO_URL || process.env.AUTH_USERINFO_URL || 'https://auth.yunle.fun/api/auth/oauth2/userinfo',
    authLegacyCloudbaseFallback: process.env.NUXT_AUTH_LEGACY_CLOUDBASE_FALLBACK !== 'false',
    // 第一阶段仅向内部第一方维护者开放；动态集合 app_submitters 优先，此处为迁移/故障兜底。
    appFirstPartySubmitterUids: firstPartySubmitterUids,
    // 诊断日志管理 API 独立白名单；默认沿用第一方维护者，可用逗号分隔多个 CloudBase UID。
    diagnosticAdminUids: process.env.NUXT_DIAGNOSTIC_ADMIN_UIDS || firstPartySubmitterUids,
    ssoResolverUrl: process.env.NUXT_SSO_RESOLVER_URL || '',
    // 只读服务不可用时使用原有 SCF 核验入口。
    ssoTicketUrl: process.env.NUXT_SSO_TICKET_URL || 'https://api.yunle.fun/v1/auth/sso/tickets',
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
    webBuildInvitationSource: 'cloudbase',
    webBuildInvitationOrigin: '',
    webBuildInvitationToken: '',
    webBuildRuntimeOrigin: '',
    webBuildRuntimeSigningSecret: '',
    webBuildPilotUid: '',
    public: {
      authOrigin: process.env.NUXT_PUBLIC_AUTH_ORIGIN || 'https://auth.yunle.fun',
      authClientId: process.env.NUXT_PUBLIC_AUTH_CLIENT_ID || 'apps-web',
      contactWriter: process.env.NUXT_PUBLIC_CONTACT_WRITER || 'postgres',
      tcbEnvId: DEFAULT_CLOUDBASE_ENV_ID,
      appBaseUrl: process.env.NUXT_PUBLIC_APP_BASE_URL || 'https://apps.yunle.fun',
      cloudbaseStoragePublicOrigin: process.env.NUXT_PUBLIC_CLOUDBASE_STORAGE_PUBLIC_ORIGIN
        || DEFAULT_CLOUDBASE_STORAGE_PUBLIC_ORIGIN,
      cloudbaseRegion: process.env.NUXT_PUBLIC_CLOUDBASE_REGION || '',
      cloudbaseAccessKey: process.env.NUXT_PUBLIC_CLOUDBASE_ACCESS_KEY || '',
      financeOrigin: process.env.NUXT_PUBLIC_FINANCE_ORIGIN || 'https://api.yunle.fun',
      agentBotId: process.env.NUXT_PUBLIC_AGENT_BOT_ID || 'agent-yunlefun-1g1ef4a470aefe98',
      agentRequestTimeoutMs: Number(process.env.NUXT_PUBLIC_AGENT_REQUEST_TIMEOUT_MS || 60000),
      apiBaseUrl: '',

      wxOpenAppId: 'wx4489293d76593a67',
      // wxOpenRedirectUri: 'https://api.yunle.fun/wx/redirect_uri',
      wxOpenRedirectUri: 'https://www.yunle.fun/login/',

      /**
       * 腾讯云 RUM（前端性能监控）AppID
       * 接入步骤见 docs/dev/rum.md
       * 可通过环境变量 NUXT_PUBLIC_RUM_APP_ID 覆盖
       */
      rumAppId: process.env.NUXT_PUBLIC_RUM_APP_ID ?? 'nG8jRFK2e30nRrle5R',
      /** RUM 调试日志（仅本地） */
      rumDebug: process.env.NUXT_PUBLIC_RUM_DEBUG === 'true',
    },
  },
})
