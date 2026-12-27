@echo off
setlocal DisableDelayedExpansion
chcp 65001 >nul
set "MENU_SELF=%~f0"
set "MENU_MODE=Menu"
if /i "%~1"=="--check" set "MENU_MODE=Check"
powershell.exe -NoProfile -Command "try { $code=[IO.File]::ReadAllText($env:MENU_SELF); & ([ScriptBlock]::Create(($code -split '(?m)^:POWERSHELL\r?$',2)[1])) -Mode $env:MENU_MODE } catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }"
if errorlevel 1 (
  if /i not "%MENU_MODE%"=="Check" pause
  exit /b 1
)
exit /b 0
:POWERSHELL
param([ValidateSet('Menu','Key','Direct','Check')]$Mode='Menu',[string]$Address)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$devices=@(foreach ($row in Get-Content -LiteralPath "$(Split-Path -LiteralPath $env:MENU_SELF)\istoreOS-devices.txt" -Encoding UTF8) {
    if ($row -match '^\s*(#|$)') {continue}
    $fields=$row.Trim() -split '\s+',2
    if ($fields[0] -notmatch '^\d{1,3}(\.\d{1,3}){3}$' -or ([ipaddress]$fields[0]).ToString() -ne $fields[0]) {throw "无效地址 $row"}
    [pscustomobject]@{IP=$fields[0];Name=$fields[1]}
})
if (!$devices.Count) {throw '设备清单为空'}
$opts=@('-o','ConnectTimeout=8','-o','StrictHostKeyChecking=ask')
function Install-TailnetFromGitHub {
    $script=@'
set -eu
umask 077
command -v ubus >/dev/null
command -v curl >/dev/null
dir=/root/tailnet-manager
[ ! -L "$dir" ] || exit 1
mkdir -p "$dir"
cd "$dir"
d=$(mktemp -d .update.XXXXXX)
trap 'rm -f "$d/tailnet.sh" "$d/tailnet.sha256" "$d/previous"; rmdir "$d"' EXIT
fetch() {
    curl -q -fsS --connect-timeout 8 --max-time 45 -o "$d/$1" "https://raw.githubusercontent.com/houtong1993/Sing-box-Tailscale/main/$1" ||
    curl -q -fsS --connect-timeout 8 --max-time 45 -H 'Accept: application/vnd.github.raw+json' -o "$d/$1" "https://api.github.com/repos/houtong1993/Sing-box-Tailscale/contents/$1?ref=main"
}
fetch tailnet.sha256
fetch tailnet.sh
( cd "$d" && actual=$(sha256sum tailnet.sh) && expected=$(cat tailnet.sha256) && [ "${actual%% *}" = "${expected%% *}" ] ) || { echo 'SHA256 mismatch' >&2; exit 1; }
sh -n "$d/tailnet.sh"
sh "$d/tailnet.sh" --self-test
if [ -f tailnet.sh ]; then
    if cmp -s tailnet.sh "$d/tailnet.sh"; then echo 'Already current'; exit 0; fi
    cp -p tailnet.sh "$d/previous"
    mv -f "$d/previous" tailnet.previous.sh
fi
mv -f "$d/tailnet.sh" tailnet.sh
'@
    $payload=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($script.Replace([string][char]13,'')))
    & ssh.exe @opts $target "command -v base64 >/dev/null && echo $payload | base64 -d | sh -s"
    if ($LASTEXITCODE) {throw '更新未完成，请检查网络、curl、base64 和校验结果'}
    Write-Host '网关管理程序已就绪。按 1 打开菜单，首次部署再选 1。' -ForegroundColor Green
}
function Install-TailnetKey {
    $dir=Join-Path $HOME '.ssh'
    [void][IO.Directory]::CreateDirectory($dir)
    $key=Join-Path $dir 'id_ed25519'
    if (!(Test-Path -LiteralPath $key) -and (Test-Path -LiteralPath "$dir\id_rsa")) {$key=Join-Path $dir 'id_rsa'}
    if (!(Test-Path -LiteralPath $key)) {
        if (Test-Path -LiteralPath "$key.pub") {throw '仅找到公钥，请先核对本机密钥'}
        & ssh-keygen.exe -t ed25519 -f $key
        if ($LASTEXITCODE) {throw '密钥生成失败'}
    }
    $pub=(Get-Content -LiteralPath "$key.pub" -Raw).Trim()
    if ($pub -cnotmatch '^(ssh-(?:rsa|ed25519) [A-Za-z0-9+/]+=*)(?:\s.*)?$') {throw '公钥格式异常'}
    $plain=$Matches[1]
    $cmd='set -e; umask 077; if [ -d /etc/dropbear ]; then d=/etc/dropbear; else d=/root/.ssh; mkdir -p $d; fi; f=$d/authorized_keys; touch $f; chmod 600 $f; grep -Fq ''KEYDATA'' $f || printf ''\n%s\n'' ''KEYDATA'' >> $f'
    & ssh.exe @opts $target ($cmd.Replace('KEYDATA',$plain))
    if ($LASTEXITCODE) {throw '公钥写入失败'}
    & ssh.exe @opts -o BatchMode=yes -o IdentitiesOnly=yes -i $key $target 'echo SSH-OK'
    if ($LASTEXITCODE) {throw '请检查密钥口令、代理或设备 SSH 配置'}
}
if ($Mode -eq 'Check') {
    Write-Host "清单有效，共 $($devices.Count) 台"
    exit 0
}
function Reset-TailnetHostRecord($IP) {
    $file=Join-Path $HOME '.ssh\known_hosts'
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {Write-Host '没有本机 SSH 主机记录'; return}
    Write-Host "本机保存的 $IP 主机指纹"
    & ssh-keygen.exe -F $IP -l -f $file
    if ($LASTEXITCODE -eq 1) {Write-Host "未找到 $IP 的记录，无需重置"; return}
    if ($LASTEXITCODE) {throw '读取 SSH 主机记录失败'}
    if ((Read-Host "确认设备已重装或更换？输入 YES 删除 $IP 的本机主机记录") -ne 'YES') {Write-Host '已取消'; return}
    & ssh-keygen.exe -R $IP -f $file
    if ($LASTEXITCODE) {throw '重置 SSH 主机记录失败'}
    Write-Host "已重置 $IP 的记录。请选择 [2] 配置免密登录，核对新主机指纹后再接受。"
}
function Write-MenuText($Text,$Color) {
    $style=@{}
    if ($Color -and !$env:NO_COLOR -and ![Console]::IsOutputRedirected) {
        $style.ForegroundColor=$Color
    }
    Write-Host $Text -NoNewline @style
}
function Show-MenuHeader($Title,$Subtitle) {
    Write-Host
    Write-MenuText "  iStoreOS  /  $Title`n" Cyan
    if ($Subtitle) {Write-Host "  $Subtitle"}
    Write-MenuText "  ──────────────────────────────────`n`n" DarkGray
}
$menuColors='Cyan','Green','Yellow','Magenta','Blue','Red'
function Show-MenuItem($Number,$Label,$Position=$Number) {
    $color='Gray'
    if ($Position -gt 0) {
        if ($Position -gt 1) { Write-Host }
        $color=$menuColors[($Position-1) % $menuColors.Count]
    }
    Write-MenuText "  [$Number]  $Label`n" $color
}
function Read-MenuChoice($Back,$Prompt) {
    Write-MenuText "`n  ──────────────────────────────────`n" DarkGray
    Show-MenuItem 0 $Back
    Write-Host "`n  $Prompt > " -NoNewline
    Read-Host
}
while ($true) {
    Show-MenuHeader 'Tailscale 网关 · 选择设备'
    for ($i=0;$i -lt $devices.Count;$i++) {
        Show-MenuItem ($i+1) ("{0}  ·  {1}" -f $devices[$i].Name,$devices[$i].IP)
    }
    $answer=Read-MenuChoice '退出' '请选择设备'
    if ($null -eq $answer -or $answer -eq '0') {exit 0}
    if ($answer -notmatch '^[1-9]\d{0,3}$' -or [int]$answer -gt $devices.Count) {continue}
    $device=$devices[([int]$answer-1)]
    $ip=$device.IP
    $target="root@$ip"
    :actions while ($true) {
        Show-MenuHeader '管理中心' "$($device.Name)  ·  $ip"
        Show-MenuItem 1 'Tailscale 网关菜单（默认）'
        Show-MenuItem 2 '配置 SSH 免密登录'
        Show-MenuItem 3 '重置 SSH 主机记录（重装系统后使用）'
        Show-MenuItem 9 '首次使用/升级管理程序' 4
        $choice=Read-MenuChoice '返回设备选择' '请选择操作'
        if ($null -eq $choice) {exit 0}
        switch ($choice) {
            '0' {break actions}
            '3' { try {Reset-TailnetHostRecord $ip} catch {Write-Host $_.Exception.Message -ForegroundColor Red}; continue actions }
            '2' {
                if ((Read-Host "$target 确认添加本机 SSH 公钥？输入 YES 继续") -eq 'YES') {
                    try {Install-TailnetKey} catch {Write-Host $_.Exception.Message -ForegroundColor Red}
                }
                continue actions
            }
            {$_ -in '','1'} {
                & ssh.exe @opts -t "root@$ip" 'if [ -f /root/tailnet-manager/tailnet.sh ]; then exec sh /root/tailnet-manager/tailnet.sh; else echo 请先返回菜单选择第9项安装管理程序; exit 1; fi'
            }
            '9' {
                if ((Read-Host "$target 确认从 GitHub 安装或升级Tailscale 菜单，保留节点和名单？输入 YES 继续") -eq 'YES') {
                    try {Install-TailnetFromGitHub} catch {Write-Host $_.Exception.Message -ForegroundColor Red}
                }
                continue actions
            }
            default {Write-MenuText "  请输入 1、2、3、9 或 0。`n" Yellow; continue actions}
        }
        if ($LASTEXITCODE) {Write-MenuText "  操作未完成，请核对上方提示。`n" Red}
    }
}
