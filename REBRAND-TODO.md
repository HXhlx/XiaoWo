# 小蜗品牌迁移待决项(REBRAND-TODO)

本清单汇总 omi → 小蜗 品牌迁移中全部「渠道/域名/档位等待决策」与文档-代码同步遗留。待定项在仓库文档中以「(小蜗渠道待定)」等标记出现,决策后按标记逐处回填。上游归属链接(github.com/BasedHardware/omi、docs.omi.me、help.omi.me、api.omi.me 等)按 MIT 义务与「基于 omi 二次开发」语境保留为上游参考,不属于待定范围。技术标识符(OMI_* 环境变量、omi_dev_/omi_mcp_ 前缀、包名、bundle id、路由、X-Omi-* 头等)按白名单保留,不改。

## 正式名称(已决)

- 2026-12-07 定:项目正式名称、App 备案名称均为「小蜗助手」;「小蜗」是简称。唤醒词也是「小蜗助手」。
- 备案要求 App 图标下显示的名称与备案名称一致。需按此改名的地方:Android `app_name`(`app/android/app/build.gradle`)、iOS `BUNDLE_DISPLAY_NAME`(`app/ios/Flutter/*.xcconfig`)、App 内中文文案、桌面端显示名。
- 官网(`website/`)已统一用全称;首页标题中的「小蜗小站」是网站名,不改。批量替换时注意不要产生「小蜗助手助手」。

## 渠道域名

- API 主机:代码内示例中的 `api.omi.me` 与 `api.omiapi.com`(上游生产 API)保留为上游示例;小蜗 API 域名确定后回填(原 docs 站点示例已随 docs/ 目录删除)。
- 文档站/帮助站:`docs.omi.me`、`help.omi.me` 现保留为上游参考(本 fork 不再内置文档站);小蜗自有域名待定。
- 应用商店与控制台:`app.omi.me`、`h.omi.me`(Developers 页所在);Admin/status/macos/discord/affiliate 等 `*.omi.me` 子域全部待定。
- 小蜗云(托管服务,原 Omi Cloud)域名待定;托管 MCP 端点域名待定(均由远端服务决定,本 fork 仅端侧)。

## 联系方式

- 团队邮箱(上游 team@basedhardware.com)→ 小蜗邮箱待定:README.md、CONTRIBUTING.md。
- 安全上报入口:SECURITY.md 上报渠道、CODE_OF_CONDUCT.md L64 举报渠道待定。
- 社区(Discord)渠道:小蜗暂无社区,README、app/README.md 均标注待定;上游 discord 链接已删除。

## 发布渠道

- App Store / Google Play 下载渠道待定(com.friend.ios / com.friend-app-with-wearable.ios12 包名保留)。
- macOS 桌面下载来源待定。
- Windows 桌面发布渠道待定(现沿用仓库构建产物发布)。
- npm/PyPI 各 SDK 包名(@omiai/ 等)按技术标识保留,是否另发小蜗包待定。

## 档位命名

- 「小蜗 Pro」(原 Omi Pro):文档已改;远端服务的 plan catalog 与 storefront 文案仍为 'Omi Pro',档位命名由远端服务决定。端侧仅 `app/test/fixtures/chat_at_cap_*.json`「Upgrade to Omi Pro」等 fixtures 与断言镜像远端文案,待档位定名后同批改名。
- 「小蜗云」(原 Omi Cloud)服务命名与定价页待定。
- feature-flag-registry.md 为生成文件,其中 Omi Pro / Omi Beta / Omi flag store 表述来自代码声明,随代码改名再生成。

## 文档-代码同步遗留(文档已改、代码字符串未跟)

- App 用户可见字符串:Flutter 代码/l10n 中的「Ask Omi」输入条、说话人名等未随 ux-contract 文档改;因此 app/e2e(SKILL.md、IOS_DEVICE_TESTING.md、flows/*.yaml)、app/.maestro、desktop/macos CHANGELOG 与 e2e 资产中大量「Ask Omi」「Omi device」为对当前真实 UI 的断言,须与 App 字符串同批改名,单独改文档会破坏测试。
- Siri 话术:contracts/siri/README.md 文档已改,App 实际 Siri intent 字符串需同步。
- 桌面构建标识「Omi Computer」/「Omi Beta」:BINARY_NAME、`com.omi.computer-macos*` bundle id、`Omi Computer.app` 资产名按 codemagic.yaml L1828 注释保留,统一改名须与 desktop/macos 构建脚本、Sparkle 更新标识同批;牵动 desktop/macos/CHANGELOG.json 与 changelog/releases/*.json(约 130 处历史发布说明引用)、desktop-swift-ci.yml 对 targets["Omi Computer"] 的断言。

## 代码目录去留(已决)

- 2026-11:随 omi 原生 Python 后端与独立 Dart 后端一并删除的目录:backend/、web/、plugins/、sdks/、mcp/、docs/(顶层文档站)、omi/(固件)、omiGlass/、infrastructure/、benchmarks/、local-stack/、prototypes/、contract_tests/、config/ 中的后端配置。仓库只保留端侧 app/desktop 与已迁移到端侧的后端适配(`app/lib/backend`、`tools/flutter_backend` 内嵌后端)。
- pubspec.yaml `name: omi`(Dart 包名):改名会破坏全部 `package:omi` import,默认保留;如需改名须全仓 import 同批替换。

## 本轮终检已同步项(记录)

- codemagic 工作流更名「Release 小蜗 Desktop (Swift)」后的引用同步:check-release-process-guards.py 两个步骤名(Prepare 小蜗 Beta identity / Promote signed candidate to 小蜗 Beta)、desktop-codemagic-failure-recovery.py CHECK_NAME、plan-desktop-release.py CODEMAGIC_CHECK_NAME、desktop_codemagic_failure_recovery.yml 与 ci-budget.yaml 触发条件、desktop_promote_prod.yml 稳定版 release 标题、publish-desktop-candidate-tag.py 标签消息,及对应测试断言。
- codemagic 发布脚本契约 fixture(.github/scripts/fixtures/codemagic_workflow_contract/v1.json)按当前 codemagic.yaml 重新生成。
- 漏改品牌词补改(当时范围;其中 backend/、infrastructure/、docs/、omiGlass/ 等目录现已删除):.amp/services.yaml、.github/workflows/{pr-declined-comment,firmware_release}.yml 用户可见文案。
