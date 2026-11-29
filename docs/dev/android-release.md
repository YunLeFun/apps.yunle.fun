# Android 发布构建

Android Release 使用已登记的长期密钥签名。Google Play 首发的 AAB 用上传密钥签名，Play 分发 APK
时使用应用签名密钥。两把密钥及密码由发布人保管，仓库只保存环境变量接入逻辑。
Google Play 的签名接入和提交材料见 [Google Play 首发](./android-google-play.md)。

## 必需环境变量

```bash
export YUNLEFUN_ANDROID_VERSION_CODE='<integer greater than the published build>'
export YUNLEFUN_ANDROID_RELEASE_STORE_FILE='/absolute/path/to/yunlefun-upload.jks'
export YUNLEFUN_ANDROID_RELEASE_STORE_PASSWORD='<store password>'
export YUNLEFUN_ANDROID_RELEASE_KEY_ALIAS='<key alias>'
export YUNLEFUN_ANDROID_RELEASE_KEY_PASSWORD='<key password>'
export YUNLEFUN_ANDROID_RELEASE_CERT_SHA256='<pinned upload certificate SHA-256 fingerprint>'
```

`YUNLEFUN_ANDROID_CHANNEL` 默认为 `play`。Play 构建可使用已有数字权益，并关闭外部充值及云币解锁。
`direct` 用于独立分发构建，保留原有购买流程。首发版本的 `versionCode` 为 `1`。

`versionName` 自动读取 `apps/android/version.properties`；`versionCode` 必须是正整数，并且需要高于应用商店
中已发布的构建。四个签名变量必须同时提供；发布脚本还要求固定的证书 SHA-256 指纹，并在构建前核对
keystore、构建后核对 APK，防止误用另一把 upload key。只设置部分签名变量，或在完全未配置时直接运行
Release 打包任务，Gradle 都会立即失败，避免误产出未签名的候选包。
密码只放在本机安全存储或 CI Secrets 中，不写入 `gradle.properties`、shell history 或仓库文件。

## 构建与验签

```bash
# 从仓库根执行
pnpm build:android:release
```

脚本执行 Release 单测、Lint 和 APK/AAB 构建，再核对两份签名、APK 的 16 KB ZIP 对齐和 SHA-256 文件摘要。需要 JDK 21、Android SDK 36 和支持 `-P 16` 的 Android Build Tools。未配置签名时可运行 Debug 验证，Debug 包名为 `fun.yunle.apps.debug`。

首次正式分发或替换旧包前先查包名、签名、旧分发渠道、版本号和本地数据。用应用签名密钥签署的包或 Play 测试轨道验收隐私同意、登录、云居同步、权益、扫码与链接。旧版覆盖升级单独使用同包名、同签名的新旧包验证。

新版保留旧壳的默认 WebView 存储供回退。云应用使用按账号和应用隔离的存储，不会自动导入旧壳数据。如果设备的 WebView 不支持隔离，或无法打开相应存储，应用内会停止加载，用户可更新 Android System WebView 或返回目录。

验签后的默认产物：

- `apps/android/app/build/outputs/apk/release/app-release.apk`
- `apps/android/app/build/outputs/bundle/release/app-release.aab`

Play 上传使用 AAB。首次接入 Play 应用签名后，用 Play 生成的 APK 核对实际应用签名指纹和 App Links。
