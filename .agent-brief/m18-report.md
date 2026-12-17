# M18 — 合规适配补缺（应用内法律链接 + 两份清单表格）报告

| 项 | 值 |
|---|---|
| 日期 | 2026-12-17 |
| 基准 | `origin/xiaowo-main` `16f6761730a`（开分支前 HEAD 与 origin 双向 0 提交） |
| 分支 | `HXhlx/m18-compliance-links-lists`（工作区已建分支，与本仓库既有 `HXhlx/...` 命名一致；单 PR，**不合并、不 push main、不部署**） |
| 范围 | ① 应用内法律链接门控；② 官网《个人信息收集清单》《第三方信息共享清单》两页；③ 其余 `omi.me` 引用盘点 |
| 未动 | CI 门禁、`analysis_baseline.json`、`deploy.ps1`、付费/集成面（M17 范围） |

---

## 0. 一句话结论

应用内的隐私政策/用户协议链接现在**跟着构建身份走**：小蜗构建（`OMI_LOCAL_FORK=true`）指向 `http://xiaowozhushou.icu/terms/` 与 `/privacy/`，非小蜗构建保持上游 `omi.me` 地址；官网两份清单表格已上线在 `/privacy/collection-list/` 与 `/privacy/sharing-list/`，内容全部从隐私政策第二条、第四条提炼，未新增任何代码之外的收集项。**唯一需要机主/协调者留意的是 HTTPS 还没通，以及小蜗构建必须带 `OMI_LOCAL_FORK=true`（M14 的事）**——详见第 4、5 节。

---

## 1. 改动清单

### 1.1 App（Flutter）

| 文件 | 改动 |
|---|---|
| `app/lib/env/legal_links.dart`（新增，48 行） | 法律链接的唯一出处。`LegalDocumentUrls` 值对象 + `localLegalDocumentUrls`（小蜗，http）+ `upstreamLegalDocumentUrls`（上游，https）+ 纯函数决策缝 `legalDocumentUrls({required bool localFork})` + 绑定当前构建的 `buildLegalDocumentUrls`。写法照抄 `app/lib/env/local_fork_auth.dart` 的“纯决策缝 + 构建常量”两段式 |
| `app/lib/providers/auth_provider.dart:154-159` | 两个 `static const`（原来硬编码 `https://xiaowozhushou.icu/...`）改成 `static String get` 读 `buildLegalDocumentUrls`。引导同意页（`onboarding/auth.dart:144,150`、`onboarding/ai_consent_widget.dart:60-61`）和设置都走这两个 getter，自动跟着门控 |
| `app/lib/pages/settings/data_privacy_page.dart:112-113` | “了解更多”横幅里内联写死的 `https://xiaowozhushou.icu/privacy/` 改读 `buildLegalDocumentUrls.privacyPolicy` |
| `app/test/unit/legal_links_test.dart`（新增） | 纯函数三层：localFork → 小蜗两个 URL；非 localFork → 上游两个 URL；`buildLegalDocumentUrls` 跟随当前 lane |
| `app/test/widgets/legal_links_test.dart`（新增） | widget 层：`AuthenticationProvider.openTermsOfService()/openPrivacyPolicy()` 实际拉起的 URL（用 `test/support/test_browser.dart` 截获 `url_launcher` 频道）。L1 lane 断言上游域名，L2（小蜗 lane）断言小蜗域名，两条 lane 都绿 |

> 门控方式与现有用法一致：复用 `app/lib/env/local_fork.dart` 的 `const bool localFork`，没有引入新的构建开关。

### 1.2 官网（静态站）

| 文件 | 改动 |
|---|---|
| `website/privacy/collection-list/index.html`（新增，21 行 × 5 列） | 《小蜗助手个人信息收集清单》。列：信息类型 / 用途 / 收集场景 / 收集方式 / 是否敏感个人信息。21 行逐条对应隐私政策第二条（一）访问官网 2 项、（二）App 14 项 + 敏感单独同意段涉及的项 |
| `website/privacy/sharing-list/index.html`（新增，8 行 × 6 列） | 《小蜗助手第三方信息共享清单》。列：名称 / 公司 / 用途 / 涉及信息 / 处理方式 / 隐私政策链接。8 行 = Firebase、PostHog、Intercom（未接入，如实标注）+ 您自启的云端服务 + 您启用的境外服务提供者 + hf-mirror.com / huggingface.co / github.com 三个模型下载站 |
| `website/privacy/index.html` | 版本 v1.1 → **v1.2**，更新日期改 2026-12-17（README“改两份正式文本时”的规矩）；第二条开头加一句指向两份清单；目录树、页脚 `legal-links` 加两个入口 |
| `website/docs/legal/index.html` | “隐私和协议”入口页加两张卡片 + 目录树两条 |
| `website/sitemap.xml` | 加两条 URL |
| `website/assets/style.css` | 加 `.table-scroll { overflow-x: auto }` 与 `.table-scroll table { min-width: 44rem }`。5–6 列的宽表在窄屏里横向滚动，不会把每列压成一两个字；其余样式沿用站点既有 `table/th/td` 规则 |
| `website/README.md` | 页面表加两行；“改两份正式文本时”加一条（清单只能从正文提炼、改正文要同步改清单）；“待补”里的 App 链接那行改成现状 + **http 是暂定的** 说明 |

