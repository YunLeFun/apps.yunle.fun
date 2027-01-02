# 原生云应用导航栏

独立 iOS 客户端使用 `UINavigationController`、`UINavigationItem` 和 `UIBarButtonItem` 承载云应用导航。系统管理标题、按钮分组、材质、安全区和尺寸适配，应用不自行绘制顶栏背景。采用 Apple [标准组件的 Liquid Glass 适配](https://developer.apple.com/documentation/TechnologyOverviews/adopting-liquid-glass)与 [UIKit 新设计指南](https://developer.apple.com/videos/play/wwdc2025/284/)。

## 行为

- 导航标题通过系统标题菜单进入原生应用详情。菜单采用 iOS 16 起可用的 `titleMenuProvider`。
- 返回按钮跟随真实 WebKit 历史更新，网页侧滑返回继续使用 `allowsBackForwardNavigationGestures`。收起与更多操作使用系统导航项。
- 导航面采用系统配色；应用主题色保留在进度条和网页中。旧 Capacitor 宿主继续使用原有主题色标题栏与布局。
- `hideTitleBar` 仍允许网页延伸到屏幕顶部。收起、返回和更多转为 44pt 原生浮动按钮，iOS 26 起使用 `UIButton.Configuration.glass()` 与 `UIGlassContainerEffect`，早期系统使用语义配色的系统按钮回退。
- 浮动容器仅响应按钮区域，按钮之间的网页仍可交互。`showTitleBar` 恢复系统导航栏和网页视口。

## 会话与协议

会话池将 WebView 和导航容器作为一个会话保留。收起后复用同一导航容器及 WebKit 历史；结束、身份重置和内存淘汰同时释放两者。宿主授权页继续由同一个浏览器控制器发起，不向网页传递宿主令牌。授权与延迟菜单动作同时检查导航容器的转场状态；真实 UIKit 转场专项确认容器仍在窗口中、但正在退出时不能开始登录。

`getEnv` 的字段保持原有结构，坐标仍相对 WebView 视口。系统导航栏可见时，`capsuleRect` 返回视口上方的整条导航栏避让区域，避免依赖系统导航按钮内部视图；隐藏后返回实际浮动更多按钮的矩形。显隐调用先同步布局，再回复 JS，调用方可立即重新读取几何。

## 验证

新增 5 项导航专项，连同更新为导航容器承载的 5 项菜单专项共 10 项通过。最终日常回归 218 项（217 单元 / 集成 + 1 UI）通过，无新增告警。实际 WebKit 验证 JSAPI 显隐后的即时安全区与避让区域、按钮间的网页触摸穿透和前进后退历史；浅色、深色辅助字号及长标题截图已导出。

真实云空调的系统标题菜单 / 详情返回、收起恢复结束两项旅程通过，完整更多菜单旅程另 1 项通过，包括 Safari 实际加载、系统分享返回及重载。AI 春联的访客授权登录取消在最终源码另通过 1 项。首次验证发现隐藏的浮动按钮仍出现在无障碍树中，已对整个浮动容器显式控制显隐、交互与 accessibilityElementsHidden；实际旅程断言收起入口唯一。系统标题菜单使用系统附加的操作菜单标签定位。

旧 Capacitor Release 模拟器编译通过，保留既有 3 条 Pods 脚本提示。部署下限仍为 iOS 16；本轮运行证据来自 iPhone 18 Pro / iOS 27。

新导航容器下的真实 SSO 成功路径仍待复验。两次显式尝试分别被模拟器点击连接故障、输入通道改写用户名阻断，均未提交密码或完成登录，最终测试均失败。第一次没有完成交互；第二次进入了原生密码表单并取消。测试进程均已确认终止，一次性 0600 输入文件已被消费删除，本地镜像与临时页面已关闭。不能将工具 300 秒观察超时或已完成的访客取消算作 SSO 成功。

第二次 SSO 尝试在聚焦表单后仍记录 Invalid frame dimension 告警，与[键盘 Sheet 诊断](./ios-keyboard-layout-diagnostics.md)中的告警同文；本轮没有将其修复。此前完整真实 SSO 证据保留在[宿主授权记录](./ios-host-authorization.md)，但不替代导航容器改造后的成功验证。

最终结果目录：日常回归 `test_sim_2026-10-16T06-30-53-800Z_pid92585_52d49361.xcresult`，四条真实页面旅程在同一次 `test_sim_2026-10-16T06-33-23-240Z_pid92585_54e76514.xcresult` 全部通过。仓库外 `ios-native/system-navigation/verification.json` 保留完整路径、源码摘要、失败尝试和清理状态。

成功登录后的保留会话、跨应用会话压力，以及完整 VoiceOver、iPad、最低系统、真机和性能验收仍在整体迁移计划中；本页不将构建成功或夹具截图视为完整 UI 验收。

## 会话层级与连续打开

新增真实 UIKit 层级测试复现了一个清理缺陷：云应用上方有原生详情及子弹层时，从导航容器调用 `dismiss` 只关闭了它呈现的弹层；运行时虽已移除会话，WebView 仍留在窗口。结束和身份重置现从导航容器的呈现者关闭整个层级，原生关闭回调由运行时统一处理；收起也关闭同一层级，并继续保留浏览器与历史。结束不会删除云居安装记录。

前台只保留一个云应用容器。打开另一应用时，先取消旧页面的待决授权并完成整个层级的退出，再从主窗口根控制器呈现目标会话。连续请求只执行最新一个；转场完成回调检查自身标识，身份重置清空待打开请求。旧控制器的关闭或收起回调不能结束替换会话或把旧账号应用重新加入列表。

全屏呈现会暂时将主界面的锚点视图移出窗口。运行时弱引用此前确认的窗口，并核对锚点仍属于该根控制器；因此既可从作者作品等弹层发起切换，也不会通过已脱离界面的锚点访问旧窗口。应用 URL 或访问范围变化时，旧会话继续按原约定替换。

新增 `NativeRuntimeSessionTests` 10 项，覆盖多层弹窗的身份重置、结束、收起恢复、跨应用复用、连续打开、重置取消排队、迟到回调、URL 替换和失效锚点。最终日常回归 228 项（227 单元 / 集成 + 1 UI）通过。首次 URL 替换检查误将仍在退出的同 ID 页面当成目标，等待条件补充 URL 与退出状态后通过；初始清理缺陷及中间失败结果均保留。

真实页面旅程另发现作者作品列表的导航缺陷：点击作品后导航栏变化，但内容仍停在作者列表，无法执行打开操作。作者作品现使用带明确详情目的页面的原生 `NavigationLink`。修正后的“云空调 → 更多 → 作者 → AI 春联详情 → 打开 → 作者 → 云空调详情 → 恢复 → 分别结束两会话”旅程通过，实际截图核对了原生详情与恢复后的网页，收起入口仍唯一。该旅程未输入账号或发起购买。

同轮既有的系统标题菜单 / 详情返回、收起恢复结束、完整菜单和 AI 春联访客授权取消四条旅程也通过；它们在作者作品导航修正前执行，与修正后的跨应用旅程分开记录。四条结果为 `test_sim_2026-10-16T07-01-45-878Z_pid92585_33b373f9.xcresult`（新增跨应用项当时失败，整次运行仍为失败），跨应用修正后为 `test_sim_2026-10-16T07-06-12-596Z_pid92585_defdcda7.xcresult`（1 项通过）。

作者作品导航修正后的最终日常结果为 `test_sim_2026-10-16T07-07-57-005Z_pid92585_f90df852.xcresult`（228 项通过）；旧兼容 Release 模拟器编译也通过，保留既有 3 条 Pods 脚本提示。详细路径、源码摘要与各次结果保存在仓库外 `ios-native/runtime-sessions/verification.json`。会话专项使用隔离账号对象与保留域名，不代表真实登录或逐应用 SSO 隔离通过；成功登录后的会话保留仍按上文待复验。

## 新导航容器真实 SSO 复验 · 2026-10-17

当前导航容器下的完整真实 SSO 已通过。先独立运行协议测试，受管零余额账号完成真实登录、PKCE 绑定 code 签发 / 兑换、错误 verifier 拒绝、重放拒绝、消费端身份一致性与两端退出，1 项通过。随后实际操作 AI 春联生产网页、原生密码表单、再次授权确认和网页账号菜单，核对同一合成身份与云币 0，再从网页退出；宿主测试会话远端退出，UI 方法另 1 项通过。

此前失败停在输入工具的字段定位与字符传输。本轮通过原生安全字段准确填写，未修改认证请求、注册策略、身份清理或 SSO 校验；没有注入网页身份或宿主令牌。先前失败结果继续保留，不改写为通过。界面操作由外部工具驱动，测试在应用内独立核对原生授权面板、真实 DOM 身份与退出状态。

协议结果为 `test_sim_2026-10-16T16-15-08-788Z_pid44279_339d6592.xcresult`，首次 UI 结果为 `test_sim_2026-10-16T16-16-29-845Z_pid44279_efb594ec.xcresult`；UTC 文件名对应上海时间 2026-10-17。该次 UI 仍记录旧键盘工具栏告警，随后调整原生表单，见[键盘验证](./ios-keyboard-layout-diagnostics.md#原生表单调整-·-2026-10-17)。

表单最终源码再次运行实际 SSO UI 和原生密码焦点检查，**2 项通过，0 失败 / 跳过，无新增告警**：`test_sim_2026-10-16T16-57-33-952Z_pid44279_65b772f5.xcresult`。实际再次完成原生密码登录、授权确认、网页同一身份 / 零余额及两端退出；报告的五个状态分别确认原生授权、网页身份、网页退出、宿主退出为真，宿主凭据注入网页为假。报告与授权 / 网页身份截图保存在聊天附件 `ios-native/sso-ui-20261017`，最终复验位于其 `final-ui` 子目录。一次性输入均已消费删除，专用 Keychain、临时云居与测试会话已清理。原 keyboard toolbar 系统最小对照仍失败；其他账号、逐应用隔离、真机与完整辅助功能仍待验。

## 菜单转场夹具

2026-10-17 托管 CI 的既有菜单关闭计数用例在固定 650ms 等候后失败。夹具现等待 UIKit 完成应用呈现，确认菜单稳定进入窗口后才触发动作；退出后核对菜单真正离开窗口并等待关闭回调。身份失效场景保持实际动画，结束时恢复原动画设置；重复动作、失效身份与保留回调计数断言继续保留。修正后的五项菜单专项本机通过，`test_sim_2026-10-16T18-58-10-745Z_pid44279_f733d6b0.xcresult`。六条访客 UI 同轮已在远端通过，完整 CI 仍按各提交独立记录，见[执行记录](./ios-ci-and-open-source.md)。

## 声明式原生 UI 协议与跨端契约 SOP

云乐坊 iOS 宿主遵循「标准 Web 画布 + 按能力渐进接管原生 UIKit / SwiftUI」模型（推荐前端通过 `@yunlefun/vue` 接入，详见 [渐进式原生 UI 指南](https://design.yunle.fun/guide/native-ui)）。

### 单一规范与双端校验

- **权威规范**：字段上限与 `NATIVE_CAPABILITIES` 枚举统一维护于 `YunLeFun/design` 的 `packages/vue/components/native-spec.ts` 与 `native-protocol.schema.json`。
- **共享夹具**：`YunLeFun/design/test/fixtures/native-protocol-contract.json` 定义跨端合法 / 非法输入向量；iOS 端在 `apps/ios/YunleFunTests/NativeProtocolContractTests.swift` 中使用同批向量校验 `CloudAppNavigation`、`CloudAppPanel`、`CloudAppActionSheet` 与 `CloudAppConfirmDialog`。

### 新增原生 UI 原语 SOP

后续新增原语（如 `SearchBar`、`Picker`、`Toast`）时按以下四步推进：

1. 在 `YunLeFun/design` 更新 `native-spec.ts`（限制常量与原子能力位）和 `native-protocol.schema.json`。
2. 在 `test/fixtures/native-protocol-contract.json` 补充合法与越界 / 非法向量。
3. 前端封装 `YlfNative*` 组件（支持浏览器与 SSR 优雅降级、按能力位原子回退）；iOS 端实现严格校验的模型与呈现器，并在 `WebViewController.nativeCapabilities(from:trusted:)` 中按来源授信返回对应能力位。
4. 双端使用同一批夹具通过 Vitest 与 XCTest，确认无字段漂移、无敏感数据透传且跳转时自动清理。

### 语义化布局与触控边界

固定在视口边缘的栏使用 `placement: 'top' | 'bottom'`，必须显式协商 `native.bar.placement` 和对应类型。原有 `frame` 仍适用于需要对齐 DOM 的栏，两者互斥。每个栏独立使用一个 `UIHostingController`。iOS 根据 WebView 的安全区排布，换行、旋转和面板避让均不需要 JS 报告位置，空白区域继续由网页处理触控。切换选中项时保留没有变化的栏和手势。

`home` 把导航、默认户型的固定房间栏和分区灯光交给支持的宿主。Web 负责 3D 场景、实时热点、摇杆、图文选房、编辑和真实设备确认。新应用优先复用 `@yunlefun/vue` 的默认 Web 回退，已有独立 Web 设计时可使用 `headless` 并逐个检查组件的 `native` 回执。

### 零坐标浮层生命周期约束

`CloudAppOverlayPresenter`（`apps/ios/YunleFun/WebRuntime/CloudAppOverlay.swift`）管理 `UIAlertController(.actionSheet / .alert)`：

- **单活约束**：同一 `WebViewController` 同一时刻最多呈现一个浮层；已有弹窗时新请求返回 `"busy"`，避免叠加遮挡。
- **iPad 兼容**：`.actionSheet` 配置 `popoverPresentationController` 底部居中锚点，防止 iPad 崩溃。
- **一次性回调与自动取消**：无论是用户点击、系统取消，还是 `didStartProvisionalNavigation` / `didCommit` / `webViewWebContentProcessDidTerminate` / `cancelPendingAuthorizations()`，都自动关闭浮层且确保 reply 仅触发一次。
