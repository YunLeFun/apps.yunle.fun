# Capacitor 使用边界与退役记录

2026-11-05：用户确认旧 Capacitor iOS 客户端没有对外或通过 TestFlight 分发，按未发布客户端退役。历史上传 / 编译记录不作为已分发证明，也不把历史覆盖升级或 Sandbox 未通过项改写为通过。

## 2026-11-13：Android 独立与官网收口

- Android 项目迁至 `apps/android`，使用 Kotlin 和 Material Views 提供目录、搜索与详情。公开免费应用在 Kotlin 容器中试用，收起后可以恢复一个会话；应用内授权走系统浏览器的 SSO。主界面和 APK 构建不需要打包网页。
- 过渡 Web 保留 Ionic Vue 页面和 Nitro API，移除 Capacitor / Cordova 的依赖、桥接和构建命令。旧已安装客户端需要的 URL 与 API 暂保留。
- 官网优先接手公开浏览和详情入口。应用创建、编辑和私人工坊暂保留旧入口，等官网流程验收后逐条切换；目录、云居同步、SSO 及 Universal Links 不随网页跳转一起迁移。
- Android 登录态、云居同步、扫码、支付和覆盖升级是发布前的后续工作。详见仓库内的 `specs/native-android-retirement/design.md` 和[Android 发布](./android-release.md)。

## 2026-11-05 的退役边界

| 消费者                | 当前实现                                           | Capacitor 状态                                |
| --------------------- | -------------------------------------------------- | --------------------------------------------- |
| `apps/ios`            | SwiftUI、原生 WebView / 授权服务、`NativeStoreKit` | 不依赖 Capacitor，公共代码已迁入本工程        |
| `apps/macos`          | SwiftUI / AppKit + WKWebView                       | 不依赖 Capacitor，从原生 iOS 目录复用授权协议 |
| `apps/desktop`        | Electron + 独立 preload / IPC                      | 不依赖 Capacitor                              |
| `apps/mobile/android` | `BridgeActivity` + `HostRuntimePlugin`             | 继续维护                                      |
| `apps/mobile/app`     | 浏览器与 Android 共用 Nuxt / Ionic 界面            | 仅宿主适配器直接访问 Capacitor                |
| 旧 `apps/mobile/ios`  | 未分发的兼容主壳                                   | 工程、旧 StoreKit 插件与专用构建脚本已移除    |

`apps/mobile` 继续提供 `apps.yunle.fun` 的页面与服务端 API。Ionic / Konsta 是界面依赖，保留与退出 Capacitor 可以分别处理。

## 已收拢的宿主层

- `app/host-runtime/contracts.ts`：宿主协议、授权请求、会话与可移除的事件订阅，不引用 Capacitor 类型。
- `app/host-runtime/capabilities.ts`：平台事实、应用生命周期、系统浏览器、触感和扫码结果的公共契约。
- `app/host-runtime/adapters/capacitor.ts`：集中注册 Android 宿主插件、映射插件枚举与调用媒体能力；扫码 / 相册插件按需加载。
- `app/host-runtime/index.ts`：只提供公共导出。页面、组合式函数、插件、状态与遥测使用该入口，不再直接引用 Capacitor 包。
- ESLint 同时限制静态 import 与动态 import，只有 `host-runtime/adapters` 可以加载原生插件，避免重新分散到业务代码。

授权协议仍保留来源、主 frame、nonce、PKCE、一次性授权码及账号切换隔离；该重构不向云应用暴露宿主令牌。

## 旧 iOS 退役范围

删除 `apps/mobile/ios` 中受版本控制的工程、`packages/capacitor-storekit`、Web `useIap` / 交易监听、钱包和会员页的旧 IAP 分支，以及旧归档、版本同步和导出脚本。
移除 `@capacitor/ios` 与旧 StoreKit alias。`pnpm sync` 现在仅执行 `cap sync android`；旧 `open:ios` / `dev:ios` / `run:ios` / `build:ios` / `sync:version` 入口已退出。

原生 iOS / macOS 原来从旧目录编译的文件先迁移，再删除主壳：

- `apps/ios/YunleFun/WebRuntime/WebViewController.swift`：保留现有原生行为和原有未提交改动，仅删除失去消费者的 Capacitor 条件分支。
- `HostAuthorizationProtocol.swift`：源码原样迁移，iOS 与 macOS 共用。
- `HostWebViewSupport.swift`：保留图片、授权展示、会话策略与身份清理等共享支持代码，删除 `CAPPlugin` 实现。
- `Resources/BrandAssets.xcassets`：保留原生 App 正在使用的图标和品牌资源。

新原生客户端的 `NativeStoreKit`、验单 / 账本服务、已购恢复及原生本地 StoreKit 测试配置保持独立。Web / Android 只保留在线支付，并在用户返回后执行对账与账户刷新。
旧本地数据读取工具仍可用于个人数据恢复；未执行卸载、擦除或删除本机旧 App 数据。旧目录里的本地归档 / 导出产物没有随 Git 工程删除，已加入明确忽略规则，避免误提交。
原先未提交的旧 WebView 源码在去除条件分支前另有本机副本与摘要，原有其他原生任务改动继续保留。

原生发布使用[SwiftUI TestFlight 流程](./testflight.md)。兼容的 App Store Connect 发布辅助脚本仍保留供原生流程回退，不依赖已退役工程。

