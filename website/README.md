# 小蜗助手官网（静态站）

纯 HTML/CSS/JS，无构建、无依赖。关掉 JS 也能读。

| 页面 | 文件 | 读者 |
|---|---|---|
| 主页 | `index.html` | 用户 |
| 找不到页面时的 404 页 | `404.html` | 用户 |
| 文档 › 使用说明 | `docs/index.html` | 用户 |
| 文档 › 常见问题 | `docs/faq/index.html` | 用户 |
| 文档 › 找人帮忙 | `docs/help/index.html` | 用户 |
| 文档 › 隐私和协议（入口） | `docs/legal/index.html` | 用户 |
| 文档 › 隐私和协议 › 隐私政策（正式文本） | `privacy/index.html` | 用户 |
| 文档 › 隐私和协议 › 个人信息收集清单（正式文本） | `privacy/collection-list/index.html` | 用户 |
| 文档 › 隐私和协议 › 第三方信息共享清单（正式文本） | `privacy/sharing-list/index.html` | 用户 |
| 文档 › 隐私和协议 › 用户协议（正式文本） | `terms/index.html` | 用户 |
| 文档 › 开发者 | `developers/index.html` | 开发者 |
| 更新日志 | `changelog/index.html` | 用户 |
| 社区（找人帮忙 / 用户 / 开发者 / 支持 / 守则），**暂时屏蔽** | `community/index.html` | 用户为主 |
| 共用样式、脚本、标志 | `assets/` | — |

联系方式：QQ 群 1139394677（答疑群）、QQ 1367557521、微信 hxhlx743、邮箱 1367557521@qq.com。写在“找人帮忙”（`docs/help/`）、每页页脚和两份正式文本的“联系我们”，改的时候几处一起改；仓库根目录的 `README.md`“联系我们”也有一份。个人信息处理者/运营者：向瀚淋；联系地址、统一社会信用代码/身份证号、个人信息保护负责人及隐私专用邮箱待补齐（见“待补”）；ICP 备案号 `蜀ICP备2026079155号`、公安备案号 `川公网安备51019002011189号` 已在页脚显示。

视频账号（都叫 HXhlx）：页面上只放主页链接，不写号码。链接放在主页“视频”那段和“找人帮忙”的“视频评论”一行；仓库根目录的 `README.md`“联系我们”也有一份，改的时候一起改。

| 平台 | 主页链接 |
|---|---|
| 抖音 | `https://www.iesdouyin.com/share/user/334711722090071?sec_uid=MS4wLjABAAAA17thD57ZeUVuIlvCfCOZRQjz2zeFmeFqq4pr8la6zVM` |
| 快手（电脑） | `https://www.kuaishou.com/profile/3xtnice66x3pxsg` |
| 快手（手机） | `https://v.m.chenzhongtech.com/fw/user/3xtnice66x3pxsg` |
| B 站 | `https://space.bilibili.com/24053411` |

手机上能不能直接打开 App，看浏览器（2026-12-08 在红米 K80 Pro 上点过）：

| | Chrome | 小米浏览器 |
|---|---|---|
| 抖音 | 打开 App 里的主页 | 抖音手机网页，上面有“打开抖音”按钮 |
| 快手 | 打开 App 里的主页 | 快手手机网页（可能先要拖滑块） |
| B 站 | B 站手机网页，上面有“APP内打开”按钮 | 同左 |

- 抖音这条是 App 认领的网址（Android 的 App Link），电脑上也是网页主页，所以只写一条。
- 快手分两条：网页地址写在 `href`，手机地址写在 `data-phone-href`，`assets/site.js` 在手机上换过去。快手网页地址在手机上会跳到下载页；手机地址是 App 认领的网址，但在电脑上会弹滑块验证。
- B 站 App 没有认领任何网址，网页链接都不会直接打开 App。`intent://space/24053411#Intent;scheme=bilibili;package=tv.danmaku.bili;S.browser_fallback_url=…;end` 在 Chrome 里能打开 App、没装时也会退回网页；但在小米浏览器里，没装 App 时点了没反应，所以没用。
- 不要用“`intent://` 先试 App、过两秒再跳网页”：小米浏览器会先弹“是否打开”，网页察觉不到，两秒一到就把这个框冲掉了。

