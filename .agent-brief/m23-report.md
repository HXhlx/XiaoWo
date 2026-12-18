# M23 报告：HTTPS 全自动化（Let's Encrypt + nginx 443 + 自动续期 + 链接切 https）

- 执行者：term_9ecf2c92-bbce-420a-a970-73e9883d5096
- 分支：`feat/m23-https-automation`（base `xiaowo-main`）
- PR：https://github.com/HXhlx/XiaoWo/pull/79 （head `6bb3bce6dc1`）
- 主机：腾讯云境内主机（别名与 IP 不写进仓库），nginx 1.29.8
- 日期：2026-12-18

## 0. 结论先说

| 项 | 状态 |
|---|---|
| 证书签发 | ✅ Let's Encrypt，双域名，2026-12-17 签发 → 2027-03-17 到期 |
| nginx 443 站点 | ✅ 已上线并 reload，HTTP/2 200，TLS 1.2/1.3，证书链校验通过 |
| 自动续期 | ✅ acme.sh cron（每天四次），续期后自动 `systemctl reload nginx` |
| ACME 验证抗重新部署 | ✅ 独立 webroot `/var/www/xiaowo/acme-webroot` |
| http→https 301 跳转 | ⛔ **保持注释**：443 从公网进不来，开跳转会让官网整体打不开 |
| 全站链接切 https | ✅ 本 PR 内完成（M22 的 http 被本 PR 覆盖） |
| **443 公网可达性** | ❌ **腾讯云接入层丢弃 443 入向报文——超出仓库与主机权限，需机主在腾讯云控制台/客服侧放通** |

## 1. 证书签发证据

acme.sh v3.1.9，装在 `/root/.acme.sh`（权限 700）。账户邮箱 `1367557521@qq.com`——取自 `website/privacy/index.html` 第十条「联系我们」的公开邮箱（该页第十条位于文件第 259 行起）。

`acme.sh --list`：

```
Main_Domain        KeyLength  SAN_Domains            Profile  CA               Created               Renew
xiaowozhushou.icu  "ec-384"   www.xiaowozhushou.icu   LetsEncrypt.org  2026-12-17T22:00:59Z  2027-02-16T09:16:32Z
```

证书本体（`openssl x509`）：

```
issuer=C = US, O = Let's Encrypt, CN = YE1
subject=CN = xiaowozhushou.icu
notBefore=Dec 17 21:02:25 2026 GMT
notAfter=Mar 17 21:02:24 2027 GMT
X509v3 Subject Alternative Name:
    DNS:www.xiaowozhushou.icu, DNS:xiaowozhushou.icu
```

## 2. 自动续期

- `acme.sh --install-cert -d xiaowozhushou.icu --ecc`，证书装到 `/etc/ssl/xiaowozhushou.icu/`：
  - `/etc/ssl/xiaowozhushou.icu/fullchain.pem`（644）
  - `/etc/ssl/xiaowozhushou.icu/privkey.pem`（**600**）
  - `Le_ReloadCmd='systemctl reload nginx'`
- 续期 cron（root crontab，`/var/spool/cron/root`）：

  ```
  44 2,8,14,20 * * * "/root/.acme.sh"/acme.sh --cron --home "/root/.acme.sh" > /dev/null
  ```

- 手动跑一次续期检查（证明 cron 这条链路通）：

  ```
  [Fri Dec 18 07:40:41 AM CST 2026] ===Starting cron===
  [Fri Dec 18 07:40:41 AM CST 2026] Renew: xiaowozhushou.icu
  [Fri Dec 18 07:40:41 AM CST 2026] Renewing using Le_API=https://acme-v02.api.letsencrypt.org/directory
  [Fri Dec 18 07:40:43 AM CST 2026] Skipping. Next renewal time is: 2027-02-16T09:16:32Z
  [Fri Dec 18 07:40:43 AM CST 2026] ===End cron===
  ```

- 续期周期：签发后 **60 天**（2027-02-16 续），下次到期 2027-03-17。
- `certbot-renew.timer` **已停用**（disabled + inactive）。原因：它续的是 `/etc/letsencrypt/live/` 那张 nginx 已不再使用的证书，且它的 webroot（`/var/www/letsencrypt`）已被 acme.sh 的 webroot 取代，留着只会白烧 Let's Encrypt 签发额度。回退命令：`systemctl enable --now certbot-renew.timer`。

## 3. nginx 改动摘要

