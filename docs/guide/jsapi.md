# JSAPI 接入（window.ylf）

你的网页应用在云乐坊 App 内（iOS / Android 自定义容器）打开时，容器会向页面注入
`window.ylf` 对象，可借此控制宿主：隐藏右上角胶囊、读取安全区与胶囊位置、
关闭浏览器返回云乐坊等。

所有方法均返回 Promise；在普通浏览器中 `window.ylf` 不存在，
请始终以特性检测包裹。

## 环境检测

```js
if (window.ylf?.inYunleApp) {
  // 运行在云乐坊 App 内嵌浏览器内
}
```

## 第一方站点原生授权

在 iOS 17 及以上的独立账号数据仓内，已注册站点可以请求原生面板。先检查站点已有会话，
管理后台和支持中心在需要登录时调用以下入口。网页不传账号、权限、域名、令牌或回调地址。

```js
const result = await window.ylf?.authorizeWebsite?.() ?? 'unsupported'
```

- `ok` 表示原生已写入站点 Cookie。页面仍需重新获取会话并确认身份，再返回站内目标路径。
- `unsupported` 表示当前站点或客户端未接入，可以继续既有网页登录。
- `cancelled` 表示用户取消或请求失效，保留页面，等待用户主动重试。
- `unavailable`、`failed` 或调用抛错时，允许重试，避免自动拉起第二次登录。
- 管理后台还会返回 `account_mismatch`、`not_allowed` 或 `phone_verification_required`，
  分别表示账号不匹配、管理员未获准入或需要验证手机号。

| 站点                         | 触发方式                                                                    | 认证方式                                                           |
| ---------------------------- | --------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| 管理后台                     | `/login` 确认缺少会话且收到 `login_required` 时自动请求一次，或点击授权按钮 | 系统浏览器 OIDC + PKCE，服务端核对 UID、手机号验证状态与管理员权限 |
| 支持中心                     | 在工单、管理、联系、反馈和信任安全页面点击登录                              | 确认后使用已有原生 Support 服务建立当前账号的独立站点会话          |
| 云乐网盘、云栈、云居、云简历 | 点击各站登录按钮                                                            | 使用下方的网页 PKCE 流程，授权范围由宿主固定                       |
| Play                         | 沿用游戏启动时的会话交换                                                    | 独立路径，不开放此授权入口                                         |

### 站点 SDK 与会话边界

Admin 和 Support 共用 `@yunlefun/auth/host` 的 `createHostLogin`。每个登录界面持有一个实例，通过 `verifySession` 获取最新站点会话，
通过 `isCurrent` 标记页面离开。并发点击共享一个请求。与底层 JSAPI 相比，SDK 的 `ok` 还要求站点会话复核成功。

Drive、CMS、Home 和 Web Resume 均使用 `@yunlefun/auth/host` 接入 `authorizeWebsitePKCE`（前三者使用 `startWebsiteLogin`，Web Resume 使用 `canUseWebsiteLogin` 与 `requestWebsiteLogin` 原地完成授权，回调页统一复用 `receiveWebsiteLogin`）。
网站持有 verifier，只将 state 和 S256
挑战交给 `authorizeWebsitePKCE`。宿主按当前顶层文档和独立数据仓确定站点，打开公共面板和系统浏览器。
网站回调页只把带有专属 state 前缀、签发方匹配的结果交给对应的系统会话。原生再次校验回调来源、
state 与当前身份，向原文档返回一次性授权码、原 state 和账号绑定摘要。网页使用站点自己的 verifier 换码，
Drive、CMS 和 Web Resume 在服务端建立会话前校验账号，Home 在本地保存前校验。摘要仅用于防止错绑，服务端以认证中心
返回的用户信息决定身份和权限。用户取消后停留在原页面，缺少宿主能力时按普通网页流程登录。

