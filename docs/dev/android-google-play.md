# 云乐坊 Google Play 首发

| 项目               | 首发配置                                                                     |
| ------------------ | ---------------------------------------------------------------------------- |
| 应用名称           | 云乐坊                                                                       |
| Android 包名       | `fun.yunle.apps`                                                             |
| 版本               | `0.1.0`，`versionCode=1`                                                     |
| 设备兼容性         | Android 8.0 起，目标 API 36                                                  |
| 默认商店语言       | 简体中文                                                                     |
| 应用类型和分类建议 | 应用，效率                                                                   |
| 下载价格           | 免费                                                                         |
| 支持邮箱           | `i@yunle.fun`                                                                |
| 支持网站           | <https://support.yunle.fun/>                                                 |
| 隐私政策           | <https://www.yunle.fun/docs/privacy-policy>                                  |
| 网页账号注销入口   | <https://www.yunle.fun/docs/account-deletion>，随官网的 Android 隐私更新发布 |

## 商店文案

**简短说明**

在工坊发现云应用，把常用工具收进云居。扫码打开链接，体验精选小游戏。

**完整说明**

云乐坊是一个用来发现和整理云应用的工作台。

- 在工坊按分类或关键词查找云应用，查看应用详情和社区评价。
- 把常用应用收进云居，整理文件夹、常用栏和最近使用记录。登录后可同步云居布局。
- 在寻乐探索小游戏，也可以通过房间号与好友会合。
- 扫描二维码或选择图片识别链接。遇到想分享的应用，可以生成应用海报。
- 在支持中心提交问题和查阅反馈进度。

**版本说明**

云乐坊 Android 首发。可以在工坊发现云应用，在云居整理常用工具，到寻乐体验小游戏。支持扫码、选图识别链接及生成分享海报。

## 签名与首个测试版本

- AAB 使用 `play-upload` 签名。Play App Signing 选择从 Java 密钥库导入 `app-signing`，方便同包名在其他渠道分发时延续同一个签名身份。Play Console 会提供 PEPK 工具和加密公钥，使用该页面生成的参数导出加密后的签名密钥。
- Play 上传证书 SHA-256 为 `5C:17:9E:47:EA:2B:D1:1E:7E:E2:38:BC:C6:03:EC:3F:8E:BF:91:CA:CC:BD:EB:F6:0C:CD:3B:62:A0:A0:0D:87`。
- Play 分发证书 SHA-256 应为 `75:51:09:C6:DA:29:87:AE:00:25:A7:60:5A:8A:1D:50:A5:61:D5:EA:B1:2F:E5:FD:B5:4A:60:9D:3C:D9:FB:E8`。启用签名后以 Console 的应用签名证书和 Play 生成的 APK 实测结果为准。
- 证书、公钥和 SHA-256 可以用于网站声明。私钥文件保存在本机 `~/Library/Application Support/YunLeFun/AndroidSigning`，密码在 macOS 钥匙串 `fun.yunle.apps.android.signing` 服务下。为密钥和密码建立可恢复的安全备份。
- 创建内部测试版本后验证 Play 安装、登录、云居同步、已有权益、扫码和 App Links。若开发者账号为 2023 年 11 月 13 日后创建的个人账号，申请正式发布权限前须有至少 12 名测试人员连续加入封闭测试 14 天。