### 1.3 Windows 桌面（renderer）

| 文件 | 改动 |
|---|---|
| `desktop/windows/src/renderer/src/components/settings/tabs/AboutTab.tsx:38-55` | “访问官网 / 帮助中心 / 服务条款”三条链接按该组件既有的 `LOCAL_FORK`（`src/renderer/src/lib/localFork.ts`：`import.meta.env.MODE !== 'test'`）门控：小蜗构建 → `xiaowozhushou.icu`（http），vitest（MODE=test）→ 上游 `omi.me`，上游测试行为不变 |

---

## 2. 验证结果

| 验收项 | 结果 | 证据 |
|---|---|---|
| localFork 下两 URL 为小蜗域名 | ✅ | `flutter test test/unit/legal_links_test.dart`：`legalDocumentUrls(localFork: true)` = `http://xiaowozhushou.icu/terms/`、`http://xiaowozhushou.icu/privacy/` |
| 非 localFork 保持上游 | ✅ | 同文件：`legalDocumentUrls(localFork: false)` = `https://www.omi.me/pages/terms-of-service`、`https://www.omi.me/pages/privacy`（上游原值，见 `8f34bf6d890` 的父提交） |
| widget 层链接真的拉起对应地址 | ✅ | `flutter test test/widgets/legal_links_test.dart`：截获 `url_launcher` 频道，terms/privacy 两条依次拉起构建对应 URL |
| 既有 auth/onboarding 套件绿 | ✅ | `flutter test`（22 个文件：`test/unit/*auth*`、`test/unit/*onboarding*`、`test/widgets/onboarding_*.dart`、`test/widgets/session_expired_reauthentication_test.dart`、`test/spine/b1_onboarding_surface_test.dart`）→ `All tests passed!` |
| analyzer 零新增 | ✅ | `app/scripts/analyze_ratchet.sh` → `Analyzer ratchet passed.`（仓库真正的 analyzer 门禁是 ratchet，不是 `flutter analyze` 退出码）。另有 `flutter analyze` 全量 56 条 issue，**没有一条落在本次改动的文件上**；ratchet 顺带报 12 类规则比 baseline 更好（那是别人 PR 的既有改善，没去动 baseline） |
| 格式化 | ✅ | `dart format --line-length 120` 对 5 个改动文件无 diff（只重排了 `legal_links.dart` 的 `operator ==` 一行） |
| 官网本地预览无破版 | ✅ | 本地 `python3 -m http.server` 起站：两页全部相对链接 200（collection-list 64 个引用、sharing-list 67 个引用，无死链）；浏览器实测 collection-list 21 行 × 5 列、sharing-list 8 行 × 6 列，**无残行**（每行单元格数一致），`document.scrollWidth == clientWidth`（页面本身不横向溢出），表格样式与站内既有表格一致（截图核对）；`.table-scroll` 规则实测生效（`overflow-x: auto` + `min-width: 44rem`） |
| 两清单与 privacy 既有 prose 一致 | ✅ | 逐行回查隐私政策第二条（一）（二）14 项 + 敏感单独同意段、第四条 1–5 项 + 第四条第（五）项跨境段；**没有新增正文没有的收集项**。敏感一栏只标正文点名的：声纹（本人/他人）、位置、健康、通讯录、提醒事项 = 是；屏幕内容读取 = 可能涉及（正文原话“可能涉及敏感个人信息”）；日程 = 否（正文未列入单独同意清单） |
| 第三方公司归属与政策链接用公开官方地址 | ✅ | 逐个核过：Firebase → Google LLC，`https://firebase.google.com/support/privacy-policy`（200；`/privacy/`、`/privacy-policy` 都是 404，故用官方 support 页）；PostHog, Inc. `https://posthog.com/privacy`（200）；Intercom, Inc. `https://www.intercom.com/legal/privacy`（200）；Hugging Face, Inc. `https://huggingface.co/privacy`（200）；GitHub, Inc. `https://docs.github.com/en/site-policy/privacy-policies/github-privacy-statement`（200）。hf-mirror.com 运营方不确定 → 写“见其官网”，没有编造 |
| Firebase/PostHog/Intercom 如实标注 | ✅ | 代码侧核对：`app/pubspec.yaml` 里 **没有** firebase/posthog/intercom/crashlytics 依赖；PostHog 已换成只写本地日志的 `LocalLogAnalyticsAdapter`（`lib/utils/analytics/adapters/posthog_adapter.dart:12-17`）；Intercom 是空实现（`lib/utils/analytics/intercom.dart:1-24`，`isIntercomEnabled` 恒 false）；Firebase 只剩项目 ID / 模拟器地址等配置项（`lib/env/env.dart:10-18,139,166-175`）。清单里写的就是“未接入、不收集、不适用”，与隐私政策第四条第（四）项一致 |
| deploy.ps1 会带上新页 | ✅ | `deploy.ps1` 第 1 步是整站复制（排除 `deploy`、`README.md`、`community`），新目录自动进包。本机没有 PowerShell，按脚本同样的排除名单和 `<!-- beian -->` 替换逻辑复演了一遍：两个新页都在包里，**12 个 HTML 页全部带 `<!-- beian -->` 占位**（deploy 不会报 warning），页脚备案号填得进去。nginx 不用改：`try_files $uri $uri/` + `index index.html` 直接支持 `/privacy/collection-list/` 这样的目录路径 |
| 不合并 / 不 push main / 不部署 / 不改 CI 门禁 | ✅ | 只在工作区分支上改文件；未 merge、未 push、未跑 deploy、未改 `.github/**`、未改 `analysis_baseline.json` |

