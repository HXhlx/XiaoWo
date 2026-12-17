#Requires -Version 7
<#
.SYNOPSIS
  把小蜗官网传到云主机（如腾讯云），换上新版本。

.DESCRIPTION
  1. 打包 website/（不含 deploy/、README.md 和暂时屏蔽的 community/），把页脚的 <!-- beian --> 换成备案号。
  2. 用 scp 传到主机，解到 <WebRoot>/releases/<时间>/。
  3. 把 <WebRoot>/current 指到新版本，只留最近 5 版。
  主机上 <WebRoot>/current 若是普通目录（比如原有网站），第 3 步会停下，不覆盖。

  回到上一版（在主机上跑）：
    cd <WebRoot> && ls releases
    sudo ln -sfn releases/<上一版的时间> current.new && sudo mv -Tf current.new current

.EXAMPLE
  ./deploy.ps1 -Server <ssh-alias-removed>      # ~/.ssh/config 里的别名；页脚带上默认的 ICP 号和公安备案号
.EXAMPLE
  ./deploy.ps1 -Server hk-host -NoBeian     # 香港或海外主机，不显示备案号
.EXAMPLE
  ./deploy.ps1 -DryRun                      # 只打包，不连主机
#>
[CmdletBinding()]
param(
    [string]$Server,                        # 用户名@IP，或 ~/.ssh/config 里的别名
    [string]$WebRoot = '/var/www/xiaowo',   # 主机上的网站目录（宝塔面板常用 /www/wwwroot/xiaowo）
    [string]$Beian = '蜀ICP备2026079155号', # ICP 备案号（主体备案号，2026-12-09 通过）。工信部要求页脚一直显示
    [string]$Gongan = '川公网安备51019002011189号', # 公安备案号（2026-12-17 通过）。大陆主机页脚与 ICP 号一同显示
    [switch]$NoBeian,                       # 不显示备案号：只用于香港、海外主机
    [int]$Port = 22,
    [string]$Key,                           # 私钥文件（可选）
    [switch]$DryRun                         # 只打包，不连主机
)

$ErrorActionPreference = 'Stop'

function Invoke-Native([string]$Exe, [string[]]$Arguments) {
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Exe 失败，退出码 $LASTEXITCODE" }
}

# ---- 检查参数 ----
if (-not $DryRun -and -not $Server) { throw '要给 -Server，比如 -Server ubuntu@1.2.3.4' }
if ($Server -match '^-') { throw "Server 不对：$Server" }
if ($NoBeian) { $Beian = ''; $Gongan = '' }
if (-not $Beian -and -not $NoBeian) {
    throw "-Beian 不能是空的：页脚要显示备案号。香港、海外主机不需要：加 -NoBeian。"
}
if ($WebRoot -notmatch '^/[A-Za-z0-9._/-]+$' -or $WebRoot -match '\.\.' -or $WebRoot.TrimEnd('/') -eq '') {
    throw "WebRoot 不对：$WebRoot"
}
$WebRoot = $WebRoot.TrimEnd('/')
if ($Key -and -not (Test-Path $Key)) { throw "找不到私钥：$Key" }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$src   = Split-Path $PSScriptRoot -Parent
$stage = Join-Path ([IO.Path]::GetTempPath()) "xiaowo-$stamp"
$site  = Join-Path $stage 'site'
$utf8  = [Text.UTF8Encoding]::new($false)

# ---- 1. 复制网站 ----
# community/：社区暂时屏蔽，不上线。恢复的步骤见 website/README.md。
New-Item -ItemType Directory -Force $site | Out-Null
Get-ChildItem $src -Force | Where-Object Name -notin 'deploy', 'README.md', 'community' |
    Copy-Item -Destination $site -Recurse

# ---- 2. 填备案号（工信部要求放在首页底部中间，链接到备案系统） ----
$links = @()
if ($Beian) {
    $links += '<a href="https://beian.miit.gov.cn/" target="_blank" rel="noopener">' +
              [Net.WebUtility]::HtmlEncode($Beian) + '</a>'
}
if ($Gongan) {
    $code = $Gongan -replace '\D', ''
    $links += '<a href="https://beian.mps.gov.cn/#/query/webSearch?code=' + $code +
              '" target="_blank" rel="noopener">' + [Net.WebUtility]::HtmlEncode($Gongan) + '</a>'
}
$beianHtml = $links -join ' · '
$marker = '<!-- beian -->'
foreach ($page in Get-ChildItem $site -Recurse -Filter *.html) {
    $text = [IO.File]::ReadAllText($page.FullName, $utf8)
    if (-not $text.Contains($marker)) { Write-Warning "页脚没有备案号位置：$($page.FullName)"; continue }
    if ($beianHtml) { [IO.File]::WriteAllText($page.FullName, $text.Replace($marker, $beianHtml), $utf8) }
}

# ---- 3. 打包（用系统自带的 tar，避开 Git 里的 GNU tar 不认 C: 路径） ----
$pkg = Join-Path $stage "xiaowo-$stamp.tar.gz"
Invoke-Native (Join-Path $env:SystemRoot 'System32\tar.exe') @('-czf', $pkg, '-C', $site, '.')

# ---- 4. 主机上要跑的脚本（必须是 LF 换行） ----
$remote = Join-Path $stage "xiaowo-deploy-$stamp.sh"
$sh = @'
set -euo pipefail
stamp="$1"; root="$2"
pkg="/tmp/xiaowo-$stamp.tar.gz"
SUDO=""; [ "$(id -u)" -eq 0 ] || SUDO="sudo -n"
rel="$root/releases/$stamp"
$SUDO mkdir -p "$rel"
$SUDO tar --no-same-owner -xzf "$pkg" -C "$rel"
$SUDO find "$rel" -type d -exec chmod 755 {} +
$SUDO find "$rel" -type f -exec chmod 644 {} +
$SUDO ln -sfn "releases/$stamp" "$root/current.new"
$SUDO mv -Tf "$root/current.new" "$root/current"
cd "$root/releases" && ls -1 | sort | head -n -5 | xargs -r $SUDO rm -rf --
rm -f "$pkg" "$0"
echo "OK: $root/current -> releases/$stamp"
'@
[IO.File]::WriteAllText($remote, ($sh -replace "`r", ''), $utf8)

if ($DryRun) {
    Write-Host "只打包，没连主机。"
    Write-Host "  包：$pkg"
    Write-Host "  主机脚本：$remote"
    return
}

# ---- 5. 上传，换上新版本 ----
$sshArgs = @('-p', "$Port"); $scpArgs = @('-P', "$Port")
if ($Key) { $sshArgs += '-i', $Key; $scpArgs += '-i', $Key }
Invoke-Native scp ($scpArgs + @($pkg, $remote, "${Server}:/tmp/"))
Invoke-Native ssh ($sshArgs + @($Server, "bash /tmp/xiaowo-deploy-$stamp.sh $stamp $WebRoot"))
Remove-Item -Recurse -Force $stage
Write-Host "好了：主机上的 $WebRoot/current 已换成新版本（$stamp）。"
