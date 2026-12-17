# M22 — README 定位残留清理 + 官网链接 scheme 一致性

分支 `fix/m22-readme-positioning-links`（基线 `origin/xiaowo-main` @ `5ee2e499fc9`）。
单 PR，不合并；不推 `main`；不部署官网（部署由协调者统一执行）。

## 0. 先说结论

- **README 第 20 行**改写为已批准定位：本地优先 / 免费 / MIT 开源 / 无托管云服务 / 无付费计划；保留 omi 上游归属与 MIT 说明。原文的 "the hosted 小蜗云 service and paid plans (小蜗渠道待定)" 与定位直接冲突（fork 无托管云、无付费计划），本轮删除。
- **全库 scheme 统一**：`https://xiaowozhushou.icu` → `http://xiaowozhushou.icu`，共 **79 处链接**（78 处字面量 + 1 处 `Uri.https` 构造），分布在 **35 个文件**；另有 3 处注释/说明同步更新（`legal_links.dart` 的注释、`release-xiaowo.sh` 新增的切回注释、`website/README.md` 的「待补」那行）。改动后全库只剩 4 个文件里还有 `https://xiaowozhushou.icu`：`website/README.md:116`（将来切 https 的确认步骤，不是可点链接）、`.agent-brief/m18-report.md`（5 处，M18 的历史审计记录）、`docs/requirements/xiaowo-mobile-requirements.md`（1 处，2026-12-16 证书还正常时的实测取证）、以及本报告自己（7 处，描述用）。
- **保留 https 的理由**：官网证书已签发但腾讯云在 TLS 握手时断开该域名连接（`website/README.md`「现在的状态」记录了这一点，本次复测：`http` 200 / `https` 超时）。因此 App 内指向本站的链接（帮助中心、开发者页、隐私政策、用户协议、更新日志）此前点开是打不开的；改 `http` 才是能打开的那个。
- **未动**：nginx 配置、`community/` 屏蔽决策、证书申请、合并、`main` 推送、官网部署；上游链接（`docs.omi.me` / `help.omi.me` / `api.omi.me`）按 REBRAND-TODO 的口径保留为上游参考。
- **验证**：analyzer ratchet 零新增通过；受影响测试全绿；官网本地预览 15 个入口全 200、站内 0 破链、`og:url`/`og:image`/`canonical`/`sitemap` 全部 `http`。
- **一个需要机主/协调者知道的既有事实（非本 PR 引入）**：Android 的 `network_security_config.xml` 是 `base-config cleartextTrafficPermitted="false"`，只放行 `localhost`/`127.0.0.1`/`10.0.2.2`。因此**进程内 WebView**（`launchUrl(..., mode: LaunchMode.inAppBrowserView)` 在没有 Custom Tab 的设备上的回退形态）打开 `http` 页面会被拦；系统浏览器 / Chrome Custom Tab 不受影响（走浏览器自己的网络策略）。App 自己拉 `version.json` 用的是 `package:http` → `dart:io` 原始 socket，不受该策略约束。详见第 5 节。

## 1. README 改动对照

### 1.1 第 20 行（本次唯一改动行）

改前：

> 小蜗 is an open-source AI assistant platform: apps for phone and desktop that capture conversations and screen context, and a backend that turns what you say into memory you can search and chat with. The mobile apps, desktop apps, and backend are all open source in this repository (MIT); the hosted 小蜗云 service and paid plans (小蜗渠道待定).

改后：

