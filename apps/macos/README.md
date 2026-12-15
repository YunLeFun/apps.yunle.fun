# 云乐坊 · 原生 macOS

SwiftUI 主界面、AppKit 网页弹窗、WKWebView 云应用容器，最低 macOS 14。Windows / Linux 继续使用 `apps/desktop` 的 Electron；过渡期 Electron 的 macOS 构建也继续保留。

## 开发

需要 macOS、Xcode 和命令行工具。仓库包含生成的 Xcode 工程；安装 XcodeGen 后，运行脚本会从 `project.yml` 自动更新工程。新增/移动源码时需要重新生成工程。

在仓库根目录执行：

```bash
pnpm dev:macos
pnpm build:macos
pnpm test:macos
./apps/macos/scripts/verify_web_persistence.sh # 两个独立进程验证网页会话恢复
# 等价入口，也支持 --verify / --debug / --logs / --telemetry
./script/build_and_run.sh
```

Codex 的 Run 按钮绑定同一脚本。它只停止本工作区的已启动应用，构建并启动 `apps/macos/build/YunleFunMac.app`。默认使用本地 ad-hoc 签名，安装器、Developer ID 签名、公证和正式发布尚未接入。

构建复用 `build/DerivedData` 增量缓存；每轮暂存和日志位于独占临时目录并自动清理。可用 `YLF_MAC_DERIVED_DATA` 指定另一缓存目录。常规测试结果保存在 DerivedData 的 `Logs/Test`；跨进程脚本保留 `build/validation/web-persistence` 中的小型日志与摘要，回收原始结果包。测试配置使用独立的 `fun.yunle.macos.tests-host`，不读取开发应用的账号和网页数据；仅测试宿主开放回环 HTTP 服务所需的 network.server 权限，正式应用仅允许网络客户端连接。

## 共享与平台边界

Mac 与 iOS 共享目录、账号、Keychain、网页数据隔离和 OIDC 登录实现。

为收敛共享依赖，只将 `AccountRequestBoundary` 移到 `AccountSignIn.swift`、将 `WorkshopLink` 移到 `ScanResult.swift`；行为不变。UIKit 视图和 iOS 网页控制器不进入 Mac target。目录、认证协议、账号并发和交互登录测试也共享原文件；移动端反馈、云居及移动登录倒计时测试仍只在 iOS 运行。

## 当前行为

- 目录图标与 iOS 共用运行时在线图标清单、持久清单缓存、内置快照兜底，以及 SVG / 位图解码和图片失败回退；优先应用正式图标，全部图片失败才显示 emoji。在线清单与同步命令见[原生目录图标](../../docs/dev/native-catalog-icons.md)。

- 真实公开目录、分类、本地搜索；缓存可浏览，联网确认目录后才能打开应用。邀请、会员、付费、私有作品等入口保持受限。
- 同时运行一个云应用。返回目录保留页面与表单；继续使用恢复同一 WKWebView。结束应用或切换到另一应用时，运行时移除页面，并将旧文档替换为空白页，结束原页面的脚本和计时器。数据存储对象保留到进程结束，让 WebKit 完成异步 Cookie 写盘，防止快速切换丢失刚建立的会话。目录成功刷新后撤回或改变地址的应用会关闭。
- 原生密码、手机/邮箱验证码、图片验证码登录，账号切换、退出。宿主账号凭据存于不同步的 macOS Keychain，启动时恢复并按需刷新；密码只存在登录表单内存中。
- 网页数据按宿主账号/访客、应用及 Origin 选择稳定的 WebKit 数据仓。重启后重新打开同一应用可继续使用网站保存的 Cookie / localStorage；网站服务端过期或仅会话 Cookie 的有效期仍由网站决定。不会自动保存任意页面 URL、OAuth 回调或未提交表单到磁盘。
- 切换账号关闭旧网页；退出先退役该账号的数据仓，再清理账号凭据。重新登录不会自动接管退役仓；该仓的显式恢复 UI 留待后续接入。
- 支持 HTTPS 导航、网页登录弹窗和 JavaScript 对话框；当前地址域名始终来自正在访问的网页。自定义协议、任意本地文件导航及下载不自动放行。

## 网页登录

网页应用通过自身注册的 OAuth 客户端登录。宿主不再注入授权桥，也不向网页签发登录码。账号切换时结束所有旧会话，按新账号选择网页数据仓。

## 验证

本机验证记录见 [验证记录](./validation.md)。自动测试使用合成身份与独占数据，真实 Keychain 项使用随机 service，WebKit 仓只清理本次记录的 UUID。清理失败会保留清单和精确路径以便恢复清理，不扫描或删除其他账号数据。