- 位置：`/etc/nginx/conf.d/xiaowo.conf`（仓库同名文件 `website/deploy/nginx-xiaowo.conf` 是源事实，本次两者内容一致）
- 备份：`/etc/nginx/conf.d/xiaowo.conf.bak-20261218-m23`（改动前）、`/etc/nginx/conf.d/xiaowo.conf.bak-20261218`（更早一次改动前）
- 改动点：
  1. `ssl_certificate` / `ssl_certificate_key`：`/etc/letsencrypt/live/xiaowozhushou.icu/` → `/etc/ssl/xiaowozhushou.icu/`（acme.sh 装的位置）
  2. 新增 `ssl_protocols TLSv1.2 TLSv1.3;`
  3. ACME 验证：`location /.well-known/acme-challenge/ { root /var/www/letsencrypt; }` → `location ^~ /.well-known/acme-challenge/ { root /var/www/xiaowo/acme-webroot; }`（独立 webroot，站点重新部署不影响续期；`^` 前缀保证它优先于 `location /`）
  4. HSTS 由启用改为注释（brief 要求不启用，避免把浏览器锁死）
  5. http→https 301 跳转行**仍是注释**（原因见第 5 节）
- `nginx -t` 通过，`systemctl reload nginx` 成功，`systemctl is-active nginx` = active。

验证（主机本地，走真实 443 vhost + SNI）：

```
HTTP  /            200
HTTP  /privacy/    200
HTTP  /version.json 200  content-type=application/json
HTTP  /.well-known/acme-challenge/probe.txt  200（探针文件）
HTTPS /  （127.0.0.1 + SNI）200，HTTP/2
HTTPS www.（127.0.0.1 + SNI）200
TLS: 1.2 正常；1.1 被拒（protocol version alert）；证书链 Verify return code: 0 (ok)
HTTPS 首页页脚含两备案号：川公网安备51019002011189号、蜀ICP备2026079155号
HTTPS /version.json 返回 JSON，changelogUrl 为 https://xiaowozhushou.icu/changelog/
HTTPS www. 变体 200
HTTP  / 仍是 200、无跳转（跳转按第 5 节保持关闭）
响应头: X-Content-Type-Options / X-Frame-Options / Referrer-Policy / CSP-Report-Only 在；**无 Strict-Transport-Security**
```

## 4. 链接切换清单（本 PR）

| 文件 | 改动 |
|---|---|
| `app/lib/env/legal_links.dart` | 隐私政策/用户协议 → `https://`（并更新注释） |
| `app/lib/services/update/update_service.dart` | 更新清单地址 → `https://xiaowozhushou.icu/version.json` |
| `desktop/windows/src/renderer/src/components/settings/tabs/AboutTab.tsx` | 官网/帮助中心/服务条款 → `https://` |
| `app/test/unit/legal_links_test.dart` | 断言 → `https://` |
| `app/test/unit/update_check_test.dart` | `_manifestUrl` → `https://` |
| `website/deploy/nginx-xiaowo.conf` | 见第 3 节 |
| `website/README.md` | 证书/续期/端口/访问状态、换主机步骤（certbot→acme.sh）、待补项 |
| `app/changelog/unreleased/20261218-website-links-https.json` | 新增 |

M22（PR #77）改过而本 PR 用 https 覆盖的（#77 合入后已由本分支第三次提交 `6bb3bce6dc1` 落地，共 36 个文件）：
`website/version.json`、`scripts/release-xiaowo.sh`、`website/*.html`（og:url/canonical，13 个页面）、`website/robots.txt`、`website/sitemap.xml`、以及 app 内文档链接（`settings_destinations.dart`、`developer*.dart`、`add_app.dart`、`connect.dart`、`referral_page.dart`、`device_settings.dart`、`find_device/page.dart`、`omi_shop.dart`、`update_manifest.dart`）与对应测试。

全库 `grep http://xiaowozhushou.icu` 复查：只剩 `website/README.md` 里描述现状的那一处正文（不是链接），无需改。

## 5. 未完成项与原因：443 从公网进不来（超授权范围）

**现象**：证书有效、443 站点正常，但公网访问 `https://xiaowozhushou.icu` 一律超时。

**证据链**：

