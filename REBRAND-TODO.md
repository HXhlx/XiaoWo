# 小蜗品牌迁移待决项(REBRAND-TODO)

本清单汇总 omi → 小蜗 品牌迁移中全部「渠道/域名/档位等待决策」与文档-代码同步遗留。待定项在仓库文档中以「(小蜗渠道待定)」等标记出现,决策后按标记逐处回填。上游归属链接(github.com/BasedHardware/omi、docs.omi.me、help.omi.me、api.omi.me 等)按 MIT 义务与「基于 omi 二次开发」语境保留为上游参考,不属于待定范围。技术标识符(OMI_* 环境变量、omi_dev_/omi_mcp_ 前缀、包名、bundle id、路由、X-Omi-* 头等)按白名单保留,不改。

## 渠道域名

- API 主机:developer 文档示例中的 `api.omi.me`(约 140 处)与 `api.omiapi.com`(上游生产 API)保留为上游示例;小蜗 API 域名确定后回填(docs/doc/developer/api/*.mdx、cli/install.mdx、mcp/setup.mdx 等示例主机)。
- 文档站/帮助站:`docs.omi.me`、`help.omi.me` 现保留为上游参考;小蜗自有域名待定。
- 应用商店与控制台:`app.omi.me`、`h.omi.me`(Developers 页所在);Admin/status/macos/discord/affiliate 等 `*.omi.me` 子域全部待定。
- 小蜗云(托管服务,原 Omi Cloud)域名待定:docs/doc/get_started/open-source-and-xiaowo-cloud.mdx。
- 托管 MCP 端点域名待定:docs/doc/get_started/build-with-an-ai-agent.mdx(mcp add 示例暂用上游端点)。
- 生成类 API 参考标题(docs/api-reference/openapi.json「Omi Developer API」、app-client-openapi.json「Omi App Client API」)生成自 backend 代码,随代码侧改名后重新导出。

## 联系方式

- 团队邮箱(上游 team@basedhardware.com)→ 小蜗邮箱待定:README.md L143、CONTRIBUTING.md L29/L35/L37、docs/doc/info/{Support,License,Privacy}.mdx。
- 安全上报入口:SECURITY.md 上报渠道、CODE_OF_CONDUCT.md L64 举报渠道待定。
- 商务/法务/授权许可:README.md L143、docs/doc/info/License.mdx L69、Support.mdx L42。
- 社区(Discord)渠道:小蜗暂无社区,README、app/README.md L166、docs/doc/developer/Contribution.mdx L45、AppSetup.mdx L25、omiGlass/README.md L178/L193 均标注待定;上游 discord 链接已删除。

## 发布渠道

- App Store / Google Play 下载渠道待定(com.friend.ios / com.friend-app-with-wearable.ios12 包名保留):AppSetup.mdx L25、plugins/import/manual-import/README.md L38。
- macOS 桌面下载来源待定:docs/onboarding/omi-macos.mdx L12。
- Windows 桌面发布渠道待定(现沿用仓库构建产物发布)。
- PyPI `omi-cli` 包为上游包,小蜗发布渠道待定:sdks/python-cli/README.md L20(README.ja.md 同步)。
- npm/PyPI 各 SDK 包名(@omiai/ 等)按技术标识保留,是否另发小蜗包待定。

## 档位命名

- 「小蜗 Pro」(原 Omi Pro):文档已改;后端代码与数据仍为 'Omi Pro' —— `backend/config/plan_catalog_generated.py`(display_name)、`plan_catalog.json`、storefront 文案「Ask Omi anything about your day」、错误文案「Omi Pro is the only plan available for new subscriptions.」、测试断言与 fixtures(`chat_at_cap_*.json`「Upgrade to Omi Pro」)。档位最终命名确定后须代码侧同批改名(改 plan catalog 源后跑 `python scripts/generate_plan_catalog.py`),再同步文档与配置。
- 「小蜗云」(原 Omi Cloud)服务命名与定价页待定。
- feature-flag-registry.md 为生成文件,其中 Omi Pro / Omi Beta / Omi flag store 表述来自代码声明,随代码改名再生成。

## 文档-代码同步遗留(文档已改、代码字符串未跟)

- App 用户可见字符串:Flutter 代码/l10n 中的「Ask Omi」输入条、说话人名等未随 ux-contract 文档改;因此 app/e2e(SKILL.md、IOS_DEVICE_TESTING.md、flows/*.yaml)、app/.maestro、desktop/macos CHANGELOG 与 e2e 资产中大量「Ask Omi」「Omi device」为对当前真实 UI 的断言,须与 App 字符串同批改名,单独改文档会破坏测试。
- Siri 话术:contracts/siri/README.md 文档已改,App 实际 Siri intent 字符串需同步。
- CLI 帮助文本:sdks/python-cli 源码内「Local Omi Desktop API tools」等帮助字符串未改;docs/doc/developer/cli/commands.mdx 为生成文件,改源后重新生成。
- MCP 工具描述:mcp/tools.mdx 生成自 MCP server 源码,「Omi's cached high-level summary」等描述随 mcp 源码改名再生成。
- backend 代码用户可见错误文案:「This Omi for Windows build is no longer supported...」(utils/action_items_list_guard.py)等,与文档同批改。
- 桌面构建标识「Omi Computer」/「Omi Beta」:BINARY_NAME、`com.omi.computer-macos*` bundle id、`Omi Computer.app` 资产名按 codemagic.yaml L1828 注释保留,统一改名须与 desktop/macos 构建脚本、Sparkle 更新标识同批;牵动 desktop/macos/CHANGELOG.json 与 changelog/releases/*.json(约 130 处历史发布说明引用)、desktop-swift-ci.yml 对 targets["Omi Computer"] 的断言。

## 待决策代码目录/资产删除候选(原审计 E 类,已保留待人工决定)

- omi/firmware/ 固件源码树(含 BUILD_AND_OTA_FLASH.md 等构建文档,叙述按上游硬件语境保留):小蜗不卖硬件,目录去留人工定。
- omiGlass/ 目录(README 已改品牌;firmware/readme.md 与 v2.3.1/v2.3.2 固件说明保留上游叙述):智能眼镜固件去留待定。
- sdks/device/(六语言 BLE 协议 SDK):小蜗若自研 BLE 音频协议则保留改写,否则删除;sdks/{python,swift,react-native} README 的 wearable 设备措辞段同类。
- prototypes/device_first_onboarding/(原 $129 项链购买+配对引导原型)。
- web/admin/grafana/ 与 web/admin/jobs/omi-tv-rollup/(上游自有业务看板)。
- plugins/hume-ai/(来自设备的实时音频插件)。
- pubspec.yaml `name: omi`(Dart 包名):改名会破坏全部 `package:omi` import,默认保留;如需改名须全仓 import 同批替换。

## 本轮终检已同步项(记录)

- codemagic 工作流更名「Release 小蜗 Desktop (Swift)」后的引用同步:check-release-process-guards.py 两个步骤名(Prepare 小蜗 Beta identity / Promote signed candidate to 小蜗 Beta)、desktop-codemagic-failure-recovery.py CHECK_NAME、plan-desktop-release.py CODEMAGIC_CHECK_NAME、desktop_codemagic_failure_recovery.yml 与 ci-budget.yaml 触发条件、desktop_promote_prod.yml 稳定版 release 标题、publish-desktop-candidate-tag.py 标签消息,及对应测试断言。
- codemagic 发布脚本契约 fixture(.github/scripts/fixtures/codemagic_workflow_contract/v1.json)按当前 codemagic.yaml 重新生成。
- 漏改品牌词补改:backend/README.md、backend/docs/**(含 runbooks、charts 注释)、.amp/services.yaml、infrastructure/opentofu/README.md、docs/api-reference/introduction.mdx、omiGlass/README.md、.github/workflows/{pr-declined-comment,firmware_release}.yml 用户可见文案。
