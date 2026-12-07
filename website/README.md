# 小蜗官网（静态站）

纯 HTML/CSS/JS，无构建、无依赖。关掉 JS 也能读。

| 页面 | 文件 | 读者 |
|---|---|---|
| 主页 | `index.html` | 用户 |
| 使用说明 | `docs/index.html` | 用户 |
| 社区（找人帮忙 / 用户 / 开发者 / 支持 / 守则） | `community/index.html` | 用户为主 |
| 更新日志 | `changelog/index.html` | 用户 |
| 开发者文档 | `developers/index.html` | 开发者 |
| 共用样式、脚本、标志 | `assets/` | — |

本地预览：

```bash
python -m http.server 8080 --bind 127.0.0.1 --directory website
```

## 文案口径

见 `developers/index.html#copy`。要点：用户页面用白话，不出现 API、PR、MIT、供应商；不说实时字幕、秒回、医疗效果；隐私核验通过前不说“数据不出手机”；视觉功能不上站。

## 部署到腾讯云主机

### 现在的状态（2026-12-05）

| 项 | 值 |
|---|---|
| 主机 | 腾讯云上海 `<instance-id-removed>`，<server-ip-removed>，TencentOS Server 4；本机 ssh 别名 `<ssh-alias-removed>` |
| 域名 | xiaowozhushou.icu、www.xiaowozhushou.icu（A 记录都指向上面的 IP） |
| 网站文件 | `/var/www/xiaowo/current` → `releases/<时间>`，留最近 5 版 |
| nginx | 1.29.8，站点设置 `/etc/nginx/conf.d/xiaowo.conf` = `deploy/nginx-xiaowo.conf` |
| 证书 | Let's Encrypt，`/etc/letsencrypt/live/xiaowozhushou.icu/`；`certbot-renew.timer` 每天两次检查，到期前自动续，续完 reload nginx |
| 端口 | 安全组开了 80、443；主机 firewalld 开了 http、https |
| 备案 | **还没有**。腾讯云会拦下没备案的域名：https 现在就打不开，http 随时可能被拦 |

备案拿到号以后：
1. 重新部署，带上 `-Beian '你的ICP备案号'`，页脚就有备案号了。
2. 确认 https://xiaowozhushou.icu 能打开，再去掉 `deploy/nginx-xiaowo.conf` 里跳转那行的 `#`，放回主机，`sudo nginx -t && sudo systemctl reload nginx`。
3. 网站开通 30 天内，去全国互联网安全管理服务平台做公安备案，再部署一次，带上 `-Gongan '你的公安备案号'`。

### 换新主机时（只做一次）

1. 控制台给主机放行 80、443 端口（轻量服务器在“防火墙”，云服务器在“安全组”）；主机上 `firewall-cmd --permanent --add-service={http,https} && firewall-cmd --reload`。
2. 主机在大陆：域名要先做 ICP 备案，并在这家云厂商“接入”。不然域名会被拦，只能用 IP 访问。
3. 本机 `ssh 用户名@IP` 不问密码就能进（用密钥登录）。
4. 主机装 nginx 和 certbot：TencentOS / CentOS `sudo dnf install -y nginx certbot`；Ubuntu `sudo apt install -y nginx certbot`。
5. nginx 在证书申请好之前起不来带 443 的设置，所以分两步：
   - 先把 `deploy/nginx-xiaowo.conf` 去掉 `listen 443`、`http2 on`、两行 `ssl_certificate`，放到 `/etc/nginx/conf.d/xiaowo.conf`，`sudo mkdir -p /var/www/letsencrypt && sudo nginx -t && sudo systemctl enable --now nginx`。
   - 申请证书，然后换回完整的 `deploy/nginx-xiaowo.conf`，再 `sudo nginx -t && sudo systemctl reload nginx`：

     ```bash
     sudo certbot certonly --webroot -w /var/www/letsencrypt \
       -d xiaowozhushou.icu -d www.xiaowozhushou.icu \
       --agree-tos --register-unsafely-without-email --deploy-hook "systemctl reload nginx"
     sudo systemctl enable --now certbot-renew.timer
     sudo certbot renew --dry-run --no-random-sleep-on-renew   # 试一下续期
     ```
   用宝塔面板的：在面板里建站，网站目录填 `/www/wwwroot/xiaowo/current`，部署时加 `-WebRoot /www/wwwroot/xiaowo`。

### 每次更新

```powershell
./website/deploy/deploy.ps1 -Server <ssh-alias-removed> -NoBeian                  # 备案前
./website/deploy/deploy.ps1 -Server <ssh-alias-removed> -Beian '你的ICP备案号'   # 备案后
```

- 香港、海外主机，或只用 IP 测试：把 `-Beian …` 换成 `-NoBeian`。
- 只打包看看，不连主机：加 `-DryRun`。
- 主机上保留最近 5 版。回到上一版的命令，写在 `deploy/deploy.ps1` 开头。
- 备案号只在部署时填进页脚，源文件里是 `<!-- beian -->`，本地预览不显示。

## 待补

- 真实截图：放进 `assets/screens/`，替换主页 `.shot-frame` 为 `<img>`。
- 一分钟演示视频：替换主页 `.video-frame`。
- 答疑群号、联系邮箱、抖音 / 快手 / B 站账号（标着“即将公布”）。
- 安装包下载地址（使用说明“怎么装”第 1 步）。
- “再放一遍”上线后，去掉“还在做”标签，并写进更新日志。
