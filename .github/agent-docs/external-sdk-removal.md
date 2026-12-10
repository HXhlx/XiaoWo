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

随之删除：`app/scripts/install_release_firebase_config.sh` 与它的测试（`app/scripts/install_release_firebase_config_test.sh`）、
`app/setup/release-firebase/`、`app/setup/prebuilt/` 里的 `firebase_options` / `google-services` / `GoogleService-Info` 配置，以及 `app/test.sh` 里的 Firebase 引导段。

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
`com.google.android.play` 已归零。`com.google.android.gms`、`com.google.android.datatransport`、
`com.google.firebase.encoders` 仍有，但来自仍在用的产品功能依赖——`geolocator` 拉
`play-services-location`，`in_app_purchase_android` 拉 `com.android.billingclient:billing` →
`datatransport` + `firebase-encoders`。这些不是被删的 SDK 集成，属机主裁定的范围，未自删。

## 本机验不了的项

iOS 构建（本机无 iOS 工具链）、桌面端（`desktop/macos` 仍用 Firebase+PostHog SPM 包、
`desktop/windows` 仍用 `firebase` npm 包——本阶段只查不改，记录在案）。真机升级测试由后续阶段补。