> 小蜗 is a local-first, open-source AI assistant platform: apps for phone and desktop that capture conversations and screen context, and a backend that turns what you say into memory you can search and chat with. The mobile apps, desktop apps, and backend are all open source in this repository under the MIT license, free to use, change, and share. There is no hosted 小蜗 service and no paid plan: the backend can run inside the app on your own device, and anyone can build and share their own. 小蜗 is a second development of [omi](https://github.com/BasedHardware/omi) (BasedHardware), which is also MIT-licensed.

逐项对照：

| 定位要素 | 改前 | 改后 |
|---|---|---|
| 本地优先 | 无 | `local-first`；并写明后端可以跑在 App 进程内 |
| 免费 | 无 | `free to use, change, and share`、`no paid plan` |
| MIT 开源 | `all open source in this repository (MIT)` | `under the MIT license`（保留并补全许可名） |
| 无托管云 | `the hosted 小蜗云 service`（**与定位冲突**） | `There is no hosted 小蜗 service` |
| 无付费计划 | `and paid plans (小蜗渠道待定)`（**与定位冲突**） | `and no paid plan` |
| omi 上游归属 | 仓库顶部第 5 行有一句，本行没有 | 本行补 `小蜗 is a second development of [omi](...) (BasedHardware)` |
| MIT 说明 | `(MIT)` | `under the MIT license` + 末尾 `which is also MIT-licensed` |

保留未动：仓库第 5 行「本项目基于 [omi](https://github.com/BasedHardware/omi)(BasedHardware,MIT)二次开发。」、右上角 MIT 徽章、末尾 `## License` 段落的 `MIT. See [LICENSE](LICENSE).`、以及全部 omi 上游链接。

### 1.2 全文 grep 后的其它上游付费/云残留：逐条处置

grep 范围 `paid|plan|subscription|pricing|cloud|hosted|云|托管|试用|bounty`，命中的行如下。

| README 行 | 内容 | 处置 | 理由 |
|---|---|---|---|
| 20 | `the hosted 小蜗云 service and paid plans` | **改** | 与定位直接冲突，见 1.1 节 |
| 30 | `Builds the macOS app, connects to the cloud backend, and launches. No env files, no credentials, no local backend.` | **不改** | 构建说明，且是技术事实：`desktop/macos/run.sh` 明确「No local Python backend in this repo: every launch targets a remote backend」，仓库里确实没有本地 macOS 后端。改成「本地」会是假的。 |
| 107 | 架构图 `小蜗 Backend (hosted service, or in-process)` | **不改** | 架构说明；同图下文已写明 App 进程内后端（`--dart-define=OMI_EMBEDDED_BACKEND=true`）这一事实。措辞调整属架构改动，本轮按简报「不改动技术事实（构建/测试/架构说明）」保持原样。 |
| 136 | 「Paid, team-posted bounties … issues labeled "Paid Bounty 💰"」（原文见本节末尾） | **不改** | 赏金是**给贡献者**的报酬，不是面向用户的付费套餐，与「软件本身免费」不冲突；本 fork 的 `CONTRIBUTING.md:22-30` 明确保留了该机制（「Only the 小蜗团队 posts bounties」），README 与它保持一致。上游文档链接按 REBRAND-TODO 的口径保留为上游参考。 |
| 138 | `Business and legal: (小蜗渠道待定)` | **不改** | 待定渠道标记，由 `REBRAND-TODO.md` 跟踪（上线前统一回填），不是残留文案。 |

第 136 行原文（未改动）：

> Paid, team-posted [bounties](https://docs.omi.me/doc/contribute/bounties) appear on issues labeled "Paid Bounty 💰".

结论：README 全文再无「本 fork 有托管云服务 / 有付费套餐」的表述；剩下的 `cloud`/`hosted`/`Paid` 命中项分别属于技术事实（macOS 远端后端）、架构说明、以及贡献者赏金机制，均不属于本轮定位清理对象。

## 2. URL 清单与改法

改法统一为 `https://xiaowozhushou.icu` → `http://xiaowozhushou.icu`（保留路径与查询串不变），共 **79 处**。

### 2.1 发布/更新链路（3 个文件，4 处）

| 文件 | 行 | 处数 | 改法 | 改后 |
|---|---|---|---|---|
| `website/version.json` | 5 | 1 | `changelogUrl` 字面量 | `http://xiaowozhushou.icu/changelog/` |
| `scripts/release-xiaowo.sh` | 49 | 1 | `CHANGELOG_URL` 变量（该变量同时被 dry-run 打印与写 version.json 的 python 脚本复用），并加 4 行注释 | `http://xiaowozhushou.icu/changelog/` |
| `app/lib/services/update/update_manifest.dart` | 9, 48 | 2 | 文档注释里的示例 JSON + `defaultChangelogUrl` 常量 | `http://xiaowozhushou.icu/changelog/` |

`scripts/release-xiaowo.sh` 新增注释：

```bash
# http, not https, on purpose: the site's TLS handshake is refused on the way in
# (see website/README.md, "现在的状态"), so an https link does not open. Switch this
# back to https:// once the certificate is reachable — see the redirect stub left in
# website/deploy/nginx-xiaowo.conf.
```

### 2.2 App 内用户可见链接（12 个 lib 文件，17 处 + 1 处构造式）

| 文件 | 行 | 处数 | 链接指向 |
|---|---|---|---|
| `app/lib/pages/settings/settings_destinations.dart` | 146, 174, 194 | 3 | 反馈（`/docs/help/`）、开发者首页（`/developers/`）、帮助中心（`/docs/`） |
| `app/lib/pages/settings/device_settings.dart` | 323, 325, 327 | 3 | 设备使用说明（`/docs/`） |
| `app/lib/pages/settings/developer.dart` | 235 | 1 | 开发者文档（`/developers/`） |
| `app/lib/pages/settings/developer_mcp_section.dart` | 55 | 1 | MCP 开发者文档（`/developers/`） |
| `app/lib/pages/settings/widgets/developer_api_keys_section.dart` | 18 | 1 | 开发者文档（`/developers/`） |
| `app/lib/pages/referral/referral_page.dart` | 303 | 1 | 官网首页（`/`） |
| `app/lib/pages/onboarding/find_device/page.dart` | 149 | 1 | 找人帮忙（`/docs/help/`） |
| `app/lib/pages/capture/connect.dart` | 23 | 1 | 使用说明（`/docs/`） |
| `app/lib/pages/apps/add_app.dart` | 38, 414 | 2 | 开发者文档（`/developers/`）、隐私政策（`/privacy/`） |
| `app/lib/pages/apps/widgets/external_trigger_fields_widget.dart` | 16 | 1 | 开发者文档（`/developers/`） |
| `app/lib/pages/apps/widgets/action_fields_widget.dart` | 40 | 1 | 开发者文档（`/developers/`） |
| `app/lib/pages/shop/omi_shop.dart` | 9 | 1 | **构造式**：`Uri.https('xiaowozhushou.icu', '/')` → `Uri.http('xiaowozhushou.icu', '/')`（不含 `https://` 字面量，故不在字面量统计内） |

另：`app/lib/env/legal_links.dart`（35, 36）本来就是 `http`（M18 已按 http 门控），本轮**只改注释**：原文写着「this is the only place the scheme is written down」，这次改动后 scheme 已经写在多个地方，该说法失效，改为指向 `.agent-brief/m22-report.md` 的切回清单。

### 2.3 测试断言（7 个文件，9 处）

| 文件 | 行 | 处数 | 断言内容 |
|---|---|---|---|
| `app/test/unit/help_center_url_test.dart` | 17 | 1 | 帮助中心 URL 以站点地址开头 |
| `app/test/unit/settings_connect_agent_test.dart` | 15 | 1 | `developerHomeUrl == '.../developers/'` |
| `app/test/unit/update_check_test.dart` | 28, 52 | 2 | manifest fixture 的 `changelogUrl` 与 `expect(manifest.changelogUrl, ...)`（第 20 行的 `_manifestUrl` 本来就是 http，未动） |
| `app/test/widgets/connect_device_get_omi_test.dart` | 34 | 1 | 打开的 `/docs/` 地址 |
| `app/test/widgets/referral/referral_page_test.dart` | 328, 374 | 2 | 分享/复制的官网地址 |
| `app/test/widgets/settings/android_hanging_flows_test.dart` | 105 | 1 | 任务集成授权页地址 |
| `app/test/widgets/update_available_prompt_test.dart` | 19 | 1 | 更新提示 fixture 的 `changelogUrl` |

### 2.4 官网自身（14 个文件，50 处）

| 文件 | 处数 | 改法 |
|---|---|---|
| `website/index.html`、`website/changelog/index.html`、`website/developers/index.html`、`website/docs/index.html`、`website/docs/faq/index.html`、`website/docs/help/index.html`、`website/docs/legal/index.html`、`website/privacy/index.html`、`website/privacy/collection-list/index.html`、`website/privacy/sharing-list/index.html`、`website/terms/index.html`、`website/community/index.html` | 12 × 3 = 36 | 每页第 11/12/14 行的 `og:url`、`og:image`、`rel=canonical` |
| `website/sitemap.xml` | 12 | 12 条 `<loc>` |
| `website/robots.txt` | 1 | `Sitemap:` 行 |

### 2.5 保留 https 的项（1 处）

| 文件 | 行 | 内容 | 保留理由 |
|---|---|---|---|
| `website/README.md` | 116 | 「确认 https://xiaowozhushou.icu 能打开，再去掉 `deploy/nginx-xiaowo.conf` 里跳转那行的 `#`…」 | 这是**将来切 https 的确认步骤**，不是可点链接；切 https 时按它执行即可。 |

### 2.6 明确不在本轮范围内

| 项 | 原因 |
|---|---|
| `website/deploy/nginx-xiaowo.conf`（含 `listen 443 ssl`、证书路径、注释掉的 `301` 跳转行） | 简报明确不动 nginx；它就是将来切 https 的开关位置 |
| `website/community/` 的屏蔽决策（`deploy/deploy.ps1` 排除名单） | 简报明确另行待决；本 PR 只改了该页 3 处 scheme，没动屏蔽机制 |
| `.agent-brief/m18-report.md`（5 处）、`docs/requirements/xiaowo-mobile-requirements.md`（1 处） | 历史记录/取证材料（2026-12-16 证书还正常时的观察），改写会篡改证据 |
| `app/lib/l10n/**` 里的裸域名（`xiaowozhushou.icu/training` 等，无 scheme） | 没有 scheme 可改；这些是上游多语言文案里的品牌串，不属于本轮 |
| 上游域名 `docs.omi.me` / `help.omi.me` / `api.omi.me` / `www.omi.me` | 按 REBRAND-TODO 保留为上游参考 |

## 3. HTTPS 就绪后需要切回的项（清单）

前置条件（不在本 PR 内）：腾讯云解除该域名的握手断开 → `curl https://xiaowozhushou.icu/` 能返回 200 → 按 `website/README.md`「备案以后要做的」第 2 步去掉 `website/deploy/nginx-xiaowo.conf` 里跳转那行的 `#`，`sudo nginx -t && sudo systemctl reload nginx`。

切回时按下表**一次性全部改完**（共 79 处链接 + 4 处注释 + 1 处 nginx）：

| # | 文件 | 行 | 改成 |
|---|---|---|---|
| 0 | `website/deploy/nginx-xiaowo.conf` | 跳转那行 | 去掉行首 `#`，启用 `301 → https`（**本 PR 未动**） |
| 1 | `website/version.json` | 5 | `changelogUrl` → `https://xiaowozhushou.icu/changelog/` |
| 2 | `scripts/release-xiaowo.sh` | 49 | `CHANGELOG_URL` → `https://…`；同时删掉 45-48 行新加的注释 |
| 3 | `app/lib/env/legal_links.dart` | 35, 36 | 两处 → `https://`；同时把 27-33 行的注释按实际再写一遍 |
| 4 | `app/lib/services/update/update_manifest.dart` | 9, 48 | → `https://` |
| 5 | `app/lib/services/update/update_service.dart` | 45 | `manifestUrl` → `https://xiaowozhushou.icu/version.json`（**M19 就是 http，本 PR 未动**，切 https 时一并改；改完 App 拉清单也不再是明文） |
| 6 | `app/lib/pages/settings/settings_destinations.dart` | 146, 174, 194 | → `https://` |
| 7 | `app/lib/pages/settings/device_settings.dart` | 323, 325, 327 | → `https://` |
| 8 | `app/lib/pages/settings/developer.dart` | 235 | → `https://` |
| 9 | `app/lib/pages/settings/developer_mcp_section.dart` | 55 | → `https://` |
| 10 | `app/lib/pages/settings/widgets/developer_api_keys_section.dart` | 18 | → `https://` |
| 11 | `app/lib/pages/referral/referral_page.dart` | 303 | → `https://` |
| 12 | `app/lib/pages/onboarding/find_device/page.dart` | 149 | → `https://` |
| 13 | `app/lib/pages/capture/connect.dart` | 23 | → `https://` |
| 14 | `app/lib/pages/apps/add_app.dart` | 38, 414 | → `https://` |
| 15 | `app/lib/pages/apps/widgets/external_trigger_fields_widget.dart` | 16 | → `https://` |
| 16 | `app/lib/pages/apps/widgets/action_fields_widget.dart` | 40 | → `https://` |
| 17 | `app/lib/pages/shop/omi_shop.dart` | 9 | `Uri.http` → `Uri.https`（注意同文件 21 行的 `https://www.omi.me` 不要动） |
| 18 | 7 个测试文件 | 见 2.3 节 | 断言同步 → `https://` |
| 19 | 12 个官网 HTML 页 | 11, 12, 14 | `og:url` / `og:image` / `rel=canonical` → `https://` |
| 20 | `website/sitemap.xml` | 12 条 `<loc>` | → `https://` |
| 21 | `website/robots.txt` | 5 | `Sitemap:` → `https://` |
| 22 | `website/README.md` | 160（待补那行） | 把「http 是暂定的…完整清单见 `.agent-brief/m22-report.md`」改成已切 https 的表述 |

切回后的验收：`grep -rn 'http://xiaowozhushou.icu' app website scripts` 只应剩下 `website/README.md` 里描述现状的那一行；`app/lib/env/legal_links.dart` 的注释要跟实际一致；跑一遍本报告第 4 节的同一组命令。

## 4. 怎么验证的

| 项 | 命令 | 结果 |
|---|---|---|
| Analyzer 闸 | `bash app/scripts/analyze_ratchet.sh`（`dart analyze --format=machine .`，基线 `app/analysis_baseline.json`） | **Analyzer ratchet passed** — 零 ERROR，零新增 WARNING/INFO（各规则相对基线均为持平或更优） |
| 格式 | `dart format --line-length 120 --set-exit-if-changed --output=none` 跑 21 个改动 dart 文件 | `Formatted 21 files (0 changed)` |
| 受影响测试 | `flutter test test/unit/update_check_test.dart test/unit/help_center_url_test.dart test/unit/settings_connect_agent_test.dart test/widgets/update_available_prompt_test.dart test/widgets/connect_device_get_omi_test.dart test/widgets/referral/referral_page_test.dart test/widgets/settings/android_hanging_flows_test.dart` | **All tests passed!**（56 passed / 1 skipped，skip 是既有的条件跳过） |
| 官网本地预览 | `python3 -m http.server 8099 --bind 127.0.0.1 --directory website` + 抓取 15 个入口 | 全部 **200**（`/`、`/changelog/`、`/docs/`、`/docs/faq/`、`/docs/help/`、`/docs/legal/`、`/developers/`、`/privacy/`、`/privacy/collection-list/`、`/privacy/sharing-list/`、`/terms/`、`/community/`、`/version.json`、`/sitemap.xml`、`/robots.txt`） |
| 站内链接 | 自写爬虫：13 个 HTML 页的 `href`/`src`（含绝对本站地址）逐个解析到本地文件 | **broken_links = 0** |
| 官网 meta/sitemap scheme | 同上 | `og:url`/`og:image`/`rel=canonical` 全为 `http`；`sitemap.xml` 12 条全为 `http` 且对应文件全部存在；`robots.txt` 的 `Sitemap:` 为 `http`；全站 `https` 自指 = 0 |
| `version.json` 实际下发 | 本地预览 `GET /version.json` | `"changelogUrl": "http://xiaowozhushou.icu/changelog/"`，`apkUrl` 仍是 GitHub `https`（不受影响） |
| 线上现状复核 | `curl --max-time 12 http://xiaowozhushou.icu/`、`/changelog/`、`/version.json` | 200 / 200 / 200 |
| 线上 https 复核 | `curl --max-time 12 https://xiaowozhushou.icu/` | 连接超时（000），与 `website/README.md`「现在的状态」记录一致 |
| 全量测试 | `bash app/test.sh`（CI 跑的 hermetic 套件） | 第二次跑：**11256 通过 / 14 跳过 / 1 失败**（这 1 个是机器负载下的 `pumpAndSettle` 超时，单独重跑通过）；第一次跑的 4 个失败已逐个定位为本机环境问题（见下） |

全量 `bash app/test.sh`（CI 跑的那套 hermetic 套件）一共跑了两次。

**第一次：11243 通过 / 14 跳过 / 4 失败**，4 个失败逐个定位后确认都与本 PR 无关：

- **3 个 `app/test/perf/production_shell_gate_test.dart`**（"trial N scorecard emit scorecard even when a gate fails"）：报错是 `FileSystemException: writeFrom failed, path = '/tmp/omi-perf/scorecard-….json' (OS Error: Disk quota exceeded, errno = 122)` —— 本机 `/tmp`（tmpfs）对本用户的配额已满，连 64 KB 的文件都写不进去。清掉 `/tmp/omi-perf` 里积压的 scorecard（108 MB）后，这两个文件在本分支上 **All tests passed**（29 个用例），在基线提交 `origin/xiaowo-main` 的独立 worktree 上同样 **All tests passed**。
- **1 个 `app/test/pages/settings/provider_cards_page_test.dart`**（"the local LLM card offers the four models…"）：单独重跑通过（与上面 3 个一起 29 个用例全绿），基线提交上也是全绿。本 PR 没有碰 provider cards 或本地模型这一层。

**第二次（清掉 `/tmp` 积压之后）：11256 通过 / 14 跳过 / 1 失败**。剩下这 1 个是 `app/test/widgets/conversation_export_transcript_test.dart` 的 `pumpAndSettle timed out` —— 机器上同时有别的会话在跑测试，负载高时的超时抖动；单独重跑该文件 **All tests passed!**（3 个用例）。该文件走的是导出/分享路径，本 PR 没有碰。

本机跑全量套件还需要两处环境绕行（都不是仓库问题，也没有改动仓库任何文件）：

1. `/tmp` 配额满时 `validate_mobile_build_config_test.sh` 第一步就写不进去 → 把 `TMPDIR` 指到大盘。
2. 全局 `core.hooksPath=/home/hx/.codex/git-hooks` 让 `build_provenance_dart_defines_test.sh` 在临时 git 仓库里提交时，钩子找不到那个临时仓库的 `scripts/pre-commit` → 用一份去掉 `hooksPath` 的 `GIT_CONFIG_GLOBAL` 副本绕过。

另：`git push` 的 pre-push 钩子也要往 `/tmp` 写改动文件清单（`mktemp`），同一个配额问题会让它在第一步就失败 → 推分支时同样把 `TMPDIR` 指到大盘。

## 5. 已知风险与需要协调者拍板的事

1. **Android 进程内 WebView 的明文限制**：`app/android/app/src/main/AndroidManifest.xml:96` 引用 `network_security_config.xml`，其 `base-config cleartextTrafficPermitted="false"`，只放行 `localhost`/`127.0.0.1`/`10.0.2.2`。`settings_destinations.dart` 的「反馈」和「帮助中心」用 `LaunchMode.inAppBrowserView`：在有 Chrome Custom Tab 的设备上由浏览器进程打开，`http` 正常；在没有 Custom Tab 的设备上回退到进程内 WebView，此时会受该策略限制而打不开 `http` 页面（改 `https` 之前是握手被拒，同样打不开）。**本 PR 未改 Android 网络策略**（那属于 App 安全面，应由 M18 相关的定位决策拍板），只把链接指向站点真正提供服务的 scheme。未在真机验证。
2. **App 自己拉 `version.json` 仍是 http**（`app/lib/services/update/update_service.dart:45`，M19 起就是 http）：走 `package:http` → `dart:io` 原始 socket，不受上面的 WebView/明文策略约束，能取到；清单里没有秘密。切 https 时一并改（见第 3 节第 5 项）。
3. **官网部署**：本 PR 改了 12 个 HTML 页 + `sitemap.xml` + `robots.txt` + `version.json`，**需要协调者按既有流程部署**（`./website/deploy/deploy.ps1 -Server <ssh-alias>`）。部署前线上仍是旧 scheme，属预期。
4. **`website/community/` 仍处于屏蔽状态**：本 PR 只改了该页 3 处 scheme，没有解除 `deploy/deploy.ps1` 里的排除，也没有在别处加回导航链接。

## 6. 交付物清单

- `README.md`：第 20 行改写（定位）
- `app/lib/**`（14 个文件）、`app/test/**`（7 个文件）：scheme 统一 + 注释更新
- `website/**`（16 个文件）：scheme 统一 + 「待补」那行更新
- `scripts/release-xiaowo.sh`：`CHANGELOG_URL` + 切回注释
- `app/changelog/unreleased/20261218-website-links-http.json`：新增的移动端变更片段
- `.agent-brief/m22-report.md`：本报告