[Play App Signing](https://developer.android.com/studio/publish/app-signing) · [Target API](https://support.google.com/googleplay/android-developer/answer/11926878) · [新个人账号测试要求](https://support.google.com/googleplay/android-developer/answer/14151465)

## 应用内容表单草案

| 项目               | 填写依据                                                                                                                                                                       |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 应用访问权限       | 访客可浏览公开工坊及部分应用。登录后可访问云居同步、个人工坊、评论及反馈记录等。提供一个专用低权限审核账号与可重复登录的密码；如需审核会员专享功能，补充对应账号或使用说明。   |
| 数字权益           | Play 构建可查看余额、历史与既有权限，并使用既有权益。原生充值、开通会员、云币付费解锁已关闭。提审前检查样例云应用和联机大厅内嵌页面中的购买或外部结账引导。                    |
| 广告               | Android 工程未集成广告 SDK。以提审包能访问的云应用页面是否展示广告核准后台选项。                                                                                               |
| 用户生成内容       | 工坊、应用资料、评价为用户生成内容。审核说明应覆盖条款、举报应用与评价、举报开发者与评价作者、屏蔽作者、工坊举报和支持中心的处理流程。核查联机游戏和入驻云应用各自的用户互动。 |
| AI 生成内容        | 「AI 找应用」支持从单条已完成的 AI 回复发起举报。用户在支持中心核对后提交。                                                                                                    |
| 内容分级和目标受众 | 按 IARC 问卷披露用户生成内容、联机互动、涉及的游戏内容和访问限制。根据实际目标受众填写年龄段。                                                                                 |
| 账号删除           | App 中打开「我 → 账号管理 → 申请注销云乐坊账号」。官网独立注销说明可从浏览器直接访问，列明提交路径、30 天冷静期与法定保留。验证集成时使用专用可注销测试账号。                  |

审核账号登录路径为「我 → 登录 → 密码」。验证人员可通过「工坊」浏览、搜索、打开应用详情和社区评价，再通过「我 → 隐私与权限」检查隐私政策、系统相机权限和撤回路径。

[Play 付款政策](https://support.google.com/googleplay/android-developer/answer/10281818) · [发布应用](https://support.google.com/googleplay/android-developer/answer/9859751) · [用户生成内容](https://support.google.com/googleplay/android-developer/answer/9876937) · [开发者政策](https://support.google.com/googleplay/android-developer/answer/18265346) · [账号删除要求](https://support.google.com/googleplay/android-developer/answer/13327111)

## Data safety 填写依据

根据 Android App、腾讯云服务、支持工单和 App 运营方控制的 WebView 内容核准字段与用途。第三方云应用中受开发者控制的数据流也需逐例核查。

| 数据类型                                | Android 场景                                           | 用途                       |
| --------------------------------------- | ------------------------------------------------------ | -------------------------- |
| 电子邮件、手机号、用户名或昵称、用户 ID | 注册、登录、资料、授权                                 | 账号管理、认证与安全       |
| 设备或其他 ID                           | CloudBase 账号请求使用应用随机生成的设备标识           | 登录安全和会话管理         |
| 应用互动和其他使用数据                  | 云居安装、使用记录、偏好、搜索与可选云同步             | 履行功能、恢复设置         |
| 其他用户生成内容                        | 应用和工坊资料、评价、举报、AI 提示词和反馈文字        | 公开发布、审核、回复、支持 |
| 照片                                    | 用户主动提交的反馈截图、资料头像和应用图标             | 用户要求的发布、资料及工单 |
| 购买历史                                | 查询现有会员、云币流水、历史订单和已购权益             | 实现权益、对账、支持       |
| 诊断数据及其他应用性能数据              | 用户选择并确认上传的日志、App 版本、设备信息、运维数据 | 定位故障与处理工单         |

相机扫码和系统选择器选图扫码在本机完成。Android App 使用 HTTPS 传输，支持账号和关联个人信息删除请求。将日志上传、头像、诊断和选填资料标记为相应功能的用户自愿提供项，逐项核对第三方处理和用户发起传输在表单中的定义。

[Data safety 定义和填写说明](https://support.google.com/googleplay/android-developer/answer/10787469)

## 线上复验

- 发布 `apps.yunle.fun` 的 `assetlinks.json`、评价作者屏蔽标识及其 API，并发布 `www.yunle.fun` 的 `assetlinks.json`、Android 隐私更新、服务协议与账号注销说明。
- 对两个域分别确认 `/.well-known/assetlinks.json` 返回 HTTP 200、JSON 内容类型和正确的包名及应用签名证书，且无重定向。
- 安装 Play 测试轨道的版本后，运行 `adb shell pm verify-app-links --re-verify fun.yunle.apps`，再用 `adb shell pm get-app-links fun.yunle.apps` 核对两个域均已验证。实点应用详情、个人工坊、开发者主页和网页授权回调。
- 使用 Play Console 预发布报告覆盖真实 16 KB 设备和首发设备覆盖。核查 AAB、手机截图、分级、国家或地区、审核账号和表单后再送审。

[验证 Android App Links](https://developer.android.com/training/app-links/verify-android-applinks) · [16 KB 页大小](https://developer.android.com/guide/practices/page-sizes) · [商店素材要求](https://support.google.com/googleplay/android-developer/answer/9866151)
