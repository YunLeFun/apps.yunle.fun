# 云乐坊 · 原生 iOS

SwiftUI 主壳，系统组件优先，云应用复用现有 UIKit / WKWebView 运行时。使用最新 SDK 编译，最低部署版本暂为 iOS 16.0；同时支持 iPhone 和 iPad。完整目标见 [原生改造 Goal](../../docs/dev/ios-native-migration.md) 和 [原生 UI 规范](../../docs/ui/ios-native.md)。

2026-10-17 的功能测试约定以 iOS 模拟器为范围；真机安装与 TestFlight 按后续明确的发布请求分别执行，已有记录保留其实际验收边界。一次安装成功不代表完整硬件、账号或升级矩阵通过。

## 开发

2026-10-26 上传前候选 **0.2.0 (3)** 已完成标准 iPhone 本地回归、正式签名、合并隐私报告及 Apple IPA 零错误校验，尚未上传分发。三账号及正式同步已重跑通过；Sandbox 支付服务和硬件矩阵仍待验；iOS 27.1 Duo 专项复测失败，完整上传前回归尚未通过。当前结论见[候选验收](../../docs/dev/testflight-preflight-20261026.md)，较早段落保留历史边界。

日常 TestFlight 更新见[原生发布流程](../../docs/dev/testflight.md)，Codex 通过 [ios-deploy](../../.agents/skills/ios-deploy/SKILL.md) 调用 [YunYouJun/ai 的共用 ios-testflight](https://github.com/YunYouJun/ai/blob/main/skills/ios-testflight/SKILL.md)。默认复用 ASC CLI，项目参数和导出配置留在本仓库。

提交的 `YunleFun.xcodeproj` 可直接用 Xcode 打开。修改 `project.yml` 后用 XcodeGen 重新生成；首次实施使用 XcodeGen 2.46.0 与 Xcode 27.0。

```sh
cd apps/ios
xcodegen generate
open YunleFun.xcodeproj
```

选择 `YunleFun` Scheme 与本机可用的 iPhone / iPad 模拟器运行。Debug 使用 `fun.yunle.apps.native-dev`，可与旧版同时安装；Release 使用现有正式标识 `fun.yunle.apps`。尚未完成升级迁移和完整回归前，不将开发版本覆盖安装到正式用户设备。

无需 CocoaPods、Capacitor runtime 或打包 Nuxt 来启动原生客户端。SVG 图标通过 Swift Package Manager 引入固定版本 SwiftDraw 0.29.0；首次构建需解析依赖，具体修订由 Package.resolved 锁定。共享 WebView、图片 / 授权辅助代码和品牌资源现位于 `YunleFun/WebRuntime` 与 `YunleFun/Resources/BrandAssets.xcassets`；旧 Capacitor iOS 工程与 CAPPlugin 桥接已退役。原生宿主通过页面工厂提供 SwiftUI 详情与开发者作品页。

命令行编译：

```sh
xcodebuild -project YunleFun.xcodeproj -scheme YunleFun \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

测试时使用 Xcode 的 Product → Test，或将下例 UUID 替换为 `xcrun simctl list devices available` 中本机可用模拟器的 UUID：

```sh
xcodebuild -project YunleFun.xcodeproj -scheme YunleFun \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- \
  -parallel-testing-enabled NO test
```

测试包含实际 Keychain 读写，模拟器构建必须保留本地 ad-hoc 签名；完全关闭签名会使 Keychain 返回权限错误。该命令不上传构建，也不需要分发证书。

键盘 UI 专项要求实际软件键盘可见。优先使用与 CI 一样的新建隔离测试模拟器；在 Device Hub 中连接了模拟硬件键盘的设备上，需要先切换到软件键盘模式。专项会核对键盘按键、屏幕范围、导航栏收起按钮及实际点击，不会将硬件键盘模式下隐藏的软件键盘算作通过。实现与失败记录见[键盘验证](../../docs/dev/ios-keyboard-layout-diagnostics.md)。

原生自动检查使用 `.github/workflows/ios.yml`：官方 `xcode-27` 预览 runner 上固定 Xcode 27.0，解析锁定包、新建 iOS 27 模拟器、运行日常测试并编译 Release 模拟器产物。它不注入线上账号或签名凭据，也不发布构建。公开仓库决定与实际运行记录见 [CI 与开源调研](../../docs/dev/ios-ci-and-open-source.md)。

真机使用独立 Benchmark 标识与开发签名，不沿用模拟器的 ad-hoc 签名参数。2026-10-17 已完成 iPhone 15 Pro / iOS 26.6.1 的签名、安装、原生启动和本地 Release 归档；USB 上的四 Tab、云空调截图就绪 / 会话、AI 春联访客取消均已分次通过。四 Tab 系统审计仍有对比度失败，完整设备 / 账号验收继续待办；复现方式与证据边界见[真机验证](../../docs/dev/ios-device-validation.md)。

### 设置类图标

设置类入口统一使用 [YunleSupportUI](https://github.com/YunLeFun/ylf/tree/main/packages/apple-support) 的 `SettingsRowLabel` 和 `SettingsIconBadge`，个人中心使用 `.shortcut`。优先选用最低支持系统可用的 SF Symbols。品牌、应用图标和用户头像沿用各自素材。

字形留白、圆角、受光和像素回归测试由上游统一维护。调整样式时先更新上游，再锁定已验证的提交。运行 `YunleFunTests/SettingsIconTests` 查看个人中心深浅色渲染附件。

## 当前能力与缺口

系统图片分享菜单新增「云乐坊」入口，打开「反馈给云乐坊」表单，支持从截图预览或照片发起访客私密反馈，主 App 保留工单入口；TestFlight 安装优先引导官方反馈。扩展与主 App 的共享容器、账号边界、验证结果和上线前的签名 / 后端条件见[系统分享反馈](../../docs/dev/ios-share-feedback.md)。

另有按需运行的 `YunleFunBenchmarks` Scheme，使用 release 优化和独立的 `fun.yunle.apps.benchmark-dev` 标识，包含四 Tab、真实云空调旅程与显式启用的启动测量。测量条件、环境变量、结果导出和首轮原始数据见 [性能基线](../../docs/dev/ios-performance-baseline.md)。它要求独立访客测试环境，不包含在日常单元测试 Scheme 中；模拟器和真机分别记录结果。

同一 Benchmark Scheme 提供显式启用的系统辅助功能审计，检查四个 Tab 在标准和最大辅助字号下的当前可见区域。使用 iOS 17 起的 Apple Audit API，不过滤报告的问题；执行方式、失败记录与覆盖边界见[辅助功能审计](../../docs/dev/ios-accessibility-audits.md)。

另有使用 iOS 27 公开 VoiceOver Service 的显式访客旅程，实际检查顺序朗读、双击导航、弹层取消、返回焦点和内容可见性。标准 / 最大辅助字号分别运行，清理阶段恢复系统状态；执行方式与真实覆盖见[VoiceOver 验证](../../docs/dev/ios-voiceover-validation.md)。它不替代系统审计或真机完整验收。

已实现真实公开目录读取、原生分类 / 本地搜索、详情、免费公开应用获取到本地云居、排序 / 移除、最近使用与系统外观设置。使用现有运行时管理打开 / 收起 / 会话恢复 / 结束，仍需按真实网页内容逐项验证。邀请、会员与付费条件不会被当作免费公开应用绕过。

已接入官方 CloudBase Auth HTTP 协议：手机号 / 邮箱验证码登录或注册、密码登录、图片验证、资料读取 / 编辑、刷新、退出与本机多账号。原生登录、账号管理和资料表单使用系统组件。凭据与设备标识保存在 Keychain；刷新请求合并，账号切换先清空旧数据投影、结束运行会话并清理现有允许名单内的身份 Cookie。云居本地文件按账号分开，访客数据不自动并入账号。

认证已通过协议 / 竞态测试、真实模拟器 Keychain 与访客 UI 检查；另在 iOS 27 使用三个受管合成账号完成真实密码登录、强制刷新、多账号切换、Keychain 恢复、钱包 / 流水读取及远端退出。验证码、防护、资料写入及真机仍待验；2026-10-17 新系统导航容器下的 AI 春联原生密码登录、再次授权、网页同一身份 / 零余额与两端退出已通过，详见[真实 SSO 复验](../../docs/dev/ios-runtime-navigation.md#新导航容器真实-sso-复验-2026-10-17)。日常 Scheme 覆盖目录、持久化、认证、同步协议、宿主授权、评价 / 举报、迟到响应、冲突恢复、身份边界及旧版导入；实际结果以各功能验证文档为准。UI 旅程要求独立的访客测试模拟器，不会替开发者退出真实账号；只运行单元测试可添加 `-only-testing:YunleFunTests`。

宿主不再向网页或外部应用签发授权码。原生登录使用认证中心的系统浏览器授权码流程和 PKCE，网页应用独立登录。

已实现云居离线模型、同步服务、同步设置、版本比较与常用应用管理，对应同仓库新增 GET / PUT `/api/home-screen`。生产接口尚未部署，当前生产路径返回 HTML 首页，原生会拒绝将其视为成功。完整协议、历史文档保留方式和旧 SDK 并发限制见 [同步契约](../../docs/dev/ios-home-sync.md)。本地完整服务与已部署的 EdgeOne 分支预览均已通过受管账号真实同步、不可达请求后的磁盘恢复、独立本地客户端冲突和账号切换；本地服务的系统确认框实际点击也已验证。预览保留平台访问保护，由独立测试会话携带短期访问 Cookie；正式端点、跨硬件和覆盖升级仍待验。

原生评价 / 举报页面与协议已实现，真实公开读取和访客取消已验证；真实写入 / 审核 / 个人记录仍待联调，详见[评价与举报](../../docs/dev/ios-community.md)。个人工坊的原生创建 / 设置 / 坊客管理 / 加入 / 离开 / 二维码分享已接入协议，访客入口已验证；真实写入和私有工坊内容仍待联调，详见[个人工坊](../../docs/dev/ios-workshops.md)。原生相机 / 相册扫码与应用 / 工坊链接接收已实现，iOS 27 / 18.6 的相册识别和 URL 接收已验证，硬件相机及正式 Universal Link 分发待验，详见[扫码与链接](../../docs/dev/ios-scanner.md)。应用管理与发布已有原生列表 / 编辑、版本保存、市场投稿、下架、图标上传协议和分账号本机草稿；真实写入与私有预览仍待联调，详见[应用管理与发布](../../docs/dev/ios-publishing.md)。原生图标已支持当前公开云图标解析、深色变体、独立 SVG 与有界缓存，真实 SVG 在 iOS 27 / 18.6 验证通过；全目录检查仍有 2 个远端 404，详见[图标资产](../../docs/dev/ios-icon-assets.md)。钱包 / 会员、账户 HTTP 与原生 StoreKit 2 购买 / 归属 / 恢复流程已接入；iOS 27 / 18.6 的实际本地 StoreKit 测试与访客旅程通过，iOS 27 三个受管账号的真实钱包与流水读取通过，Sandbox 尚未验收，见[钱包与会员](../../docs/dev/ios-wallet.md)。原生应用获取新增统一条件页、云币确认及服务端核价 / 已购查询，接口已进入受限分支预览，正式域名与真实账号购买和使用待联调，见[应用获取](../../docs/dev/ios-acquisition.md)。云同步与发布的真实账号闭环、付费应用获取验收、Sandbox、完整图标资产验收、其余深链及旧版数据导入尚未完成。寻乐当前从真实目录展示官方和公开作品，没有把目录顺序冒充编辑推荐或热门榜单。

最新系统的 Tab、导航、搜索、表单和菜单采用系统视觉。独立原生 WebRuntime 已使用 UINavigationController / 系统标题菜单和导航项，更多操作由 SwiftUI 列表与弹层提供；多层弹窗清理、连续切换和会话复用已有回归。完整 VoiceOver、iPad、最低系统、真机与性能仍待验，见[运行时导航](../../docs/dev/ios-runtime-navigation.md)。正式签名、隐私声明、构建号与发布材料在候选版本阶段统一核验；当前不上传或提审。

云居空态会显示同步进度、失败重试、冲突入口与首次未读取提示，保留用户同步偏好；移除最后安装项后，暂停会话仍可由主页面“正在运行”恢复，添加引导继续可用。状态截图、真实网页旅程与未完成验证见[云居状态反馈](../../docs/dev/ios-home-state-feedback.md)。

应用详情在辅助字号下让图标与名称上下排列，获取 / 试用按钮按实际宽度使用系统横排或纵排。保留完整内容、动态字体、状态和原操作，窄窗口的浅深色样例与真机大字号截图见[详情动态字号](../../docs/dev/ios-detail-accessibility.md)。

旧版导入原型已接入“我 → 设置 → 旧版数据导入”。它读取明确的本地数据键、准备受限副本，并在用户确认目标后备份和替换当前云居；不导入旧凭据，不根据本机缓存授予会员或购买权益。导入有目标绑定、身份代次与摘要保护，未知应用引用继续保留。对应单元、实际 WebKit 同源读取和合成访客 UI 确认 / 重启旅程已建立；正式旧版覆盖升级、其余设置与历史格式仍未完成，见[升级导入](../../docs/dev/ios-upgrade-migration.md)。

“设置 → 云居备份”可预览并恢复当前账号 / 访客的本机副本，恢复前保留当前版本，可选是否恢复云居设置。日常回归、合成访客实际取消 / 恢复 / 重启 / 找回原布局均已验证；另有固定受管账号在本地完整服务连接真实 CloudBase 的恢复上传、更新冲突、账号隔离和还原证据，原生详情 / 系统恢复确认也已实际点击。它们不替代正式域名、跨硬件、进程重启和覆盖升级，显式复测条件见[备份与恢复](../../docs/dev/ios-home-backups.md)。

本地内购验证使用独立 `YunleFunStoreKitValidation` Scheme，显式绑定测试配置；它的交易只完成本地清理，不调用线上发放。日常 `YunleFun` / `YunleFunBenchmarks` 及 Release 归档不启用该配置。实际 StoreKit 本地购买和已完成非续期会员恢复在 iOS 27 / 18.6 各 2 项通过，不能替代 Sandbox。测试命令和接口范围见[钱包与会员](../../docs/dev/ios-wallet.md)。

原生 AI 助手已接入现有 Agent，使用原生 SSE / Markdown / 应用卡片，包含会员门控、停止 / 重试、登录取消与身份隔离。iOS 27 受管会员号真实请求通过；现有服务是应用检索，不新增通用大模型。Agent 账户鉴权、次数事务与公开目录加固尚未部署。受管账号输入与真实联调的显式运行要求见[原生助手与受管账号验证](../../docs/dev/ios-assistant.md)，测试凭据必须留在仓库外安全文件中。

键盘布局另有显式启用的 KeyboardLayoutDiagnostics，当前 iOS 27 的 UIKit Sheet / SwiftUI keyboard toolbar 组合仍有可复现告警（1 通过 / 2 失败）。它不属于日常功能验收；未启用时跳过不表示修复。现有 Sheet 与键盘完成操作保留，候选底部工具栏因遮挡已撤回，见[诊断与复测入口](../../docs/dev/ios-keyboard-layout-diagnostics.md)。

原生云应用已接入按需下载缓存、更新和单个 / 全部清理，入口位于应用详情、运行时更多菜单及设置。自动更新默认关闭，可在设置开启；开启后默认仅 Wi-Fi 静默下载、下次重新打开生效，失败保留旧缓存。公开免费市场版本保存首页与已加载资源；iOS 17 及以上的管理后台和支持中心只预下载公共静态资源，页面、登录和接口仍在线请求，删除资源缓存保留网站登录与本地使用数据。详见[应用下载缓存](../../docs/dev/ios-application-cache.md)。

### 账号与安全

「我 → 账号与安全」使用系统认证窗口进行一次性身份验证，返回后由 SwiftUI 表单管理手机号、邮箱、密码、通行密钥、登录会话、第三方关联和注销申请。身份服务需先登记 `apps-ios-contacts` 和 `apps-ios-security`，详见 API 仓库 `docs/services/auth.md`。普通登录不申请写入注销的权限。

正式包使用微信 OpenSDK。Apple 绑定需正式包的 App ID 和描述文件启用 Sign in with Apple，构建时传入 `YUNLE_APPLE_LINK=YES` 选择含该权限的签名配置。服务端开关与设备支持均满足后才能发起绑定。通行密钥使用 `webcredentials:auth.yunle.fun`，与 Apple 账号绑定独立。

发布前用隔离账号和真机验证验证码收取、切换账号、授权取消、系统通行密钥、第三方授权回调和退出会话。注销申请及撤销应使用专用可恢复测试账号。