---

## 3. 其余 `omi.me` 引用 inventory（全库 grep 结论）

### 3.1 法律 / 政策类（本次已处理或已定性）

| 位置 | 原来的地址 | 本次处理 |
|---|---|---|
| `app/lib/providers/auth_provider.dart:154-155` | `https://xiaowozhushou.icu/{terms,privacy}/`（**无门控**） | ✅ 改为按 `localFork` 门控 |
| `app/lib/pages/settings/data_privacy_page.dart:112` | `https://xiaowozhushou.icu/privacy/`（**无门控**） | ✅ 改为按 `localFork` 门控 |
| `desktop/windows/.../AboutTab.tsx:38-40` | `https://omi.me`、`https://help.omi.me`、`https://omi.me/terms` | ✅ 按该组件既有 `LOCAL_FORK` 门控 |
| `desktop/macos/.../SettingsContentView+Controls.swift:592-610` | `https://omi.me`、`https://help.omi.me`、`https://omi.me/terms` | ⚠️ **未动**，见第 5 节 |
| `app/lib/pages/payments/stripe_connect_setup.dart:220` | `https://stripe.com/connect-account/legal` | 非 omi.me；且属付费面，**M17** 范围 |

### 3.2 非法律类（只清单，本次不动，留给 M16 / M17）

| 位置 | 地址 | 类别 |
|---|---|---|
| `app/lib/pages/shop/omi_shop.dart:21` | `www.omi.me/products/omi` | 上游商城页；可达入口 `capture/connect.dart:33`、`onboarding/complete_screen.dart:114`、`settings/device_settings.dart:353`。**M17**（requirements 文档 REQ-SEC-04 已挂在 M17 名下） |
| `app/lib/pages/shop/omi_shop.dart`（其余 host 判断） | `omi.me` / `*.omi.me` 白名单（:26,30） | 商城跳转守卫，非链接 |
| `app/lib/utils/share_links.dart:10` | `https://h.omi.me` | 分享链接主机（`home_deep_links.dart:82-93` 同） |
| `app/lib/env/env.dart:8`、`environment_profile.dart:33`、`services/agent_connect/agent_connections.dart:269` | `https://api.omi.me/` | 后端基址，非法律类；**M14（构建身份）** 的事 |
| `app/lib/backend/http/shared.dart:305-314`、`api_edge_throttle_telemetry.dart:63`、`api/referrals.dart:33,135` | `api.omi.me` / `api.omiapi.com` | 同一主机的判断字符串 |
| `app/lib/l10n/app_*.arb`（多处） | 描述文案里的 `omi.me` | 付费/账号文案，**M17** |
| `desktop/windows/.../AboutTab.tsx:13-15`（注释） | “Privacy Policy … 没有确认的独立公开地址” | 注释；本次也没加隐私政策入口（Windows 有独立的隐私页） |
| `desktop/windows/.../billing/ClaudeAuthSheet.test.tsx:49` | `https://omi.me/pricing` | 测试里的付费链接 |
| `desktop/macos/...`（多处 `api.omi.me`、`desktop.omi.me`、`macos.omi.me`） | 后端/更新源 | 基础设施，非法律类 |
| `README.md`、`CONTRIBUTING.md`、`app/README.md`、`app/setup.sh`、`app/setup/scripts/setup.ps1` | `docs.omi.me`、`help.omi.me`、`discord.omi.me` | 仓库文档与安装脚本里的上游链接（面向开发者，不是 App 内法律链接） |
| `product/invariants/data-plane-continuity.md`、`contracts/*.json`、`.github/schemas/*.json` | `https://omi.me/...` | 契约/不变量里的标识符 |
| `.github/scripts/*`、`.github/workflows/*`、`codemagic.yaml` | `https://api.omi.me/...` | CI 里的后端地址与发布守卫 |
| `desktop/windows/.../AboutTab.test.tsx` | — | 测试不断言这几个 href，改动不影响 |

