# Stitch Loop 接入与指标总览

本文件定义 `YunLeFun/apps.yunle.fun` 接入 Google Labs **Stitch Loop** 的作用域边界、现有观测与指标汇总、国内 RUM 上下文适配策略及 PR Review Gate。

> 当前状态：**已启用**（2027-01-02 已创建云端 Workspace、绑定仓库、启用 2 个严格限定 `apps/mobile/` 的 `CREATE_SUGGESTIONS` Loop 并上传指标/护栏 Context）。
>
> - **Workspace**：`apps.yunle.fun`（`workspaces/20c19837-c394-4d5a-b37b-756167390485`，组织 `YunLeFun`，仓库 `YunLeFun/apps.yunle.fun`）
> - **已启用 Loops**：`EPmUXaXU8b8`（Security，`apps/mobile/` 范围）、`ZNsSPnllpvE`（Web Performance / WCAG 2.2 Accessibility / Error Resilience，`apps/mobile/` 范围）
> - **已上传 Context**：`9153bc3e-54e5-4316-aea9-cd106e86f0a1`（`repo-metrics-and-guardrails`）

## 1. 定位与 Monorepo 严控范围

`YunLeFun/apps.yunle.fun` 同时承载 `apps/mobile`（`apps.yunle.fun` 下载页、分享入口、登录回跳）、`apps/ios`、`apps/macos`、`apps/android`、`apps/desktop`（Electron）以及 `packages/`，且为**私有仓库**（注意 GitHub Actions 额度约束，须严格控制并行 Loop 数量与 PR 吞吐）。

**允许范围（首批试点）**

- `apps/mobile/`（Nuxt 4 CSR + Nitro 分享/跳转服务）的性能、无障碍、错误治理与安全加固。
- `docs/` 产品/开发文档（指标口径与运维手册）。

**禁止边界（Guardrails）**

- **严禁自动修改** `apps/ios/`、`apps/macos/`、`apps/android/` 原生端代码。
- **严禁自动修改** `apps/desktop/`（含 Electron shell/guest preload、`BaseWindow + WebContentsView` 容器及 Forge fuses 安全边界）。
- **严禁擅自变更** `packages/` 跨端共享契约与宿主协议。
- **严禁提交或泄露** 私有 `.env`、CloudBase / 签名凭证或服务端密钥（`apps/mobile/edgeone.json` 要求干净检出）。
- **严禁削弱** 原生 SSO 脱敏与账号隔离逻辑。

## 2. 指标与反指标总览

本页串联仓库内三份已有指标文档，避免重复维护细节：

### 2.1 线上稳定性与 Web 性能（[错误监控 Tencent RUM](./rum.md)）

- **已接入能力**：`aegis-web-sdk`（默认线上 AppID `nG8jRFK2e30nRrle5R`，上报至 `aegis.qq.com` / `https://rumt-zh.com`），已覆盖：
  - JS 未捕获异常与 `unhandledrejection`
  - 资源加载失败（4xx / 5xx）
  - 长任务（`> 50ms`）
  - Web Vitals（LCP / FID / CLS / INP）
  - PV / UV 与用户操作链路（`click → request → error`）
  - 业务事件：`ui.avatar.load_failed`、`auth.native_sso.*`（以 `auth.native_sso.completed` 或 `HOST_AUTH_DENIED` 闭环）
- **建议优先补齐的流失埋点**（见 `rum.md`）：`auth.otp.failed`、`auth.oauth.failed`、`auth.refresh.failed`、`cloudbase.write.failed`、`scan.failed`。

### 2.2 直接注册归因（[Apps 直接注册来源](./acquisition.md)）

- `POST /api/users/acquisition` 写入成功率、单次 `1.5s` 超时率与最多 `3` 次重试耗尽率。
- **关键分流指标**：`delegatedSso` 隔离正确率（由 Native SSO broker 发起的注册须跳过 Apps writer，由原请求应用记录，避免抢占 Cook 等子应用的注册入口）。

### 2.3 产品互动指标（[应用互动指标](../product/app-engagement-metrics.md)）

> 当前状态为**设计稿 / 分期落地**，非全部已上线指标。