### 导航和文档目录（参照 WorkBuddy）

- 顶栏：主页 / 文档 / 更新日志。点“文档”展开下拉：左栏“使用与帮助”（使用说明、常见问题、找人帮忙、隐私和协议），右栏“参与开发”（开发者）。
- 文档页左侧是同一棵目录树：一级是文档，二级是它的小标题（使用说明、开发者）或下级文档（隐私和协议 › 隐私政策、用户协议）；隐私政策和用户协议页里，再往下列出各条。当前文档那一级展开，别的收起（`assets/site.js`）。
- **顶栏下拉和目录树在每页里各写了一份**（没有构建步骤）。增删文档或小标题时，下面几页一起改：`index.html`、`changelog/`、`community/`（只有顶栏）；`docs/`、`docs/faq/`、`docs/help/`、`docs/legal/`、`developers/`、`privacy/`、`terms/`（顶栏和目录树）。链接是相对路径，各页的 `../` 层数不同。

### 社区暂时屏蔽

`community/` 还在仓库里，但不上线：`deploy/deploy.ps1` 打包时跳过它，别的页面也不再链接它。原来指向社区的链接，反馈和找人帮忙改到了 `docs/help/`，“新手友好”和开 issue 改成开发者文档“贡献流程”里的 GitHub 链接。

恢复时：

1. 从 `deploy/deploy.ps1` 第 1 步的排除名单里去掉 `'community'`。
2. 各页导航加回“社区”，页脚的链接按需加回。
3. 社区页里的“群号即将公布”“账号即将公布”换成上面的联系方式和视频账号，导航和页脚跟别的页面对齐。

本地预览：

```bash
python -m http.server 8080 --bind 127.0.0.1 --directory website
```

## 文案口径

改官网文字前，对一遍（这份只放仓库里，不上线）：

- **正式名称：小蜗助手**（App 备案名称，也是项目正式名称，2026-12-07 定）。页面标题、导航、页脚、正文、两份协议都用全称“小蜗助手”。首页标题里的“小蜗小站”是网站名，不改。唤醒词也是“小蜗助手”。批量替换时当心变成“小蜗助手助手”“小蜗助手小站”。
- **只写能做的、计划要做的。** 做不到的、还没做好的、缺点，都不写。
- **隐私去向、联网费用、防骗提醒、免责，写进《隐私政策》《用户协议》，用正式语言**；介绍页和使用说明只放链接（`docs/legal/`、页脚）。
- 计划写在两处，保持一致：主页“接下来要做”、更新日志最上面的“接下来”（`changelog/#next`）。做好了，从“接下来”删掉，写进新版本的“新增”。
- 计划只写有依据的：开放共同体战略、开发路线、发起人定了的。没定的（比如苹果版）不写。
- 2026-12-07 发起人定：“没听清，再放一遍”已做好，写进“现在就能用”；相机画面（拍照、录像）写进“接下来要做”（胸前相机在 `windows-zh-adapt` 分支，还没合入 `xiaowo-main`）。
- 2026-12-09 对着代码核对后写进页面（还没在手机上点过）：每次聊完自动写标题（不超过 20 字）、两句话的概述、要做的事（`tools/flutter_backend/lib/src/pipeline.dart`；要做的事存进“任务”，App 首页最上面是“首页 / 任务”两个字）；回忆（同一文件从聊天里抽喜好、人物关系、长期计划，App 在“设置”→“回忆”，能改能删）。主页“现在就能用”和更新日志最新版本的“新增”保持一致。
- 2026-12-09 发起人定：按意思搜聊天、给说话的人起名并认出来、每日总结，当作已做好，写进主页“现在就能用”、使用说明（`#after` 的“每天一份总结”、`#search`、`#people`）、常见问题、更新日志 v0.1.0，以及两份正式文本。页面用的字是 App 屏幕上的叫法：右上角放大镜、“命名说话者”“添加人员”“设置”→“人员”、首页“每日回顾”、“设置”→“通知与显示”→“每日总结”“发送时间”。App 里还要接上的地方见“待补”。
- 借鉴 omi 只借思路和结构：“记下 → 理清 → 记住 → 找回 → 去做”这条线、聊完以后它做什么、隐私政策“要点”里写明不拿来训练和你能做什么。用自己的话写。omi.me、帮助中心和 omi 的隐私政策不是 MIT 许可，不抄原文；不用 omi 的名字、标志、图片、用户评价和用户数；小蜗助手没有的（挂件、续航、付费套餐、“25 种以上语言”）不写。
- 面向用户的页面用白话，不出现 API、PR、MIT、供应商等词（两份正式文本除外）。
- 不说“实时字幕”“秒回”，不说医疗效果，不说“人人都能轻松上手”“适合老人、孩子”。和助听器、耳蜗的关系，写成“和你的助听器、耳蜗一起用”。
- 隐私核验通过前，不说“数据不出手机”。
- 不接受投资；支持以视频充电为主。