1. 主机本地走 443 vhost：`curl --resolve xiaowozhushou.icu:443:127.0.0.1 https://xiaowozhushou.icu/` → 200 / HTTP2，TLS 1.2/1.3 正常，证书链校验通过。证书不是原因。
2. 主机上抓包（`tcpdump -i any -w cap.pcap "tcp port 443 or tcp port 80"`）：同一来源 IP 的 **80 报文 37 个包进了服务器**（含完整 HTTP 请求响应），**443 报文 0 个**——报文根本没到主机。
3. 主机自身防火墙不是原因：`iptables -S` 的 INPUT 策略 ACCEPT、无 443 相关规则；firewalld 的 public 区已放行 http/https；YJ（云镜）防火墙只拦一批扫描器的 22 端口。
4. 全球探针（check-host，6 个境外节点：美/德/意/英/巴西/土耳其）访问 `https://xiaowozhushou.icu` → **全部 "Connection timed out"**；同一批节点访问 `http://xiaowozhushou.icu` → **200**（奥地利/荷兰/波兰/乌克兰节点）。
5. 换 SNI 也一样超时（`www.baidu.com`、`example.com`、无 SNI 都一样）→ 是 IP+端口层面的丢弃，不是域名/SNI 层面的。
6. 另一个独立出口（web_fetch）同样：`http://xiaowozhushou.icu/` 200，`https://xiaowozhushou.icu/version.json` 网络请求失败。

**结论**：这台主机的 EIP 的 443 入向报文在腾讯云接入层被丢弃，需要在腾讯云侧放通（安全组/云防火墙加 TCP:443 入向规则，或找腾讯云客服解除）。这一步要机主控制台权限，本机与主机上都没有腾讯云凭据（`~/.tccli` 不存在、无 tccli、无密钥），因此**超出本 brief 的授权范围**。

**因此本次的取舍**：

- 服务器上的 http→https 301 **不开启**：现在开启会把官网全部访问 301 到连不上的地址，等于官网整体下线。放通后去掉 `website/deploy/nginx-xiaowo.conf` 里那一行的 `#`，`nginx -t && systemctl reload nginx` 即可。
- 仓库侧链接仍按 brief 切到 https（brief 与监督者都明确要求 M23 以 https 覆盖 M22 的 http），但**合并顺序建议**：先放通 443 → 再合本 PR；若短期放不通，先合 M22（PR #77）保住链接可用，等放通后再合本 PR。

## 6. M22 rebase 状态（已完成）

- M22 = PR #77，已 squash 合入 `xiaowo-main`：**6c384c1a1**（2026-12-18 00:28Z）。
- 本分支已 `git rebase origin/xiaowo-main` 到它之上，两处冲突按 M23 意图取 https 一侧：
  - `app/lib/env/legal_links.dart`（scheme + 注释）
  - `website/README.md`（App 链接那条 + 状态表）
- **关键点**：不能只用 GitHub 的 update-branch（merge main 进本分支）。那些文件本分支相对 merge base 没改过，merge 会默认取 M22 的 http，合并结果仍是 http。所以另起一个提交 `6bb3bce6dc1` 把 36 个文件显式改回 https（`version.json`、`release-xiaowo.sh`、13 个页面的 og:url/canonical、`robots.txt`、`sitemap.xml`、app 内文档链接与对应测试、`omi_shop.dart` 的 `Uri.http` → `Uri.https`）。
- rebase 后的分支：`6bb3bce6dc1` → `9dfe6f68a12` → `81c9c6cf29f` → `6c384c1a19e`（M22）。
- 全库复查：除 `website/README.md:112` 那句描述现状的正文外，仓库里再无 `http://xiaowozhushou.icu` 链接；`https://xiaowozhushou.icu` 出现在 44 个文件里。

## 7. 本地验证

- `flutter test test/unit/legal_links_test.dart test/unit/update_check_test.dart test/unit/help_center_url_test.dart test/unit/settings_connect_agent_test.dart` → **27 tests, All tests passed**
  （本地首次跑要先 `dart run build_runner build --delete-conflicting-outputs` 生成 ObjectBox 代码，否则三个测试文件编译期就加载失败——与本改动无关，是这个新工作树没生成过）
- `scripts/pr-preflight --pr-body-file .agent-brief/m23-pr-body.md` → 27 项检查通过
- 仓库 pre-commit 的格式化检查：`Formatted 4 files (0 changed)`
- pre-push 门禁：bounded pre-push gate passed（Dart formatting + shared PR contract/hygiene 均 verified，全量 analyzer/平台编译留给 CI）

## 8. 本地验证后的剩余动作

1. M22（#77）合入 → 本分支 update-branch + 跑 `.agent-brief/m23-flip-https.sh` 把剩余链接解成 https → 推送 → 确认 PR CLEAN
2. 协调者侧：腾讯云放通 443 → 服务器取消 301 注释行 → reload
3. 协调者侧按顺序合并 M22 → M23（若 443 未放通，先只合 M22）