- Phase 1：`favoritesCount`（收藏量，复用「获取」动作，幂等去重）。
- Phase 2：`viewsCount`（访问量，打开应用去重窗口）。
- Phase 3：`helpfulCount`（评论「有用」）。
- Phase 4（待拍板，含 iOS 合规评估）：`coinsCount`（投币）。
- **原则红线**：坚持「真实或不展示」，严禁 Stitch Loop 引入静态写死或占位虚假计数。

### 2.4 反指标与脱敏红线

- **RUM 脱敏**：命中 `token`、`code`、`nonce`、`PKCE`、`Cookie`、密码、`secret` 的字段必须无条件保持 `[redacted]`；不得上报完整资源路径、查询参数或临时签名。
- **认证与回跳**：登录回调、微信确认页及原生 SSO 完成率不得退化；`expectedUserId` 校验与 `409 acquisition_account_changed` 不得放宽。
- **构建产物**：`pnpm check:edgeone-output` 不得失败，不得向 `.edgeone` 函数产物引入私有 `.env`。
- **范围完整性**：PR 不得包含 `apps/ios`、`apps/macos`、`apps/android`、`apps/desktop` 或无关 `packages/` 的意外变更。

## 3. 上下文投喂策略（国内 RUM 适配）

腾讯云 RUM（`aegis.qq.com`）不在 Stitch Loop 默认海外连接器清单中，建议分两步推进：

1. **初期（纯代码 + 静态审计）**：先开启针对 `apps/mobile/` 的 **Security / Latency / Accessibility** Evergreen Loops，验证 PR 质量与私有仓库 CI 成本。
2. **进阶（脱敏数据上下文）**：定期导出脱敏后的 RUM Top 异常聚类、Web Vitals 分位值（P50 / P75 / P95）与 `auth.native_sso.*` 阶段漏斗 JSON，通过 `stitch create context`（中性描述 + 明确 Schema）或自定义 MCP Server 接入；上传前须再次确认不包含用户 `uin`、原始异常堆栈中的敏感 query 或凭证。

## 4. 推荐开启的 Loops（控制在 2 个以内，控制私有仓库消耗）

1. **Evergreen Loops（先开）**
   - **Security**：`apps/mobile/` 依赖漏洞、XSS、SSR 跳转与敏感信息泄漏防护。
   - **Latency / Accessibility**：下载页、分享入口与微信确认页的 Web Vitals、包体积与移动触控可达性。
2. **可选原型模板**：`ui-prototyping`（仅限 `apps/mobile/` Web 视图改版评审）。

## 5. 日常查询与管理命令

> 注：在 Stitch CLI `v0.14.2` 中，若高层命令 `stitch find workspaces` / `stitch status --flow=loop` 返回 `HTTP 404`，请改用以下 `stitch api`（`v2alpha`）命令配合 `STITCH_API_KEY` 直接操作。在 zsh 中引用含冒号路径时须加花括号（如 `"workspaces/${WS}:addRepository"`）。

```bash
WS="20c19837-c394-4d5a-b37b-756167390485"

# 查看当前 Workspace、Loops、Contexts 与 Insights
stitch api "workspaces/${WS}" --format json
stitch api "workspaces/${WS}/goals" --format json
stitch api "workspaces/${WS}/contexts" --format json
stitch api "workspaces/${WS}/insights" --format json
```

## 6. PR Review Gate

所有由 Stitch Loop 发起的 PR 均须经过人工审批，**禁止自动合并**：

- **必过检查**：
  - `pnpm lint`
  - `pnpm typecheck`
  - `pnpm test:unit`
  - `pnpm check:edgeone-output`（涉及 `apps/mobile` 构建或服务端路由时必须执行）
  - 涉及页面交互时加跑 `pnpm test:e2e`。
- **视觉验收**：涉及 UI 改动须附同视口改版前后对比截图。
- **范围与脱敏核对**：确认未触碰原生/桌面目录、`rum.client.ts` 脱敏字段、`delegatedSso` 隔离逻辑。
- **提交规范**：PR 标题与提交信息统一使用英文 Conventional Commits；若遇私有仓库 Actions 额度报错（`An Actions budget is preventing further use`），应先核对 annotations 而非误判为代码错误。
