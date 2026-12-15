# CODEBUDDY.md This file provides guidance to CodeBuddy when working with code in this repository.

## 常用命令

| 命令 | 说明 |
|------|------|
| `pnpm i` | 安装依赖 |
| `pnpm dev` | 启动开发服务器（端口 8001，`--host` 暴露网络访问） |
| `pnpm build` | 构建生产版本，输出到 `.output/` |
| `pnpm start` | 运行生产构建 (`node .output/server/index.mjs`) |
| `pnpm lint` | ESLint 检查（@antfu/eslint-config） |
| `pnpm typecheck` | TypeScript 类型检查 |
| `pnpm test` | 运行全部测试（Vitest） |
| `pnpm test:unit` | 运行单元测试（单次执行） |
| `pnpm test:watch` | 监听模式运行测试 |
| `pnpm test:coverage` | 生成测试覆盖率报告 |
| `pnpm test:e2e` | 运行 Playwright E2E 测试（Chromium/Firefox/WebKit） |
| `pnpm test:e2e:ui` | Playwright UI 模式调试 E2E |
| `pnpm release` | 更新版本、提交并推送 Tag；EdgeOne 随 `main` 自动发布 |

## 架构概览

Web 产品由 `www.yunle.fun` 承接。此仓库维护独立 iOS、Android、macOS 和 Electron 客户端。

- `apps/mobile/server` 提供 Nitro API、下载页、分享链接、登录回调和官网跳转。
- `apps/mobile/app` 保留微信确认页面和服务端使用的类型与工具。
- `apps/mobile/public` 包含原生链接关联文件和微信回跳页。
- 目录数据与共享类型见 `packages/app-core`。

修改旧链接时核对 [退役方案](docs/dev/capacitor-retirement.md)，运行单元测试和 Playwright 浏览器测试。