### 排版：断行

中文照常逐字换行，文字铺满页面宽度。不要给导语（`.lead`）这类文字设固定宽度。长的英文、数字、路径放不下时自动折行，页面不会左右滑。小标签（`.tag`）、表格行标题、顶栏的字不折行。

### 改两份正式文本时

- 先核对 App 的真实行为，再改文字；改完把“更新日期”改成当天。重大变化在官网显著提示。
- 两份清单页（`privacy/collection-list/`、`privacy/sharing-list/`）是隐私政策第二条、第四条的表格化版本：内容只能从正文提炼，改正文要同步改清单；清单里不写正文没有的收集项，第三方公司归属和政策链接用公开官方地址，不确定的写“见其官网”。
- 免除或限制责任的条款要加粗（《民法典》第 496 条的提示义务）。
- 隐私政策写的事实和出处：原声默认留 7 天、最多 2 GB（`app/lib/backend/preferences.dart` `localAudioRecent`）；模型下载站点（`app/lib/local_backend/on_device_models.dart`）；权限（`app/android/app/src/main/AndroidManifest.xml`）；官网日志留约 11 天（主机 `/etc/logrotate.d/nginx`：每天轮换、留 10 份）；App 首启隐私说明（`consentDataMessageLocal`）；语义搜索、每日总结、说话人识别（第二条第（二）项，以及第三、五、六、八条相关的句子；用户协议第二、五、八条）：按 2026-12-09 发起人的决定写，App 里接上以后再对一遍；不拿来训练模型（要点、第二条）：我们没有接收这些信息的服务器，App 里从上游带来的“训练数据计划”只连本机后端，本地后端对 `v1/users/training-data-opt-in` 只回 `opted_in: false`（`tools/flutter_backend/lib/src/extra_routes.dart`）。这些一变，隐私政策跟着改。
- 运营者名称：已写为“向瀚淋”。个人信息保护法要求写明处理者的名称或姓名、联系方式等；联系地址、统一社会信用代码/身份证号、个人信息保护负责人及隐私专用邮箱、通信地址仍为“待补充”，上线前须补齐。

## 部署到腾讯云主机

### 现在的状态（2026-12-17）