原生授权和浏览器静默登录分开处理。站点有有效会话时直接使用。只有浏览器能访问认证中心的会话且无需交互时，
OIDC 的 [`prompt=none`](https://openid.net/specs/openid-connect-core-1_0.html#AuthRequest) 才能成功。
父域提示 Cookie 只用于决定是否尝试。自动尝试需要能写入并读取防循环标记。
原生登录使用[系统浏览器会话](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession)，
遵循 [RFC 8252](https://www.rfc-editor.org/rfc/rfc8252.html#section-4) 的外部浏览器原则。
新增消费端应按 [RFC 9700](https://www.rfc-editor.org/rfc/rfc9700.html#section-2) 审查 PKCE、回跳和令牌受众，
不能因某个站点有交换接口就把通用 App 令牌传给它。

宿主只接受启动来源与当前主文档来源相符、路径已注册且数据仓一致的请求。切号时重新经过应用打开检查。
其他站点不能通过声明应用名称或传入参数取得能力。新增站点需要审查其登录协议和凭据接收范围。

## 展示形态

内嵌浏览器形态由应用声明或用户设置决定（沉浸为官方应用专属，普通应用走标题栏 / 手机内置），
页面通过 `getEnv().displayMode` 区分：

- `titlebar` 标题栏模式（默认）：顶部为宿主固定导航栏（套用应用主题色，应用标题 +
  右上角「更多」菜单按钮），页面视口从栏下开始（`safeAreaInsets.top` 为 0），无需避让，
  底部仍铺满到屏幕最底；
- `immersive` 沉浸模式（官方应用声明启用）：网页全屏平铺（顶部直达状态栏），右上角悬浮胶囊，
  页面需按 `safeAreaInsets` / `capsuleRect` 自行避让。

旧版本 App 的 `getEnv()` 无 `displayMode` 字段，按 `immersive` 处理即可。

### 标题栏模式下请求沉浸

标题栏模式下，页面可调用 `hideTitleBar()` 收起顶部导航栏，
临时退化为沉浸姿态（网页铺满到屏顶，右上角「更多」菜单按钮转为悬浮按钮作为退出入口）：

```js
const env = await window.ylf.getEnv()
if (env.titleBarVisible) {
  await window.ylf.hideTitleBar()
  // 收起后视口与胶囊位置都变了，重新读取再做避让
  const next = await window.ylf.getEnv()
  layout(next.safeAreaInsets, next.capsuleRect)
}
```

- 沉浸模式（无标题栏）下 `hideTitleBar()` / `showTitleBar()` 为 no-op，照常 resolve；
- 切换在会话内持久，**不随页内导航重置**（胶囊始终在，不会把用户困住）；
- 不提供切到标题栏模式的能力——标题栏是宿主的信任锚（应用名 + 胶囊），
  只支持「请求更沉浸」这一个方向。用 `canIUse('setTitleBarVisible')` 探测旧版本。

## 原生导航与应用菜单

iOS JSAPI v8 增加可选的 `setAppNavigation`。普通云应用可将底部标签和应用菜单交给系统渲染。系统保留收起、返回、应用详情和「更多」。iOS 26 起由系统决定 Liquid Glass 的外观与辅助功能表现，较早系统使用同一组原生控件。

仅限已授信、与启动 HTTPS 地址同源的顶层页面，且需处于原生系统标题栏模式。游戏、详情页、沉浸页面和普通浏览器继续用网页导航。始终检测能力，以宿主返回 `true` 作为收起网页导航的条件。

以下示例用页面已有的路由器和帮助操作。注册一个事件监听器，每次路由确认后重新同步，包括系统返回和历史跳转。

```ts
const tabs = [
  { id: 'library', title: '合集', icon: 'square.stack' },
  { id: 'edit', title: '编辑', icon: 'square.and.pencil' },
]
const menu = [{ id: 'help', title: '使用说明', icon: 'questionmark.circle' }]
const destinations = new Map([['library', '/'], ['edit', '/user']])
const host = window.ylf
let native = false

window.addEventListener('ylf:navigation', (event) => {
  if (!native || !(event instanceof CustomEvent))
    return
  const { kind, id } = event.detail ?? {}
  const path = destinations.get(id)
  if (kind === 'tab' && path)
    router.push(path)
  if (kind === 'menu' && id === 'help')
    openGuide()
})

async function sync(selectedTab: string) {
  try {
    native = !!host?.setAppNavigation && await host.canIUse('setAppNavigation')
      && await host.setAppNavigation({ version: 1, title: '聊天记录生成器', tabs, menu, selectedTab })
  }
  catch {
    native = false
  }
  setWebNavigationVisible(!native)
}
```

- `version` 是配置格式版本，固定为数字 `1`。标题最多 32 个字符，标签 2–5 个，每个标题最多 12 个字符。菜单可有 0–6 项，每个标题最多 32 个字符。
- 可选的 `appearance` 为 `'light'` 或 `'dark'`，可让当前应用的系统栏与网页手动选择的外观一致。跟随宿主时省略该字段。清除配置会自动恢复默认外观。
- 标签和菜单项只接受 `id`、`title` 和 `icon`。ID 在两组中全局唯一，最长 32 位，英文字母开头，后续允许英文字母、数字、下划线和短横线。图标用 SF Symbols 名称，缺失时使用系统占位图。标题用简短纯文本。
- 只传 UI 描述。网址、路由参数、操作函数、用户资料和草稿保留在网页。收到 `ylf:navigation` 后只处理已声明的 ID。宿主等待网页确认 `selectedTab` 后才更改选中项。
- 配置不合法时返回 `false` 并保留上一次有效配置。离开适用路由、切回网页或隐藏标题栏前调用 `await host.setAppNavigation(null)`，卸载时移除监听器。新文档提交时宿主自动清除配置，恢复历史页面时重新同步。
- 原生导航可见时 WebView 已避开上下栏，无需再给底部标签预留空间。横屏继续参考 `getEnv().safeAreaInsets`。

### 原生工具栏与交互面板

iOS JSAPI v9 为同一批授信应用提供可选的 `bars` 和 `setAppPanel`。网页管理路由、数据和相机，宿主只渲染已声明的控件并回传操作。系统标题栏可见、当前主文档与启动地址同源且为 HTTPS 时才可使用。游戏容器、详情弹层与子框架不可使用。

在 `setAppNavigation` 中传入 `bars` 可在 WebView 内的指定位置放置最多三条原生栏，每类最多一条。只在 `host.version >= 9` 时添加此字段。旧版沿用只含标签和菜单的配置。每次更新提交完整配置，省略 `bars` 就能移除已安装的栏。

| `kind`     | 用途               | 项目约束                                      |
| ---------- | ------------------ | --------------------------------------------- |
| `header`   | 当前位置与右侧按钮 | 2–4 项，首项显示标题，其余显示图标            |
| `segments` | 切换并列视图       | 2–10 项，恰好一项选中，每项标题最多 12 个字符 |
| `tools`    | 场景操作           | 1–10 项，图标按钮可以独立选中或禁用           |

固定在视口边缘的控件优先使用语义化布局。仅当 `getEnv().capabilities` 同时包含 `native.bar.placement` 和对应栏类型时才发送 `placement: 'top' | 'bottom'`。例如 `{ kind: 'segments', placement: 'top', items }`。宿主按标题、分段、工具的顺序排布，自动避让安全区和导航，宽横屏时同侧标题和分段并排。旋转、滚动无需向 Web 请求位置。缺少能力时保留原 Web 控件。页面内的热点、摇杆、编辑器和随镜头移动的内容继续用 Web，避免跨桥逐帧同步。

`placement` 与 `frame` 必须且只能提供一个。需要精确对齐 DOM 的旧版栏可继续使用 `frame`。`frame` 使用视口内的整数 CSS 像素，`x`、`y` 取值为 0–2048，宽度为 44–2048，高度为 44–56。标题栏还需预留 80 点文字宽度和每个图标 44 点。可通过 `ResizeObserver` 重新测量占位元素，接管后用 `visibility: hidden` 保留占位。旋转期间越出 WebView 的栏会暂时隐藏。每条栏内 ID 唯一。点击后通过 `ylf:navigation` 返回 `{ kind, id }`，网页确认操作后更新选中状态。

先等 `setAppNavigation` 确认当前标签，再用 `setAppPanel` 呈现对应面板。下面假设当前 `selectedTab` 为 `lights`，并且页面已提供本地的亮度更新、关闭和回退函数。

```js
const host = window.ylf
async function syncLights(brightness) {
  const config = {
    version: 1,
    id: 'lights',
    title: '分区灯光',
    sections: [{ rows: [
      { kind: 'slider', id: 'brightness', title: '亮度', min: 10, max: 100, step: 5, value: brightness },
    ] }],
  }
  try {
    if (host?.setAppPanel && await host.canIUse('setAppPanel') && await host.setAppPanel(config))
      return setWebLightsVisible(false)
  }
  catch { /* 宿主拒绝时保留网页控件 */ }
  await host?.setAppPanel?.(null).catch(() => {})
  setWebLightsVisible(true)
}

function onPanel({ detail }) {
  if (detail?.panel !== 'lights')
    return
  if (detail.kind === 'dismiss')
    return closeLights()
  const { id, kind, value } = detail
  if (kind === 'slider' && id === 'brightness'
    && Number.isInteger(value) && value >= 10 && value <= 100 && value % 5 === 0) {
    setBrightness(value)
    void syncLights(value)
  }
}
window.addEventListener('ylf:panel', onPanel)
```

- 面板 `id` 必须与当前 `selectedTab` 一致。最多 6 个分组，合计 1–32 行，每组至少 1 行。行 ID 在整个面板内唯一。标题最多 32 个字符，副标题最多 48 个。可用 `preferredHeight` 建议 160–390 点的高度，最终由可见空间决定。
- `action` 返回 `{ kind, panel, id }`。分段选择 `choice` 有 2–4 个不同选项，标题最多 12 个字符，未统一选中时省略 `value`。`slider` 的范围、步进和值均为 0–100 内的整数，步进为正，范围及当前值均须对齐步进。两类控件在事件中额外返回 `value`。
- 点关闭或拖动顶部手柄时收到 `{ kind: 'dismiss', panel }`，网页可回到上一级或清空面板。调用 `setAppPanel(null)` 保留导航。切换标签、清空导航、切换文档时宿主移除面板。离开页面时移除事件监听。
- 配置只允许下述字段。非法配置会返回 `false` 并保留原界面。页面应串行更新并等待成功回执后再隐藏对应网页控件。状态或权限发生变化时，重新校验事件来源、ID、可选值和业务权限，设备凭据与授权确认留在原有流程中。

> 业务应用推荐直接使用 `@yunlefun/vue` 的声明式组件（`YlfNativeNavigation` / `YlfNativeBar` / `YlfNativePanel` / `YlfNativeActionSheet` / `YlfNativeConfirm`），无需手写底层 JSAPI 胶水代码。完整指南、15 项能力位表与 Web Resume 接入样板见 [渐进式原生 UI 指南](https://design.yunle.fun/guide/native-ui)。

### 零坐标原生浮层与能力位

授信且符合 `supportsAppNavigation` 的页面在 `getEnv().capabilities` 中会返回细粒度能力位数组（当前构建返回 `native.navigation`、`native.bar.placement`、`native.bar.header`、`native.bar.segments`、`native.bar.tools`、`native.panel`、`native.panel.row.action`、`native.panel.row.choice`、`native.panel.row.slider`、`native.overlay.actionSheet`、`native.overlay.confirm`；未授信返回 `[]`）。

- `showActionSheet(config)`：呈现 `UIAlertController(.actionSheet)`（iPad 自动锚定底部居中）。`title` 1–32 字符、`message` 可选 1–160 字符、`cancelTitle` 可选 1–16 字符、`actions` 1–8 项（ID 唯一、`destructive`/`disabled` 必为布尔）。用户选中返回操作 ID，取消返回 `null`。
- `showConfirm(config)`：呈现 `UIAlertController(.alert)`。`title` 1–32 字符、`message` 可选 1–240 字符、`confirmTitle` 1–16 字符、`cancelTitle` 可选 1–16 字符、`destructive` 必为布尔。确认返回 `true`，取消返回 `false`。
- 同一容器同时仅允许一个活动浮层（忙时返回 `"busy"`），在页面导航提交、进程终止或 `cancelPendingAuthorizations()` 时自动取消且保证回调只触发一次。

## 快速上手

```js
if (window.ylf?.inYunleApp) {
  const env = await window.ylf.getEnv()
  if ((env.displayMode ?? 'immersive') === 'immersive') {
    // 自绘顶栏时给胶囊留位
    topbar.style.paddingRight = `${innerWidth - env.capsuleRect.x}px`

    // 完全沉浸：隐藏胶囊，并自行提供退出入口
    await window.ylf.hideCapsule()
    document.querySelector('#exit-btn').onclick = () => window.ylf.closeBrowser()
  }
}
```

::: warning 隐藏胶囊后请务必提供退出入口
胶囊是用户关闭浏览器的默认途径。调用 `hideCapsule()` 的页面必须自行放置
退出按钮并调用 `closeBrowser()`。作为保护，胶囊隐藏仅对当前文档生效，
跳转新页面后会自动恢复显示；标题栏模式下顶栏不允许页面隐藏，
`hideCapsule()` 静默无效果。
:::

## API 参考

| 方法                       | 级别 | 说明                                                         |
| -------------------------- | ---- | ------------------------------------------------------------ |
| `invoke(method, params?)`  | —    | 通用调用通道，所有方法的底层入口                             |
| `canIUse(method)`          | 公开 | 能力探测：方法存在**且当前页面有权调用**才返回 `true`        |
| `getEnv()`                 | 公开 | 宿主环境信息（含展示形态、`trusted` 标记、安全区、胶囊位置） |
| `setAppNavigation(config)` | 授信 | iOS 系统标题栏、标签与应用菜单，传入 `null` 可清除           |
| `setAppPanel(config)`      | 授信 | iOS 原生交互面板，传入 `null` 仅清空当前面板                 |
| `showActionSheet(config)`  | 授信 | iOS 零坐标原生底部操作表，选中返回 ID，取消返回 `null`       |
| `showConfirm(config)`      | 授信 | iOS 零坐标原生确认弹窗，确认返回 `true`，取消返回 `false`    |
| `hideCapsule()`            | 公开 | 隐藏胶囊（仅沉浸模式、仅当前文档生效，跳转新页面自动恢复）   |
| `showCapsule()`            | 公开 | 恢复显示胶囊                                                 |
| `hideTitleBar()`           | 公开 | 收起标题栏退化为沉浸姿态（仅标题栏模式，会话内持久）         |
| `showTitleBar()`           | 公开 | 恢复标题栏                                                   |
| `closeBrowser()`           | 公开 | 关闭浏览器，返回云乐坊                                       |
| `authorize(params)`        | 授信 | 为精确注册的第一方客户端申请短时、单次 SSO code              |
| `openAuthSession(params)`  | 授信 | 在系统认证组件中完成 GitHub OAuth，并校验固定原生回调        |
| `haptic(style)`            | 授信 | 触发有界的原生触感反馈；仅接受 light/medium/heavy/success    |
| `setClipboard(text)`       | 授信 | 写入系统剪贴板（如复制兑换码）                               |

```ts
interface AppNavigationItem {
  id: string
  title: string
  icon: string
}

type AppBarIcon = AppNavigationItem & { selected: boolean, disabled: boolean }
type AppBar = (
  | { placement: 'top' | 'bottom', frame?: never }
  | { placement?: never, frame: { x: number, y: number, width: number, height: number } }
) & (
  | { kind: 'header' | 'tools', items: AppBarIcon[] }
  | { kind: 'segments', items: { id: string, title: string, selected: boolean }[] }
)

type AppPanelRow = { id: string, title: string } & (
  | { kind: 'action', icon: string, selected: boolean }
  | { kind: 'choice', options: { id: string, title: string }[], value?: string }
  | { kind: 'slider', min: number, max: number, step: number, value: number }
)

interface AppPanel {
  version: 1
  id: string
  title: string
  subtitle?: string
  preferredHeight?: number
  sections: { title?: string, rows: AppPanelRow[] }[]
}

interface YlfJSAPI {
  /** 协议版本，新增能力时递增 */
  version: number
  /** 恒为 true，用于检测是否运行在云乐坊 App 内嵌浏览器内 */
  inYunleApp: true
  invoke: (method: string, params?: Record<string, unknown>) => Promise<unknown>
  canIUse: (method: string) => Promise<boolean>
  setAppNavigation?: (config: {
    version: 1
    title: string
    appearance?: 'light' | 'dark'
    tabs: AppNavigationItem[]
    menu: AppNavigationItem[]
    selectedTab: string
    bars?: AppBar[]
  } | null) => Promise<boolean>
  setAppPanel?: (config: AppPanel | null) => Promise<boolean>
  showActionSheet?: (config: {
    version: 1
    title: string
    message?: string
    cancelTitle?: string
    actions: { id: string, title: string, icon?: string, destructive: boolean, disabled: boolean }[]
  }) => Promise<string | null>
  showConfirm?: (config: {
    version: 1
    title: string
    message?: string
    confirmTitle: string
    cancelTitle?: string
    destructive: boolean
  }) => Promise<boolean>
  getEnv: () => Promise<{
    platform: 'ios' | 'android'
    appId: string
    /** 展示形态（旧版本 App 无此字段，按 immersive 处理） */
    displayMode?: 'immersive' | 'titlebar'
    /** 当前页面来源是否授信（可调用「授信」级方法） */
    trusted: boolean
    /** 宿主当前对本页面开放的细粒度原生 UI 能力位（未授信返回 []） */
    capabilities?: string[]
    capsuleVisible: boolean
    /** 标题栏当前是否显示（沉浸模式恒为 false；hideTitleBar 后为 false） */
    titleBarVisible?: boolean
    /** 页面视口的安全区，单位 CSS px（标题栏显示时 top 为 0；收起后恢复为状态栏高度） */
    safeAreaInsets: { top: number, bottom: number, left: number, right: number }
    /**
     * 胶囊布局位置（视口坐标，CSS px），沉浸页面据此避让，类比 wx.getMenuButtonBoundingClientRect；
     * 标题栏显示时胶囊在视口上方（y 为负），按矩形避让自然判定无重叠
     */
    capsuleRect: { x: number, y: number, width: number, height: number }
  }>
  hideCapsule: () => Promise<void>
  showCapsule: () => Promise<void>
  hideTitleBar: () => Promise<void>
  showTitleBar: () => Promise<void>
  closeBrowser: () => Promise<void>
  haptic: (style: 'light' | 'medium' | 'heavy' | 'success') => Promise<void>
  authorize: (params: {
    clientId: string
    redirectUri: string
    scope: string[]
    nonce: string
    codeChallenge: string
    codeChallengeMethod: 'S256'
    /** consent 展示当前账号授权；select_account 直接打开系统账号选择。 */
    prompt?: 'consent' | 'select_account'
  }) => Promise<{ ok: true, code: string, issuer: string, expiresAt?: number }>
  openAuthSession: (params: {
    /** 由应用 BFF 生成、写入 GitHub authorize URL 的短时单次 state。 */
    state: string
    /** 当前仅接受 https://github.com/login/oauth/authorize。 */
    url: string
  }) => Promise<{ ok: true, state: string }>
  setClipboard: (text: string) => Promise<void>
}
```

`openAuthSession` 用于 GitHub 等不能在自定义 WebView 中完成的外部身份授权。当前协议只接受
GitHub 官方授权地址，并只接受 `yunlefun://auth/external` 回调；回调必须携带与请求一致的
短时 `state` 和 `success` / `denied` / `error` 状态。OAuth code 与 token 必须由应用 BFF
在 HTTPS 回调中消费，禁止放入原生回调。普通浏览器和旧版客户端应先用
`canIUse('openAuthSession')` 探测，不支持时继续标准网页 OAuth。

内嵌浏览器不转移登录会话。`authorize` 只为精确注册的第一方 SSO client 签发
绑定来源、nonce 与 PKCE 的短时单次 code；页面仍要在自己的 Origin/BFF 消费它。
宿主不会向页面传递 CloudBase access token 或 refresh token。当前注册项为：

当请求携带 `prompt: 'consent'` 时，宿主使用跨平台原生授权 Sheet 展示注册表应用图标、认证
域名、当前云乐坊账号、按 scope 映射的权限说明，以及注册表中配置的业务提示（例如是否消耗云币）；用户可以明确
选择「以当前账号登录」、取消或「其他账号」。这些文案由宿主可信注册表生成，页面不能伪造。
`prompt: 'select_account'`
则直接打开系统认证组件（iOS `ASWebAuthenticationSession` / Android Custom Tabs）。
登录凭据与 Provider Cookie 不进入自定义 WebView；系统认证结果只通过 state 绑定的原生回调
返回一次性 code，原生端仍会校验 issuer、redirect URI、nonce 与 code，Consumer 仍须在自己的
Origin/BFF 用 PKCE 兑换。用户取消后返回 `HOST_AUTH_DENIED`，页面不得将取消解释为宿主
不可用并静默降级到另一个登录通道。

- `https://admin.yunle.fun` / `admin-web` / `identity:bootstrap`
- `https://ai-sfc.yunle.fun` / `ai-sfc-web` / `identity:bootstrap`
- `https://saier.yunle.fun` / `saier-web` / `identity:bootstrap`
- `https://play.yunle.fun` / `play-web` / `identity:bootstrap`
- `https://wenta.yunle.fun` / `wenta-web` / `identity:bootstrap`
- `https://cms.yunle.fun` / `cms-web` / `identity:bootstrap`

共享 `yunle.fun` 后缀不会自动获得授权；应用 id、Origin、client id、redirect URI
和 scope 必须同时精确匹配第一方注册表。

## 权限与授信

方法分两级：

- **公开**：无害 UI 控制能力，所有页面可直接调用。
- **授信**：敏感能力，仅授信域名下的页面可调用。要求页面通过 **https**
  访问，且域名经云乐坊人工核验后加入授信名单（含全部子域）。
  如需为你的应用开通，请联系云乐坊并提供应用域名。

未授信页面调用授信级方法时 Promise 会 reject，不会静默失败。
推荐用 `canIUse` 一次性探测「方法存在 + 有权调用」后再决定交互路径：

```js
if (await window.ylf.canIUse('setClipboard'))
  await window.ylf.setClipboard('COUPON-2026')
else
  showManualCopyDialog('COUPON-2026') // 旧版本 App 或未授信时降级
```

## 错误处理

调用失败时 Promise reject，`Error.message` 为以下之一：

- `unknown method: <name>` — 方法不存在（或用户的 App 版本过旧）；
- `permission denied: <name> requires trusted host` — 授信级方法 + 来源未授信；
- `forbidden: main frame only` — 在 iframe 中调用（JSAPI 仅注入主文档）；
- `bad request: ...` — 缺少必要参数。

## 调试

- **真机调试**：Mac Safari「开发」菜单 → 选择设备 → 选中云乐坊的沉浸式
  WebView，在控制台直接调用 `window.ylf.*` 验证。
- **本机调试**：`http://localhost` / `http://127.0.0.1` 豁免 https 要求，
  但调用授信级方法仍需宿主侧将 `localhost` 加入会话授信名单。

## 兼容性

- iOS / Android 自定义容器均注入同一 `window.ylf` 协议；手机内置模式与普通 Web
  环境不注入。Android 默认使用原生标题栏；页面调用 `hideTitleBar()` 后进入沉浸布局，
  宿主仍保留右上角「更多」悬浮退出锚，并通过 `safeAreaInsets` / `capsuleRect` 返回避让信息。
  页面应配合 `displayMode` 和 `canIUse` 渐进适配。
- 新增能力时 `version` 递增；跨版本兼容请依赖 `canIUse` 探测而非版本号判断。

> 容器内部实现（鉴权模型、新增方法流程）见 [沉浸式内嵌浏览器](/dev/in-app-browser)。
