# omi Android 本地分支部署状态

- 设备：4d618bfd（24127RK2CC）
- 包名：`com.friend.ios.dev`
- 构建：dev + local_dev + `OMI_LOCAL_FORK=true`
- 后端：`http://127.0.0.1:8100/`（adb reverse）
- Auth 模拟器：`127.0.0.1.nip.io:9199`（adb reverse；Firebase Android SDK 会把 `127.0.0.1` 映射到 `10.0.2.2`，所以用 nip.io 绕过）
- 反向端口：`adb -s 4d618bfd reverse tcp:8100 tcp:8100`、`tcp:9199 tcp:9199`
- APK：`third_party/omi/app/build/app/outputs/flutter-apk/app-dev-release.apk`
- 验收：
  - A1 首启无登录，自动进入引导：通过
  - A2 引导无付费墙：通过
  - A3 设置无账号/套餐/推荐/集成/Agent：通过
  - A4 设置搜索无隐藏入口：通过（`account` 无结果；单元测试覆盖隐藏集合）
  - A5 无退出登录/删除账号：通过
  - A6 首页无更新弹窗、无迁移围栏：通过
  - A7 设备/录音/语音/通知/隐私/记忆/目标入口存在：通过
  - A8 无本地会话时显示重试页，不显示登录：通过（重建前首启失败截图）
  - A9 默认构建（未传 `OMI_LOCAL_FORK`）测试：通过（18/18）
- 备注：冷启动时如果 Firebase 已缓存 `local-dev-user`，后端不可达也直接进首页；只有无缓存会话时才走重试页。