## 验收范围

本轮验证通过：734 项移动单测、78 项 Nuxt 测试、5 项 Chromium 登录回归、72 项原生授权 / 会话 / 钱包专项、12 项分享卡回归及 1 项独立进程回收测试。
Web 类型检查、生产构建、Android 同步与 Debug 整包构建、iOS / macOS 编译、文档构建、冻结锁文件安装与安全审计均通过。

首轮直接执行原生专项为 71 通过 / 1 失败：测试结束时 WebKit 仍占用命名测试存储，失败证据保留。
随后按仓库既有 CI 的 collect / verify 流程复验，72 项专项与独立回收测试通过；核对 32 项归属记录，剩余存储为空、目录已删除，验证进程与创建进程不同。
没有更改原生测试断言或增加跳过来隐藏首轮失败。
未分发旧壳无需作为产品升级来源继续维护；这不代表原生客户端整体的支付 Sandbox、硬件、性能或辅助功能矩阵已经完成。

## 2026-12-07：Web 公共展示入口收口至 `www.yunle.fun`

- `apps/mobile/server/routes/app/[slug].get.ts`：将浏览器侧公开应用详情 `/app/:slug` 永久重定向（`301`）至 `https://www.yunle.fun/apps/:slug`（同时 `www.yunle.fun` 已补齐 `/app/:slug` → `/apps/:slug` 兜底与多端下载/定制落地能力）。已安装原生客户端的设备仍通过 Universal Links / App Links 直接拉起应用，不受服务端重定向影响。
- `apps/mobile/server/routes/developer/[login].get.ts`：将公开开发者主页 `/developer/:login` 永久重定向（`301`）至 `https://www.yunle.fun/u/:login`。
- `apps/mobile/server/assets/app-landing.html`：将首屏、底部及页脚的网页版主入口切换至 `https://www.yunle.fun/explore` 与 `https://www.yunle.fun/apps`，下载入口继续指向 `https://www.yunle.fun/download`。
- **继续保留的原生依赖边界**：`/api/**`、`/.well-known/**`（AASA / `assetlinks.json`）、`/auth/wechat/**`、`/w/**`、`/cards/**`、`/boards/**` 均保持原样服务，待原生 iOS / Android / macOS / Electron 客户端完成 API 域名迁移后再进入 `apps/mobile` 整包下线。

## 2026-12-15：移除旧 Web 前端

本次源码移除 Ionic、Konsta、旧路由和组件，保留 Nuxt 与 Nitro。以下行为在部署后生效。

- 旧 Tab、账号、发布与编辑入口由 `server/middleware/00-legacy-web.ts` 跳转至官网。旧浏览器的本地云居数据不会跨域迁移，也不会被清除。
- `/auth/callback` 仅把原生流程的 code 和 state 交回 App。旧浏览器登录需要在官网重新发起。
- `/w/:id` 提供打开和下载 App 的入口，查看、加入工坊在客户端完成。`/cards/**`、`/boards/**` 继续提供原生分享链接。
- 下载页、微信确认和回跳页、原生关联文件由原域名提供。

## 2026-12-15 原生业务 API 迁移

新客户端直接访问 `https://api.yunle.fun`，接口实现在 `YunLeFun/api` 的 main-api。公开网页由 `www.yunle.fun` 承接。发布前按 API 仓库的 `docs/services/apps-runtime.md` 核对配置和数据。

| 调用方                        | 服务入口                                                                       |
| ----------------------------- | ------------------------------------------------------------------------------ |
| iOS、macOS、Android、Electron | 按各端功能使用 `/v1/apps` 下的应用目录、搜索、获取、发布、云居、工坊和会话资源 |
| 原生评价、举报和日志          | 主 API 现有的评价、举报与诊断路由                                              |
| iOS 网页工坊与作品 Worker     | [网页编辑与发布](./web-build.md)，Worker 只读取公开版本清单                    |

原生业务接口统一归属 `YunLeFun/api`。应用目录使用 `/v1/apps/public`。关注动态和探索成就直接读取主 API 的市场数据。禁止通过重定向转发旧请求中的令牌或写操作。

### 宿主授权退役

iOS、Android 和 macOS 移除宿主签票、授权面板和跨应用授权回调。旧站不再提供 `/api/auth/sso/resolve`。应用应通过能力检测处理 `ylf.authorize` 不存在的情况，使用自己注册的客户端和回调地址发起登录。宿主令牌不进入网页。

原生主账号沿用系统浏览器中的 OIDC 授权码流程和 PKCE。保留微信回跳及受信页面独立的外部授权会话。账号切换结束原网页会话，按账号重新选择数据仓。详见 [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252) 和 [RFC 9700](https://www.rfc-editor.org/rfc/rfc9700)。

### 旧站 API 切换

旧版使用的 `/api/**` 包括目录、工坊、云居、购买、发布、评价、诊断、会话事件、网页编辑、登录及测试票据。新版客户端和作品 Worker 直接访问主 API。旧站只保留下载、分享、官网跳转、应用关联文件和回调。所有 `/api/**` 请求统一返回 404 和 `Cache-Control: no-store`。

部署切换前应确保用户能够取得新版安装包。旧版程序中的地址不会随服务端发布而改变，旧版离线草稿也不会自动上传。需要回退时使用上一版 EdgeOne 部署，禁止恢复已退役的 SSO 签票。
