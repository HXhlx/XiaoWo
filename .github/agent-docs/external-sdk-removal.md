# 移除外部 SDK 与本地身份（2026-12-10）

机主 2026-12-10 的决定：APP 备案声明「不使用外部 SDK」，而应用此前仍带 Firebase、
Google/Apple 登录、Intercom、PostHog 与 `in_app_review`（后者会带进 Google Play Core）。
本文件记录移除了什么、本地身份怎么工作，供后续 agent 参考；产品行为与上线节奏以
`docs/test-plans/2026-12-07-phase1-test-refresh.md` §10 为准。

## 移除了什么

| 类别 | Dart 包 | 原生 / 构建 |
|---|---|---|
| Firebase | `firebase_core`、`firebase_auth`、`firebase_messaging`、`firebase_crashlytics`（含只为其留的 `*_platform_interface` 覆盖） | `com.google.gms.google-services`、`com.google.firebase.crashlytics` Gradle 插件；`google-services.json`；`firebase_options_*.dart`（gitignore，工作树保留，不提交） |
| 登录 | `google_sign_in`（含 `google_sign_in_ios`）、`sign_in_with_apple` | iOS 对应配置 |
| 客服 | `intercom_flutter` | `io.intercom.android:intercom-sdk`（Maven） |
| 统计 | `posthog_flutter` | `posthog-android`（Maven）、`AndroidManifest` 的 `AUTO_INIT` |
| 应用内评分 | `in_app_review`（带进 Play Core `com.google.android.play`） | — |

随之删除：已删的 install_release_firebase_config 脚本与它的测试、`app/setup/release-firebase/`、`app/setup/prebuilt/` 里的 `firebase_options` / `google-services` / `GoogleService-Info` 配置，以及 `app/test.sh` 里的 Firebase 引导段。

## 改成什么

- **崩溃 / 统计**：`app/lib/utils/debugging/crashlytics_manager.dart` 的 `CrashlyticsManager` 与
  `app/lib/utils/analytics/adapters/posthog_adapter.dart` 里的 `LocalLogAnalyticsAdapter` 只写本机
  `DebugLogManager`（事件、身份、flag 全在本机）；接口族 `AnalyticsAdapter` / `AnalyticsDeliveryAdapter` /
  `AnalyticsIdentityAdapter` 不变，调用点不动。现有本地遥测（`ClientTelemetry`）保留。
- **客服**：`IntercomManager` 变空实现，所有 messenger 入口隐藏（不留点了没反应的按钮）。
- **推送**：FCM 换成 `app/lib/services/notifications/notification_service_local.dart`（本地通知）。
- **应用内评分**：`AppReviewService`/`ReviewReadingMoment`/`AppReviewPrompt` 及只在评分弹窗用的
  ARB 文字全删；读完对话/日报的评分触发一并删除。

## 本地身份怎么工作

小蜗构建（`OMI_LOCAL_FORK=true`、`OMI_EMBEDDED_BACKEND=true`）用应用自己的本地身份替掉
FirebaseAuth，uid 始终是 `local-dev-user`（`app/lib/env/local_fork.dart`）。

- 接缝 `AuthTokenGateway`（`app/lib/services/auth/auth_token_result.dart`）：内置后端装上不走网络的
  `_StaticTokenGateway`；普通构建用 `_LocalTokenGateway` 读 `SharedPreferencesUtil().uid` 与
  `authToken`。`AuthTokenTerminalException` 表示刷新终态失败。
- `AuthService`（`app/lib/services/auth_service.dart`）公开 API 与 `AuthUserSnapshot` 保持不变，HTTP 层零改动；
  `signInWithLocalDevToken(uid: 'local-dev-user')` 走本地身份。启动时 `app/lib/main.dart` 调
  `ensureLocalForkSignedIn`（`app/lib/env/local_fork_auth.dart`）绑定这一个 principal，再由
  `resolveStartupAuth` 取 token。
- `AuthenticationProvider` 读 `AuthService.instance.currentUser`，监听 `sessionGenerationEvents`；
  `SiriIntegration` 用 `AuthUserSnapshot`/`RefreshedAuthToken` 取代 Firebase `User`/`IdTokenResult`。
- 升级后 uid 仍是 `local-dev-user`，不出登录页、不重走引导，对话/WAL/记忆/设置/模型都在。

## 验证残留

APK 扫描（`apkanalyzer dex packages --defined-only`）：`io.intercom`、`com.posthog`、
`com.google.android.play`、`com.google.android.gms`、`com.google.android.datatransport`、
`com.google.firebase`、`com.android.billingclient` 已全部归零。剩余 `com.google.*`
（`com.google.android.material`、`com.google.common`(Guava)、`com.google.crypto.tink`、
`com.google.code.gson`）是 AndroidX/安全库代码（material+guava 来自
`awesome_notifications`/`me.carda:AndroidAwnCore`，tink+gson 来自
`flutter_secure_storage`→`androidx.security:security-crypto`），不发任何外部服务请求。

X2 阶段（2026-12-11 机主决定）把最后两个带进 Google 组件的产品依赖也换掉了：
- **定位**：`geolocator`（拉 `play-services-location`）改为自写前台 `LocationManager`/`CLLocationManager`
  Pigeon 通道（`app/lib/location_interface.dart` + `LocationHostApiImpl`），权限仍走既有 `permission_handler`
  流程，不加后台定位权限，拿不到位置就返回 null、不挡录音。
- **计费**：`in_app_purchase_android`（拉 `com.android.billingclient:billing`→`datatransport`+`firebase-encoders`）
  及整条购买流程（`play_billing.dart`、`pages/paywall/*`、`plans_sheet.dart`、Play 计划页、设置升级入口、
  Play 区域位、只用它的 66 个 l10n key、只为它写的测试）全部删除。小蜗构建商店本是关的（`showSubscriptionUiFor`
  对 `localFork` 恒 false）。

## 本机验不了的项

iOS 构建（本机无 iOS 工具链）：`app/ios/Runner/Location/LocationHostApiImpl.swift` 与
`LocationPigeon.g.swift`（CLLocationManager 通道）已生成并接线 `AppDelegate.swift`，但未经 Xcode
编译/运行验证；`Info.plist` 定位字符串照旧。桌面端（`desktop/macos` 仍用 Firebase+PostHog SPM、
`desktop/windows` 仍用 `firebase` npm）本阶段只查不改，记录在案。真机升级测试由后续阶段补。