---

## 4. HTTPS 切换（**上线前必做**，跟踪 HX-148）

> 本节是官网 HTTPS 就绪之前一直挂着的切换清单。条件与现状写在 `website/README.md`「现在的状态」和「待补」两处；下面是 HTTPS 通了以后要做的全部步骤。

现在 App 与 Windows 桌面里的小蜗法律链接是 **http**，原因是官网的 HTTPS 握手在入站时被断（`website/README.md`“现在的状态”：`http://xiaowozhushou.icu` 能打开，`https://` 连不上，腾讯云侧待解除）。已实测：`http://xiaowozhushou.icu/privacy/` → **200**，`https://xiaowozhushou.icu/privacy/` → **握手失败**。

**切换清单（HTTPS 通了之后）：**

1. `app/lib/env/legal_links.dart:31-34`：两处 `http://` 改成 `https://`（唯一出处，App 内不用再改别处）。
2. `desktop/windows/src/renderer/src/components/settings/tabs/AboutTab.tsx:44,49,54`：三处 `http://` 改成 `https://`。
3. `website/deploy/nginx-xiaowo.conf:46`：去掉 http→https 跳转那行的 `#`，放回主机，`sudo nginx -t && sudo systemctl reload nginx`。
4. `website/README.md`“待补”里那行说明同步改掉。
5. `app/test/unit/legal_links_test.dart:13-15` 里写死的两个 `http://` 期望值同步改。

> 过渡期提醒：政策第五条写的是“官网使用 HTTPS 传输”，与现状（外网 https 还连不上）不一致，属**已知待上线项**，没有在本次改动政策正文。

---

## 5. 未处理 / 需要协调者或机主决策

1. **macOS 桌面仍是上游法律链接（同一类，未动）**
   `desktop/macos/Desktop/Sources/MainWindow/Pages/Settings/Components/SettingsContentView+Controls.swift:592-610` 的“Visit Website / Help Center / Terms of Service”指向 `omi.me`。**macOS 侧没有 localFork 之类的构建门控**（全仓 grep `localFork|LOCAL_FORK|isForkBuild` 在 `desktop/macos/Desktop/Sources` 下零命中），所以“按现有 localFork 用法门控”在这一侧无处可用；本机（Linux）也无法编译验证 SwiftUI 改动。**建议由协调者/机主定性**：是给 macOS 加一个同样的构建门控，还是因为本仓库只发布小蜗版 macOS 而直接换成小蜗地址。

2. **小蜗构建必须真的带 `OMI_LOCAL_FORK=true`**
   这次把链接从“无条件指向小蜗”改成“按构建身份门控”，方向与仓库约定一致（非小蜗构建保持上游行为），但它**依赖构建 define**。M16 报告已记录：14 个出包入口里只有 1 个带对 `OMI_LOCAL_FORK`（B17 实测装机没带这个 define）。如果小蜗发布链路继续漏传，App 里的法律链接会退回上游 `omi.me`（比现在更糟）。**M14 收口构建身份是这项的前置**；M14 落地前，建议协调者复核发布流水线的 define。

3. **Windows renderer 的改动没能在本机跑测试**
   `desktop/windows` 没有 `node_modules`，本机也没有 pnpm（只有 node 22），所以 `pnpm typecheck` / `pnpm test` 没跑。改动本身是 1 行 import + 3 个三元表达式，`AboutTab.test.tsx` 不断言这几个 href（已逐行看过），但**请在合并前于 `desktop/windows` 跑一次 `pnpm typecheck && pnpm test`**。

4. **两份清单里的运营者信息缺口**（沿用政策原文，未新增）：处理者联系地址、统一社会信用代码/身份证号、个人信息保护负责人及隐私专用邮箱、通信地址仍是“待补充”，上线前须补齐。

5. **未部署、未合并**：官网部署由协调者统一执行（`./website/deploy/deploy.ps1 -Server <ssh-alias>`）；本分支未合并、未 push。