| 项 | 值 |
|---|---|
| 主机 | 腾讯云上海一台 Linux 主机（实例与登录方式见内部运维记录，不写入本仓库） |
| 域名 | xiaowozhushou.icu、www.xiaowozhushou.icu |
| 网站文件 | `/var/www/xiaowo/current` → `releases/<时间>`，留最近 5 版 |
| nginx | 站点设置 `/etc/nginx/conf.d/xiaowo.conf` = `deploy/nginx-xiaowo.conf`（版本与路径见内部运维记录） |
| 证书 | Let's Encrypt，由 **acme.sh** 签发与续期，证书在 `/etc/ssl/xiaowozhushou.icu/`；acme.sh 的 cron 每天四次检查、到期前 60 天自动续，续完 `systemctl reload nginx`。HTTP-01 验证走独立 webroot `/var/www/xiaowo/acme-webroot`，站点重新部署（current 换 releases）不影响续期 |
| 端口 | 80 入向可达。**443 入向目前不通**：主机 nginx 已监听 443、证书有效，但报文到不了主机（见下面“访问”一行）；主机 firewalld 开了 http、https |
| 备案 | **蜀ICP备2026079155号**（2026-12-09 通过）。每页底部正中显示，链到 https://beian.miit.gov.cn/ |
| 公安备案 | **川公网安备51019002011189号**（2026-12-17 通过）。页脚里跟 ICP 号并列，链到 https://beian.mps.gov.cn/#/query/webSearch?code=51019002011189 |
| 访问 | http://xiaowozhushou.icu 能打开。https 还连不上，但原因不是证书：证书已签发（Let's Encrypt，2026-12-17 签发，2027-03-17 到期），主机上 `curl --resolve xiaowozhushou.icu:443:127.0.0.1 https://xiaowozhushou.icu/` 返回 200 / HTTP2，TLS 1.2 与 1.3 都正常、证书链校验通过。是腾讯云接入层把这台主机的 443 入向报文丢在半路：主机上抓包能看到 80 的报文进服务器，443 的报文一条都不到；全球多个探针节点访问 `https://xiaowozhushou.icu` 全部连接超时，而同样的节点访问 `http://xiaowozhushou.icu` 返回 200。要找腾讯云客服放通 443 |

备案以后要做的：
1. ~~页脚放备案号~~：已做。号码是 `deploy/deploy.ps1` 里 `-Beian` 的默认值，每次部署自动填进页脚。
2. ~~确认 https 能打开~~：证书与 443 站点已就绪（2026-12-18，acme.sh 签发 + 自动续期）。还差一步外部放通——443 入向报文目前到不了主机（见上面“访问”一行）。放通之后去掉 `deploy/nginx-xiaowo.conf` 里跳转那行的 `#`，放回主机，`sudo nginx -t && sudo systemctl reload nginx`，再把 App 里指向官网的链接切到 `https://`（`app/lib/env/legal_links.dart` 等，2026-12-18 已先切好，见“待补”里那条）。
3. ~~公安联网备案~~：已做，2026-12-17 通过，号是 `川公网安备51019002011189号`。号码是 `deploy/deploy.ps1` 里 `-Gongan` 的默认值，部署时跟 ICP 号一起自动填进页脚，不用手动传 `-Gongan`。公安图标要另外加：按平台给的悬挂代码放进页脚，`-Gongan '…号'` 只加文字链接。

### 换新主机时（只做一次）

1. 控制台给主机放行 80、443 端口（轻量服务器在“防火墙”，云服务器在“安全组”）；主机上 `firewall-cmd --permanent --add-service={http,https} && firewall-cmd --reload`。
2. 主机在大陆：域名要先做 ICP 备案，并在这家云厂商“接入”。不然域名会被拦，只能用 IP 访问。
3. 本机 `ssh 用户名@IP` 不问密码就能进（用密钥登录）。
4. 主机装 nginx：TencentOS / CentOS `sudo dnf install -y nginx`；Ubuntu `sudo apt install -y nginx`。证书用 acme.sh 签发与续期，不用 certbot——两个工具同时续同一个域名会白烧 Let's Encrypt 的签发额度。
5. nginx 在证书申请好之前起不来带 443 的设置，所以分两步：
   - 先把 `deploy/nginx-xiaowo.conf` 去掉 `listen 443`、`http2 on`、两行 `ssl_certificate`，放到 `/etc/nginx/conf.d/xiaowo.conf`，`sudo mkdir -p /var/www/xiaowo/acme-webroot && sudo nginx -t && sudo systemctl enable --now nginx`。
   - 申请证书，然后换回完整的 `deploy/nginx-xiaowo.conf`，再 `sudo nginx -t && sudo systemctl reload nginx`：

     ```bash
     curl https://get.acme.sh | sh -s email=1367557521@qq.com   # 邮箱用官网隐私政策第十条的公开联系邮箱
     sudo mkdir -p /var/www/xiaowo/acme-webroot
     ~/.acme.sh/acme.sh --issue --server letsencrypt \
       -d xiaowozhushou.icu -d www.xiaowozhushou.icu \
       --webroot /var/www/xiaowo/acme-webroot
     sudo mkdir -p /etc/ssl/xiaowozhushou.icu
     ~/.acme.sh/acme.sh --install-cert -d xiaowozhushou.icu --ecc \
       --key-file /etc/ssl/xiaowozhushou.icu/privkey.pem \
       --fullchain-file /etc/ssl/xiaowozhushou.icu/fullchain.pem \
       --reloadcmd "systemctl reload nginx"
     ~/.acme.sh/acme.sh --cron --home ~/.acme.sh    # 试一下续期检查
     ```
   - acme.sh 装的时候会自己写好续期 cron（每天四次 `--cron`）；续期成功后自动跑 `--reloadcmd` 里的 `systemctl reload nginx`，新证书随 reload 生效。
   - 换主机时别忘了在控制台放行 443：只放行 80 的话，证书签发没问题（HTTP-01 走 80），但外面谁也连不上 https。
   用宝塔面板的：在面板里建站，网站目录填 `/www/wwwroot/xiaowo/current`，部署时加 `-WebRoot /www/wwwroot/xiaowo`。

