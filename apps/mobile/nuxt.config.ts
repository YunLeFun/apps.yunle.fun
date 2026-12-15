import { createRequire } from 'node:module'
import { defineNuxtConfig } from 'nuxt/config'

const appDescription = '让世界有趣多彩'

const configRequire = createRequire(import.meta.url)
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

  modules: ['@nuxt/eslint'],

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
})