### 每次更新

```powershell
./website/deploy/deploy.ps1 -Server <ssh-alias>   # 页脚自动带上 ICP 号和公安备案号
```

- 页脚默认带 ICP 号 `蜀ICP备2026079155号` 和公安备案号 `川公网安备51019002011189号`，不用手动传 `-Beian`、`-Gongan`。工信部要求页脚一直显示备案号，不显示会被责令改正、罚款。
- 部署到这台主机，不要加 `-NoBeian`（它会把两个号一起清掉）。`-NoBeian` 只用于香港、海外主机。
- 只打包看看，不连主机：加 `-DryRun`。
- 主机上保留最近 5 版。回到上一版的命令，写在 `deploy/deploy.ps1` 开头。
- 备案号只在部署时填进页脚，源文件里是 `<!-- beian -->`，本地预览不显示。页脚里 ICP 号和公安备案号并列，中间是 `·`。

## 待补

- 真实截图：放进 `assets/screens/`，替换主页 `.shot-frame` 为 `<img>`。
- 一分钟演示视频：替换主页 `.video-frame`。
- 安装包下载地址（使用说明“怎么装”第 1 步）。
- 相机画面合入主分支、能用以后：从主页“接下来要做”和更新日志“接下来”删掉，写进新版本的“新增”和使用说明。
- 页面已按做好写、App 里还要接上的（2026-12-09 发起人定）：
  - 按意思搜：`v1/conversations/search` 和对话工具 `conversations/search` 现在只比对标题里的字（`tools/flutter_backend/lib/src/router.dart`）；回忆按意思搜要本地向量模型在才行。
  - 给说话的人起名、下次认出来：`segments/assign-bulk`、`recording-speakers` 还只回空结果（`tools/flutter_backend/lib/src/extra_routes.dart`）。
  - 每日总结：`buildDailySummary` 只列出当天的聊天标题（`tools/flutter_backend/lib/src/user_store.dart`），没有用模型写要点、决定；设置接口是固定值。
- App 内“数据与隐私”及首次启动的隐私政策/用户协议链接：小蜗构建（`--dart-define=OMI_LOCAL_FORK=true`）指向 `https://xiaowozhushou.icu/privacy/` 与 `https://xiaowozhushou.icu/terms/`，非小蜗构建保持上游地址（`app/lib/env/legal_links.dart`）。**https 已在 2026-12-18 切过来**（证书已签发、acme.sh 自动续期）。但官网的 443 入向还没放通（见上面“现在的状态”）：放通之前这两个链接打不开，App 里其它指向官网的链接同理，所以这条要跟“放通 443”一起收尾。
- 两份正式文本中运营者的联系地址、统一社会信用代码/身份证号、个人信息保护负责人及隐私专用邮箱、通信地址：待补充。
- 公安备案图标：按 [全国互联网安全管理服务平台](https://beian.mps.gov.cn/) 给的悬挂代码加到页脚，`deploy.ps1` 的 `-Gongan` 只加文字链接。
- 官网访问日志 11 天删除依赖主机 `/etc/logrotate.d/nginx` 配置：上线前核实配置存在并生效。
