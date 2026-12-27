#!/bin/sh
# iStoreOS · Sing-box + Tailscale   1.3.2
set -u
set -f
umask 077
base=/etc/sing-box-tailscale
init=/etc/init.d/sing-box-tailscale
say() { printf '%s\n' "$*"; }
paint() {
    if [ "${color:-0}" = 1 ]; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}
notice() { paint "$1" "  $2"; printf '\n'; }
ask() { paint '1;36' "$1"; IFS= read -r answer || exit 0; }
# Only redraw interactive terminals. Keep redirected output as a plain transcript.
screen() {
    ui_cols=${COLUMNS:-40}
    if [ "$interactive" = 1 ]; then
        set -- $(stty size 2>/dev/null || :)
        if [ "$#" = 2 ]; then ui_cols=$2; fi
        printf '\033[2J\033[H'
    fi
    case "$ui_cols" in ''|0|*[!0-9]*) ui_cols=40;; esac
    if [ "$ui_cols" -ge 46 ]; then
        rule='──────────────────────────────────────────'
    elif [ "$ui_cols" -ge 36 ]; then
        rule='────────────────────────────────'
    else
        rule='──────────────────────'
    fi
}
divider() { notice '36' "$rule"; }
heading() {
    if [ "$ui_cols" -ge 46 ]; then
        notice '1;36' "───────────────  $1  ───────────────"
    else
        notice '1;36' "──  $1  ──"
    fi
}
pause_result() {
    if [ "$interactive" = 1 ]; then ask '  按回车继续 › '; fi
}
confirm() { ask "$1 输入 y 确认，回车取消 > "; case "$answer" in y|Y) return 0;; *) notice 93 '已取消。'; return 1;; esac; }
ready() { [ -f "$base/config.json" ] && [ -x "$init" ] || { say '还没有专用网关，请先选 1。'; return 1; }; }
no_routes() {
    if [ -e "$base/site-route-backup" ]; then
        say '重新配置前请先记录远端名单并在远端访问管理中清空。'
        return 1
    fi
}
lan_params() {
    ask '逻辑接口名 [lan] > '; lan=${answer:-lan}
    case "$lan" in *[!a-zA-Z0-9_-]*) say '接口名格式错误。'; return 1;; esac
    ask '本机 LAN IPv4 [回车自动识别] > '; ip=$answer
    case "$ip" in *[!0-9.]*) say '请填写本机 IPv4。'; return 1;; esac
}
install_gateway() {
    no_routes || return
    if [ -e "$base/native-access-backup" ] || [ -e "$base/remote-access-backup.json" ]; then
        say '请先关闭网页、SSH 和本地访问，记录并清空本地名单。旧版配置请先核实备份。'; return
    fi
    if [ -f "$base/config.json" ]; then
        confirm '已存在网关。只加设备请选 2。确定重新配置？' || return
    fi
    lan_params || return
    ask '节点名，英文、数字或短横线 [回车沿用或自动生成] > '; node=$answer
    say '正在预检，请核对输出中的 LAN 地址和网段。首次预检只检查注册配置。'
    LAN_NETWORK="$lan" ROUTER_IP="$ip" NODE_NAME="$node" sh "$tmp/g" --tailnet --check || return 1
    confirm '将配置 DNS、透明转发和自启动。已备份并通过本地 LAN 登录？' || return
    say '如出现授权链接，请在 5 分钟内打开，登录与异地网关相同的 Tailnet。'
    LAN_NETWORK="$lan" ROUTER_IP="$ip" NODE_NAME="$node" AUTH_WAIT=300 sh "$tmp/g" --tailnet
    rc=$?
    case "$rc" in
        0) notice 92 '网关配置完成。请记录上方备份路径。远端访问选 2，本地访问选 3，路由权限选 4。';;
        2) say '授权可能尚未完成，核对上方提示，授权后重新选 1。';;
        *) notice 91 '安装未完成，请检查上方报错和备份路径。';;
    esac
}
get_field() {
    jsonfilter -i "$base/config.json" -e "$1" 2>/dev/null || :
}
load_access() {
    TN_EXPECT=$(sha256sum "$base/config.json") || return 1
    TN_PREV=
    if [ -f "$base/native-access-backup/hosts" ]; then
        TN_PREV=$(cat "$base/native-access-backup/hosts") || return 1
    fi
    flags=$(ucode - "$base/config.json" "$TN_PREV" <<'UCODE'
import { readfile } from "fs";
const c = json(readfile(ARGV[0]));
const ep = c.endpoints?.[0];
if (ep?.tag != "ts-ep" || type(c.outbounds) != "array") exit(1);
const web = length(filter(c.outbounds, o => o.tag == "istoreos-tailnet-luci"));
const routes = ep.advertise_routes ?? [];
if (type(routes) != "array") exit(1);
let share = "off";
if (length(routes)) {
    if (length(routes) == 1 && !match(routes[0], /\/32$/)) share = "all";
    else {
        if (!length(ARGV[1]) || join(" ", map(split(ARGV[1], " "), ip => ip + "/32")) != join(" ", routes))
            exit(1);
        share = "list";
    }
}
printf("%d %d %s\n", web ? 1 : 0, ep.ssh_server?.enabled ? 1 : 0, share);
UCODE
    ) || return 1
    set -- $flags
    [ "$#" = 3 ] || return 1
    TN_WEB=$1 TN_SSH=$2 TN_SHARE=$3 TN_HOSTS=$TN_PREV
    export TN_EXPECT TN_WEB TN_SSH TN_SHARE TN_HOSTS TN_PREV
}
permission() {
    printf '  %s' "$1"
    if [ "$2" = 1 ]; then notice 92 '● 已开启'; else notice 90 '○ 已关闭'; fi
}
summary() {
    set -- $TN_HOSTS
    printf '  本地访问    '
    case "$TN_SHARE" in
        off) paint 90 '○ 已关闭';;
        list) paint 92 '● 指定开放';;
        all) paint 93 '● 全部开放';;
    esac
    if [ "$ui_cols" -ge 40 ]; then printf '  名单 %s 台' "$#"
    else printf '\n  指定名单    %s 台' "$#"; fi
    printf '\n'
    permission '网页管理  ' "$TN_WEB"
    permission 'SSH 管理  ' "$TN_SSH"
}
access() {
    case "$1" in
        w1) TN_WEB=1;; w0) TN_WEB=0;; h1) TN_SSH=1;; h0) TN_SSH=0;;
        all) TN_SHARE=all;;
        off) TN_SHARE=off;;
        list) [ -n "$TN_HOSTS" ] || { say '请先添加设备。'; return; }; TN_SHARE=list;;
        show) numbered "$TN_HOSTS"; return;;
        add)
            ask '本地设备 IPv4，多项空格分隔，添加后切换到指定开放 > '
            case "$answer" in *[!0-9.\ ]*) say '仅支持 IPv4 主机。'; return;; esac
            set -- $answer
            [ "$#" -gt 0 ] || return 0
            TN_HOSTS="${TN_HOSTS:+$TN_HOSTS }$*"
            TN_SHARE=list;;
        del)
            numbered "$TN_HOSTS"
            ask '删除序号 [回车取消] > '
            i=0 next= found=0
            for addr in $TN_HOSTS; do
                i=$((i+1))
                if [ "$i" = "$answer" ]; then found=1; else next="${next:+$next }$addr"; fi
            done
            [ "$found" = 1 ] || { say '未删除。'; return; }
            TN_HOSTS=$next
            if [ -z "$next" ] && [ "$TN_SHARE" = list ]; then TN_SHARE=off; fi;;
        clear) TN_HOSTS=; TN_SHARE=off;;
    esac
    TN_ACTION=$1; export TN_ACTION
    say '拟应用的配置'
    summary
    numbered "$TN_HOSTS"
    if [ "$TN_SHARE" = all ]; then notice 93 '注意，全部开放模式不受指定名单限制。'; fi
    if [ "$TN_SSH" = 1 ]; then notice 93 '内置 SSH 要求专用服务以 root 运行，请核对 SSH 策略。'; fi
    lan_params || return
    set -- --lan-network "$lan"
    if [ -n "$ip" ]; then set -- "$@" --router-ip "$ip"; fi
    sh "$tmp/r" --check "$@" || return 1
    confirm '确认以上权限及名单变更并重启专用服务？远程连接可能中断。' || return
    sh "$tmp/r" "$@" || return 1
    notice 92 '✓ 权限配置已核对完成。'
}
submenu() {
    ready || return
    while :; do
        screen
        case "$1" in
            2)
                notice '1;92' '远端访问管理'
                say '  本地 → 远端'
                divider
                menu_line 92 1 添加远端设备 84
                menu_line 91 2 按序号删除远端设备 203
                menu_line 96 3 查看远端设备名单 81
                menu_line 91 4 清空远端设备名单 203;;
            3|4)
                load_access || { say '无法读取权限配置，请检查 hosts 名单和发布路由是否一致。'; return 1; }
                if [ "$1" = 3 ]; then
                    notice '1;93' '本地访问管理'
                    say '  远端 → 本地'
                    divider; summary; divider
                    menu_line 93 1 开放全部本地设备 221
                    menu_line 92 2 添加设备并指定开放 84
                    menu_line 91 3 按序号删除指定设备 203
                    menu_line 96 4 查看指定名单 81
                    menu_line 94 5 关闭访问（保留名单） 111
                    menu_line 92 6 恢复指定开放 84
                    menu_line 91 7 清空名单并关闭访问 203
                else
                    notice '1;95' '路由访问权限管理'
                    say '  仅通过 Tailscale'
                    divider; summary; divider
                    menu_line 92 1 开启网页管理（LuCI） 84
                    menu_line 93 2 关闭网页管理（LuCI） 221
                    menu_line 92 3 '开启内置 SSH' 84
                    menu_line 93 4 '关闭内置 SSH' 221
                fi;;
        esac
        divider
        menu_line 90 0 返回主菜单 249
        ask '  请选择操作 › '
        case "$1:$answer" in
            *:0) return 0;;
            2:1) routes 2;; 2:2) routes 3;; 2:3) routes 4;; 2:4) routes 7;;
            3:1) access all;; 3:2) access add;; 3:3) access del;; 3:4) access show;;
            3:5) access off;; 3:6) access list;; 3:7) access clear;;
            4:1) access w1;; 4:2) access w0;; 4:3) access h1;; 4:4) access h0;;
            *) notice 93 '请输入菜单中的数字。';;
        esac || notice 91 '操作未完成，请核对上方提示。'
        pause_result
    done
}
numbered() {
    if [ -z "$1" ]; then say '  （空）'; return; fi
    i=0
    for addr in $1; do
        i=$((i+1))
        printf '  %2d  %s\n' "$i" "${addr%/32}"
    done
}
routes() {
    ready || return
    old=$(sh "$tmp/s" --show) || return 1
    case "$old" in 'No managed site routes.') old='';; ''|*[!0-9./[:space:]]*) say '无法核实名单，已停止。'; return 1;; esac
    say '当前远端设备 / 网段'; numbered "$old"
    case "$1" in
        4) return 0;;
        2)
            ask '新增 IPv4 或网段，多项用空格分隔 [回车返回] > '
            case "$answer" in '') return 0;; *[!0-9./[:space:]]*) say '只填 IPv4 或 CIDR，不带端口。'; return 1;; esac
            set -- $answer
            [ "$#" -gt 0 ] || return 0
            next="$old $*";;
        3)
            [ -n "$old" ] || return 0
            ask '要删除的序号 [回车返回] > '
            [ -n "$answer" ] || return 0
            next=; found=0; i=0
            for addr in $old; do
                i=$((i+1))
                if [ "$answer" = "$i" ]; then found=1; say "准备删除 ${addr%/32}"; else next="$next $addr"; fi
            done
            [ "$found" = 1 ] || { say '序号无效，未修改。'; return 0; };;
        7) [ -n "$old" ] || return 0; next=;;
    esac
    say '变更后的完整名单'; numbered "$next"
    set -- $next
    if [ "$#" -eq 0 ]; then
        confirm '将撤销全部附加名单，恢复首次添加前的配置并重启专用服务。' || return
        MENU_EXPECT="$old" sh "$tmp/s" --rollback || return 1
    else
        MENU_EXPECT="$old" sh "$tmp/s" --check "$@" || return 1
        confirm '名单对整个本地 LAN 生效。确定应用并重启专用服务？' || return
        MENU_EXPECT="$old" sh "$tmp/s" --apply "$@" || return 1
    fi
    notice 92 '名单操作完成。请从使用本机作网关的 Wi-Fi 设备测试实际服务端口。'
}
# Keep the menu readable on a 24-line terminal, including without ANSI.
menu_line() {
    case "$2" in 0|1) ;; *) say '';; esac
    if [ "$color" = 1 ]; then
        shade=$1
        case "${TERM:-}" in
            *256color*|*truecolor*|*direct*) shade="38;5;$4" ;;
        esac
        printf '  \033[%sm[%s]  %s\033[0m\n' "$shade" "$2" "$3"
    else
        printf '  [%s]  %s\n' "$2" "$3"
    fi
}
# Display only. Never pass OAuth credentials in process arguments or to gateway scripts.
name_file=/root/.tailnet-menu-name
fetch_name() (
    set +x
    case "$1" in ''|*[!a-zA-Z0-9_-]*) return 1;; esac
    case "$2" in ''|*[!a-zA-Z0-9_-]*) return 1;; esac
    case "$3" in *[!a-zA-Z0-9_.~-]*) return 1;; tskey-client-?*) ;; *) return 1;; esac
    token_json=$(printf 'client_id=%s&client_secret=%s&grant_type=client_credentials&scope=devices%%3Acore%%3Aread' "$2" "$3" |
        curl -q -fs --connect-timeout 2 --max-time 3 --data-binary @- https://api.tailscale.com/api/v2/oauth/token) || return 1
    bearer=$(printf '%s' "$token_json" | jsonfilter -e '@.access_token') || return 1
    case "$bearer" in ''|*[!a-zA-Z0-9_.~-]*) return 1;; esac
    device_json=$(printf 'Authorization: Bearer %s\n' "$bearer" |
        curl -q -fs --connect-timeout 2 --max-time 3 -H @- "https://api.tailscale.com/api/v2/device/$1") || return 1
    got_id=$(printf '%s' "$device_json" | jsonfilter -e '@.nodeId') || return 1
    [ "$got_id" = "$1" ] || return 1
    fqdn=$(printf '%s' "$device_json" | jsonfilter -e '@.name') || return 1
    fqdn=${fqdn%.}
    label=${fqdn%%.*}
    suffix=$(get_field '@.dns.rules[0].domain_suffix[0]')
    case "$label" in ''|-*|*-|*[!a-zA-Z0-9-]*) return 1;; esac
    [ "${#label}" -le 63 ] && [ -n "$suffix" ] && [ "$fqdn" = "$label.${suffix#.}" ] || return 1
    printf '%s\n' "$label"
)
saved_name() (
    set +x
    [ -f "$name_file" ] && [ ! -L "$name_file" ] || return 1
    {
        IFS= read -r sync_id && IFS= read -r sync_client && IFS= read -r sync_secret &&
        IFS= read -r sync_local
    } <"$name_file" || return 1
    [ "$sync_local" = "$1" ] || return 1
    fetch_name "$sync_id" "$sync_client" "$sync_secret"
)
show_name() {
    local_name=$(get_field '@.endpoints[0].hostname')
    if [ -f "$name_file" ]; then
        if display_name=$(saved_name "$local_name" 2>/dev/null); then
            notice 96 "节点名称    $display_name"
        else
            notice 93 '同步不可用，显示本地名称'
        fi
    fi
    printf '  本地名称    %s\n' "$local_name"
}
name_settings() (
    set +x
    notice 96 '节点名称同步 · 仅影响菜单显示'
    menu_line 92 1 '启用或更新只读查询' 84
    menu_line 91 2 '关闭并移除本机凭据' 203
    divider
    menu_line 90 0 返回主菜单 249
    ask '  请选择操作 › '
    case "$answer" in
        0) return 0;;
        2) confirm '仅删除路由器上的同步凭据，云端凭据需另行撤销。' || return 0
           rm -f "$name_file" || return 1
           notice 92 '已关闭名称同步。'; return 0;;
        1) ;;
        *) notice 93 '无效选项。'; return 0;;
    esac
    ready || return 1
    command -v curl >/dev/null && [ -t 0 ] || { notice 91 '需要 curl 和交互式 SSH。'; return 1; }
    sync_local=$(get_field '@.endpoints[0].hostname')
    [ -n "$sync_local" ] || return 1
    say '请使用只授予 devices:core:read 的独立 OAuth 客户端。'
    say '验证后凭据将保存在 /root/.tailnet-menu-name（权限 600）。'
    ask 'Tailscale 设备详情中的 Node ID [回车取消] > '
    sync_id=$answer
    [ -n "$sync_id" ] || return 0
    ask 'OAuth Client ID > '; sync_client=$answer
    tty_saved=$(stty -g) || return 1
    trap 'stty "$tty_saved" 2>/dev/null || :' EXIT
    trap 'exit 1' HUP INT TERM
    stty -echo || return 1
    ask 'OAuth Client Secret（隐藏输入）> '
    stty "$tty_saved" || return 1
    trap - EXIT
    printf '\n'
    sync_secret=$answer
    [ -n "$sync_secret" ] || return 0
    if ! candidate=$(fetch_name "$sync_id" "$sync_client" "$sync_secret" 2>/dev/null); then
        notice 91 '未能验证设备。请检查 Node ID、只读权限、网络及所属 Tailnet，原设置未更改。'
        return 1
    fi
    confirm "管理端名称为 $candidate，本地名称为 $sync_local。确认是同一设备并保存？" || return 0
    [ ! -L "$name_file" ] && [ ! -d "$name_file" ] || return 1
    staging=$(mktemp "$name_file.XXXXXX") || return 1
    trap 'rm -f "$staging"' EXIT
    chmod 600 "$staging" &&
        printf '%s\n' "$sync_id" "$sync_client" "$sync_secret" "$sync_local" >"$staging" &&
        mv -f "$staging" "$name_file" || return 1
    notice 92 '已启用。重新进入主菜单时查询最新名称。'
)
draw_menu() {
    state=未安装; tone=33; setup=安装网关
    if [ -x "$init" ]; then
        setup=重新配置网关
        if "$init" running >/dev/null 2>&1; then
            state=运行中; tone=32
        else
            state=未运行; tone=31
        fi
    fi
    screen
    if [ "$ui_cols" -ge 46 ]; then
        notice '1;36' '╔════════════════════════════════════════╗'
        notice '1;36' '║   Sing-box · Tailscale 组网  v1.3.2  ║'
        notice '1;36' '╚════════════════════════════════════════╝'
    else
        notice '1;36' 'Sing-box · Tailscale'
        notice 96 '组网管理  v1.3.2'
        divider
    fi
    printf '  服务状态  '
    notice "$tone" "● $state"
    if [ -f "$base/config.json" ]; then
        show_name
        heading 访问概览
        if load_access; then
            count=0
            if [ -d "$base/site-route-backup" ]; then
                set -- $(get_field '@.route.rules[0].ip_cidr[*]')
                count=$#
            fi
            notice 92 "远端访问    已添加 $count 项"
            summary
        else
            notice 91 '权限配置读取失败'
        fi
    fi
    heading 功能菜单
    menu_line 96 1 "$setup" 81
    if [ "$ui_cols" -ge 40 ]; then
        menu_line 92 2 '远端访问管理    本地 → 远端' 84
        menu_line 93 3 '本地访问管理    远端 → 本地' 221
    else
        menu_line 92 2 远端访问管理 84
        menu_line 93 3 本地访问管理 221
    fi
    menu_line 95 4 路由访问权限管理 213
    menu_line 36 5 查看服务状态 45
    menu_line 96 6 节点名称同步 81
    divider
    menu_line 90 0 退出 249
    notice 93 '先备份，重启可能断线。'
}
main() {
    color=0 interactive=0
    if [ -t 0 ] && [ -t 1 ] && [ "${TERM:-dumb}" != dumb ] && [ -z "${NO_COLOR:-}" ]; then
        color=1 interactive=1
    fi
    while :; do
        draw_menu
        ask '  请选择操作 [0-6] › '
        case "$answer" in
            1) install_gateway;;
            6) screen; name_settings;;
            2|3|4) if submenu "$answer"; then continue; else notice 91 '无法打开菜单。'; fi;;
            5) if ready; then
                   "$init" status
                   say "  发布路由  $(get_field '@.endpoints[0].advertise_routes[*]')"
                   nft list chain inet istoreos_tailnet_http transparent
               fi;;
            0) exit 0;;
            *) notice 93 '请输入菜单中的数字。';;
        esac || notice 91 '操作未完成，请核对上方信息。'
        pause_result
    done
}
case "${1:-}" in
    --help|-h) say '用法  sh /root/tailnet.sh  （本地 root SSH）'; exit 0;;
    --self-test) ;;
    '') [ "$(id -u)" = 0 ] && command -v ubus >/dev/null || { say '请在 iStoreOS 上使用 root 运行。'; exit 1; };;
    *) say '未知参数。请直接运行 sh /root/tailnet.sh'; exit 1;;
esac
tmp=$(mktemp -d /tmp/tailnet-menu.XXXXXX) || exit 1
trap 'rm -f "$tmp/g" "$tmp/r" "$tmp/s"; rmdir "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
cat > "$tmp/g" <<'TAILNET_END_g' || exit 1
#!/bin/sh
# iStoreOS + PassWall2 with sing-box 1.14 or later.
# Run with --help for portable setup and optional overrides.

set -eu
umask 077

usage() {
    cat <<EOF
Usage: sh $0 [--tailnet | --target MAGICDNS_FQDN] [--check | --list]

By default, enable MagicDNS and TCP/UDP forwarding for the whole Tailnet.
On a new router, authorize Tailscale when prompted.
The LAN device, IPv4 address, subnet and PassWall2 sing-box are detected.
Use --target to configure access to one peer on a router without a Tailnet gateway.
--check validates the candidate configuration without applying it.
--list checks Tailscale authorization and lists discovered peers.
--tailnet enables automatic MagicDNS and TCP/UDP forwarding for the whole Tailnet.

Optional environment overrides:
  LAN_NETWORK   OpenWrt logical network (default: lan)
  LAN_IF        LAN device
  ROUTER_IP     Router IPv4 address
  LAN_CIDR      LAN IPv4 subnet
  TARGET_HOST   Target MagicDNS FQDN (also configurable with --target)
  VIRTUAL_IP    LAN-side virtual IPv4 address
  NODE_NAME     Name to use when registering a new Tailnet node
  SING_BOX_BIN  Persistent path to the installed sing-box executable
  HTTP_PORT     Dedicated local redirect listener (default: 18080)
  HTTPS_PORT    Dedicated local TLS forwarding listener (default: 18443)
  AUTH_WAIT     Seconds to wait for first-time authorization (default: 120)
  TAILNET_POOL  Private /24 for Tailnet name mappings (default: 10.255.240.0/24)
  TAILNET_DNS_PORT  Local split-DNS listener (default: 10535)
EOF
}

die() { printf '%s\n' "$*" >&2; exit 1; }
check_only=0
list_only=0
gateway=0
explicit_target=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --target)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die '--target requires a MagicDNS FQDN.'
            TARGET_HOST=$2
            explicit_target=1
            shift
            ;;
        --check) check_only=1 ;;
        --list) list_only=1 ;;
        --tailnet) gateway=1 ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; die "Unknown option: $1" ;;
    esac
    shift
done
[ "$((check_only + list_only))" -le 1 ] || die 'Use either --check or --list.'

LAN_NETWORK=${LAN_NETWORK:-lan}
AUTH_WAIT=${AUTH_WAIT:-120}

base=/etc/sing-box-tailscale
init=/etc/init.d/sing-box-tailscale
state=$base/state
pw=/tmp/etc/passwall2
dhcp=/etc/config/dhcp
section=dhcp.istoreos_tailnet_http
table=istoreos_tailnet_http
gateway_mark=0x54534c4e
gateway_table=218
gateway_priority=998

ipv4() {
    printf '%s\n' "$1" | awk -F. '
        NR != 1 || NF != 4 { exit 1 }
        { for (i=1;i<=4;i++) if ($i !~ /^(0|[1-9][0-9]*)$/ || $i>255) exit 1 }
    '
}

network_cidr() {
    printf '%s\n' "$1" | awk -F '[./]' '
        NF!=5 { exit 1 }
        {
            bits=$5
            for (i=1; i<=4; i++) {
                kept = bits >= 8 ? 8 : bits
                size = 2^(8-kept)
                octet[i] = int($i/size)*size
                bits -= kept
            }
            printf "%d.%d.%d.%d/%d\n", octet[1], octet[2], octet[3], octet[4], $5
        }
    '
}

existing_setting() {
    [ -f "$base/config.json" ] || return 0
    jsonfilter -i "$base/config.json" -e "$1" 2>/dev/null || true
}

stored_suffix=$(existing_setting '@.dns.rules[0].domain_suffix[0]')
if [ -n "$stored_suffix" ]; then gateway=1; fi
if [ "$gateway" -eq 1 ] && [ "$explicit_target" -eq 1 ]; then
    die 'Tailnet gateway mode discovers its DNS suffix. Omit --target.'
fi
if [ "$explicit_target" -eq 0 ] && [ -z "${TARGET_HOST:-}" ]; then
    gateway=1
fi

[ "$(id -u)" = 0 ] || die 'Run this script as root on iStoreOS.'
[ -x /etc/init.d/passwall2 ] || die 'PassWall2 is required.'
for cmd in uci ubus nft ip netstat curl nslookup dnsmasq readlink jsonfilter; do
    command -v "$cmd" >/dev/null || die "Missing command: $cmd"
done
case "$LAN_NETWORK" in ''|*[!a-zA-Z0-9_-]*) die 'Invalid LAN_NETWORK.' ;; esac
lan_status=$(ubus call "network.interface.$LAN_NETWORK" status 2>/dev/null || true)
detected_if=$(printf '%s' "$lan_status" | jsonfilter -e '@.l3_device' 2>/dev/null || true)
LAN_IF=${LAN_IF:-$detected_if}
if [ -z "$LAN_IF" ]; then
    LAN_IF=$(uci -q get "network.$LAN_NETWORK.device" || true)
fi
case "$LAN_IF" in ''|*[!a-zA-Z0-9_.-]*) die 'LAN device was not detected. Set LAN_NETWORK or LAN_IF.' ;; esac
lan_addresses=$(ip -o -4 addr show dev "$LAN_IF" scope global | awk '$3 == "inet" {print $4}')
if [ -z "${ROUTER_IP:-}" ]; then
    if [ "$LAN_IF" = "$detected_if" ]; then
        ROUTER_IP=$(printf '%s' "$lan_status" | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null || true)
    fi
    if [ -z "${ROUTER_IP:-}" ]; then
        ROUTER_IP=$(printf '%s\n' "$lan_addresses" | awk -F/ 'NR == 1 { print $1 }')
    fi
fi
ipv4 "$ROUTER_IP" || die 'LAN IPv4 address was not detected. Set ROUTER_IP.'
interface_cidr=$(printf '%s\n' "$lan_addresses" | awk -F/ -v address="$ROUTER_IP" '$1 == address {print; exit}')
[ -n "$interface_cidr" ] || die "$ROUTER_IP is not configured on $LAN_IF."
LAN_CIDR=${LAN_CIDR:-$(network_cidr "$interface_cidr")}
case "$LAN_CIDR" in
    *[!0-9./]*|*/*/*|[^0-9]*|*/) die 'Invalid LAN CIDR.' ;;
    */*) ipv4 "${LAN_CIDR%/*}" && [ "${LAN_CIDR#*/}" -le 32 ] || die 'Invalid LAN CIDR.' ;;
    *) die 'LAN_CIDR must include the prefix length.' ;;
esac
if [ -z "${TARGET_HOST:-}" ]; then
    TARGET_HOST=$(uci -q get "$section.name" || true)
    if [ -z "$TARGET_HOST" ]; then
        TARGET_HOST=$(existing_setting '@.inbounds[0].override_address')
    fi
fi
if [ -z "${NODE_NAME:-}" ]; then
    NODE_NAME=$(existing_setting '@.endpoints[0].hostname')
    if [ -z "$NODE_NAME" ]; then
        mac_suffix=$(awk -F: 'NF == 6 { print $4 $5 $6 }' "/sys/class/net/$LAN_IF/address")
        : "${mac_suffix:=$(printf '%s' "$ROUTER_IP" | tr -d .)}"
        NODE_NAME=istoreos-sbox-$mac_suffix
    fi
fi
case "$NODE_NAME" in ''|*[!a-zA-Z0-9-]*) die 'Invalid NODE_NAME.' ;; esac
valid_target() {
    case "$1" in
        *[!a-z0-9.-]*|.*|*..*|*.) return 1 ;;
        *.ts.net) return 0 ;;
        *) return 1 ;;
    esac
}
case "$AUTH_WAIT" in ''|*[!0-9]*) die 'AUTH_WAIT must be seconds.' ;; esac
[ "$AUTH_WAIT" -le 900 ] || die 'AUTH_WAIT must be at most 900 seconds.'

port_valid() {
    case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}
HTTP_PORT=${HTTP_PORT:-}
if [ -z "$HTTP_PORT" ] && [ -f "$init" ]; then
    HTTP_PORT=$(sed -nE '/procd_set_param command .*uhttpd/s/.*-p .+:([0-9]+).*/\1/p' "$init")
fi
HTTP_PORT=${HTTP_PORT:-18080}
HTTPS_PORT=${HTTPS_PORT:-$(existing_setting '@.inbounds[0].listen_port')}
HTTPS_PORT=${HTTPS_PORT:-18443}
TAILNET_DNS_PORT=${TAILNET_DNS_PORT:-$(existing_setting '@.inbounds[1].listen_port')}
TAILNET_DNS_PORT=${TAILNET_DNS_PORT:-10535}
port_valid "$HTTP_PORT" && port_valid "$HTTPS_PORT" && [ "$HTTP_PORT" -ne "$HTTPS_PORT" ] ||
    die 'HTTP_PORT and HTTPS_PORT must be distinct unprivileged TCP ports.'

bin=${SING_BOX_BIN:-}
if [ -z "$bin" ]; then
    configured_bin=$(uci -q get 'passwall2.@global_app[0].sing_box_file' || true)
    for candidate in "$pw/bin/sing-box" "$configured_bin" "$(command -v sing-box || true)"; do
        if [ -x "$candidate" ]; then
            bin=$candidate
            break
        fi
    done
fi
[ -n "$bin" ] || die 'No installed PassWall2 sing-box binary was found.'
bin=$(readlink -f "$bin") || die 'Cannot locate the sing-box binary.'
case "$bin" in /*[!a-zA-Z0-9/_.-]*|/tmp/*|/var/run/*) die 'Set SING_BOX_BIN to a persistent binary path.' ;; esac
[ -x "$bin" ] || die "Cannot execute sing-box at $bin."
program=${bin##*/}
"$bin" version | grep -qw with_tailscale || die 'This sing-box build lacks with_tailscale.'
[ -x /usr/sbin/uhttpd ] || die 'Missing /usr/sbin/uhttpd.'
run_user=sing-box
if ! id "$run_user" >/dev/null 2>&1; then run_user=nobody; fi
run_group=$(id -gn "$run_user") || die 'No unprivileged service account is available.'
if [ -d "$state" ] && [ "$(stat -c %u "$state")" != "$(id -u "$run_user")" ]; then
    die "Existing Tailscale state is not owned by $run_user."
fi

passwall_nft=0
if nft list table inet passwall2 >/dev/null 2>&1; then
    passwall_nft=1
fi
virtual_ip_available() {
    ipv4 "$1" || return 1
    case "$1" in
        10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|192.168.*) ;;
        *) return 1 ;;
    esac
    route=$(ip -4 route get fibmatch "$1" 2>/dev/null) || return 1
    case "$route" in 'default via '*) ;; *) return 1 ;; esac
    if [ "$passwall_nft" -eq 1 ]; then
        nft get element inet passwall2 psw2_direct "{ $1 }" >/dev/null 2>&1 || return 1
    fi
}
if [ -z "${VIRTUAL_IP:-}" ]; then
    VIRTUAL_IP=$(uci -q get "$section.ip" || true)
fi
if [ -z "$VIRTUAL_IP" ]; then
    for address in 10.255.254.254 172.31.255.254 192.168.254.254; do
        if virtual_ip_available "$address"; then VIRTUAL_IP=$address; break; fi
    done
fi
virtual_ip_available "$VIRTUAL_IP" ||
    die 'No compatible virtual IPv4 address found. Set VIRTUAL_IP to an unused private IPv4 address outside your routed networks.'
lock=/var/lock/istoreos-tailnet-web.lock
mkdir "$lock" 2>/dev/null || die "Another installation is running, or $lock needs inspection."
work=
snapshot=
dns_changed=0
service_changed=0
old_running=0
old_enabled=0
keep_service=0
bootstrap_running=0
bootstrap_resume=0

worker_start() {
    "$1" -C "$2" -x "$3"
}

worker_has_config() {
    [ -r "/proc/$1/cmdline" ] &&
        tr '\000' '\n' 2>/dev/null <"/proc/$1/cmdline" | grep -Fxq "$2"
}

worker_restart() {
    worker_bin=$1
    worker_file=$2
    pid_file=$3
    if [ -s "$pid_file" ]; then
        worker_pid=$(cat "$pid_file")
        case "$worker_pid" in ''|*[!0-9]*) return 1 ;; esac
        [ "$worker_pid" -gt 1 ] || return 1
        if kill -0 "$worker_pid" 2>/dev/null; then
            worker_has_config "$worker_pid" "$worker_file" || return 1
            kill -TERM "$worker_pid" || return 1
            attempts=0
            while worker_has_config "$worker_pid" "$worker_file"; do
                [ "$attempts" -lt 5 ] || return 1
                sleep 1
                attempts=$((attempts + 1))
            done
        fi
    fi
    worker_start "$worker_bin" "$worker_file" "$pid_file"
}

restore_file() {
    if [ -f "$1" ]; then cp -p "$1" "$2"; else rm -f "$2"; fi
}

close_bootstrap() {
    if [ "$bootstrap_running" -eq 1 ]; then
        "$work/istoreos-tailnet-bootstrap" stop >/dev/null 2>&1 || return 1
        bootstrap_running=0
    fi
    if [ "$bootstrap_resume" -eq 1 ]; then
        "$init" start || return 1
        bootstrap_resume=0
    fi
}

cleanup() {
    result=$?
    trap - EXIT HUP INT TERM
    set +e
    recovery=0
    if ! close_bootstrap; then
        printf '%s\n' 'Could not restore the Tailscale service after discovery.' >&2
        result=1
    fi
    if [ "$result" -ne 0 ] && [ "$keep_service" -eq 0 ] && [ -n "$snapshot" ]; then
        if [ "$dns_changed" -eq 1 ]; then
            uci revert dhcp
            cp -p "$snapshot/dhcp" "$dhcp" || recovery=1
            /etc/init.d/dnsmasq reload || recovery=1
            while read -r conf pidfile binary name port; do
                [ -f "$snapshot/$name.changed" ] || continue
                cp -p "$snapshot/$name.dnsmasq" "$conf" || recovery=1
                worker_restart "$binary" "$conf" "$pidfile" || recovery=1
            done <"$snapshot/workers"
        fi
        if [ "$service_changed" -eq 1 ]; then
            "$init" stop >/dev/null 2>&1
            nft destroy table inet "$table" || recovery=1
            "$init" disable >/dev/null 2>&1
            restore_file "$snapshot/config.json" "$base/config.json" || recovery=1
            restore_file "$snapshot/istoreos-web.nft" "$base/istoreos-web.nft" || recovery=1
            restore_file "$snapshot/capabilities.json" "$base/capabilities.json" || recovery=1
            restore_file "$snapshot/index.cgi" "$base/redirect/index.cgi" || recovery=1
            restore_file "$snapshot/service.init" "$init" || recovery=1
            if [ "$old_running" -eq 1 ]; then "$init" start || recovery=1; fi
            if [ "$old_enabled" -eq 1 ]; then "$init" enable || recovery=1; fi
        fi
        if [ "$recovery" -eq 0 ]; then
            printf 'Configuration rolled back. Backup: %s\n' "$snapshot" >&2
        else
            printf 'Rollback needs attention. Backup: %s\n' "$snapshot" >&2
        fi
    fi
    if [ -n "$work" ]; then
        rm -f "$work"/config.json "$work"/rules.nft "$work"/init "$work"/index.cgi "$work"/dns-record.conf "$work"/workers \
            "$work"/bootstrap.json "$work"/istoreos-tailnet-bootstrap "$work"/peers "$work"/online "$work"/peer-status \
            "$work"/capabilities.json
        rmdir "$work"
    fi
    rmdir "$lock"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ "$list_only" -eq 0 ]; then
    if [ -e "$base/site-route-backup" ] || [ -L "$base/site-route-backup" ]; then
        die 'Save the list with istoreos-tailnet-site-route.sh --show, then run that script with --rollback first.'
    fi
    if [ -e "$base/native-access-backup" ] || [ -L "$base/native-access-backup" ] ||
       [ -e "$base/remote-access-backup.json" ] || [ -L "$base/remote-access-backup.json" ]; then
        die 'Remote access is installed. Roll it back with the matching remote script before reinstalling the gateway.'
    fi
fi
work=$(mktemp -d)

if [ -f "$base/config.json" ]; then
    grep -Fq "$state" "$base/config.json" || die 'The dedicated service has an unfamiliar configuration.'
    tags=$(existing_setting '@.endpoints[*].tag')
    [ "$tags" = ts-ep ] || die 'The existing configuration contains unrelated endpoints.'
    tags=$(existing_setting '@.inbounds[*].tag')
    case "$tags" in
        ''|istoreos-https-in|'tailnet-transparent
tailnet-dns') ;;
        *) die 'The existing configuration contains unrelated inbounds.' ;;
    esac
fi

ensure_state() {
    if [ ! -d "$state" ]; then
        mkdir -p "$base"
        chmod 0755 "$base"
        mkdir -m 0700 "$state"
        chown "$run_user:$run_group" "$state"
    fi
}

login_url_for_config() {
    for pid in $(pidof "$program"); do
        if tr '\000' '\n' <"/proc/$pid/cmdline" 2>/dev/null | grep -Fxq "$1"; then
            logread | grep -F "$program[$pid]" | grep -F 'Waiting for authentication:' | tail -n 1 |
                sed -nE 's/.*(https:\/\/login\.tailscale\.com\/[A-Za-z0-9/_-]+).*/\1/p'
            return
        fi
    done
}

discover_peers() {
    for cmd in hexdump timeout logread; do
        command -v "$cmd" >/dev/null || die "Missing command for peer discovery: $cmd"
    done
    api_port=
    for candidate in 49273 49274 49275 49276 49277; do
        if [ "$candidate" -eq "$HTTP_PORT" ] || [ "$candidate" -eq "$HTTPS_PORT" ]; then continue; fi
        if ! netstat -lnt | grep -q ":$candidate "; then api_port=$candidate; break; fi
    done
    [ -n "$api_port" ] || die 'No local port is available for Tailscale discovery.'
    api_secret=$(hexdump -n 32 -e '32/1 "%02x"' /dev/urandom)
    [ "${#api_secret}" -eq 64 ] || die 'Could not generate the local API secret.'
    cat >"$work/bootstrap.json" <<EOF
{
  "log": {"level": "info"},
  "endpoints": [{
    "type": "tailscale", "tag": "ts-ep", "hostname": "$NODE_NAME",
    "state_directory": "$state", "taildrop_directory": "$state/Taildrop",
    "system_interface": false
  }],
  "services": [{
    "type": "api", "listen": "127.0.0.1", "listen_port": $api_port,
    "secret": "$api_secret", "dashboard": false
  }]
}
EOF
    "$bin" check -c "$work/bootstrap.json"
    if [ "$check_only" -eq 1 ]; then
        printf 'Discovery configuration checks passed. LAN: %s %s on %s\n' "$ROUTER_IP" "$LAN_CIDR" "$LAN_IF"
        return
    fi
    cat >"$work/istoreos-tailnet-bootstrap" <<EOF
#!/bin/sh /etc/rc.common
USE_PROCD=1
start_service() {
    procd_open_instance
    procd_set_param command '$bin' run -c '$work/bootstrap.json'
    procd_set_param user '$run_user'
    procd_set_param group '$run_group'
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}
EOF
    ensure_state
    chmod 0711 "$work"
    chown "$run_user:$run_group" "$work/bootstrap.json"
    chmod 0600 "$work/bootstrap.json"
    chmod 0700 "$work/istoreos-tailnet-bootstrap"
    if [ -x "$init" ] && "$init" status >/dev/null 2>&1; then
        bootstrap_resume=1
        "$init" stop
    fi
    bootstrap_running=1
    "$work/istoreos-tailnet-bootstrap" start
    printf '%s\n' 'Checking Tailscale authorization...'
    began=$(date +%s)
    discovered_login=
    while :; do
        if BOX_API_URL="http://127.0.0.1:$api_port" BOX_API_SECRET="$api_secret" \
            timeout 3 "$bin" api tailscale status 2>/dev/null | grep -Eq 'State:[[:space:]]+Running'; then
            break
        fi
        if [ -z "$discovered_login" ]; then
            discovered_login=$(login_url_for_config "$work/bootstrap.json")
            if [ -n "$discovered_login" ]; then
                printf 'Authorize this Tailscale node, then return here:\n%s\n' "$discovered_login"
                began=$(date +%s)
            fi
        fi
        elapsed=$(($(date +%s) - began))
        if [ -n "$discovered_login" ]; then
            [ "$elapsed" -lt "$AUTH_WAIT" ] || die 'Authorization timed out. Rerun the script to try again.'
        else
            [ "$elapsed" -lt 30 ] || die 'Tailscale did not report its login status. Check network access and logread.'
        fi
        sleep 1
    done
    printf '%s\n' 'Tailscale is online. Looking up Tailnet peers...'
    attempts=0
    while :; do
        # sing-box prints the local node first, followed by peer FQDN, IP and online status.
        if BOX_API_URL="http://127.0.0.1:$api_port" BOX_API_SECRET="$api_secret" \
            timeout 3 "$bin" api tailscale peer list >"$work/peer-status" 2>/dev/null; then
            self_host=$(awk -F '\t' 'NR==1 {sub(/\.$/, "", $1); print $1}' "$work/peer-status")
            awk -F '\t' '
                NR > 1 && $1 ~ /^[a-z0-9.-]+\.ts\.net\.?$/ {
                    sub(/\.$/, "", $1)
                    print $1, $2, $3
                }
            ' "$work/peer-status" >"$work/peers"
            awk '$3 == "yes" {print $1, $2}' "$work/peers" >"$work/online"
            if [ "$list_only" -eq 1 ]; then
                if [ -s "$work/online" ]; then break; fi
            elif valid_target "$self_host"; then
                break
            fi
        fi
        attempts=$((attempts + 1))
        if [ "$attempts" -ge 12 ]; then break; fi
        sleep 1
    done
    close_bootstrap || die 'Could not restore the Tailscale service after discovery.'
    if [ "$list_only" -eq 1 ]; then
        if [ -s "$work/peers" ]; then
            printf '%s\n' 'MAGICDNS_HOST IPv4 ONLINE'
            cat "$work/peers"
        else
            printf '%s\n' 'No Tailnet peers with MagicDNS names were found.'
        fi
        return
    fi
    if [ "$gateway" -eq 1 ]; then
        valid_target "${self_host:-}" || die 'The authorized Tailnet did not report a MagicDNS suffix.'
        gateway_suffix=${self_host#*.}
        gateway_probe_name=$(awk 'NR==1 {print $1}' "$work/online")
        gateway_probe_name=${gateway_probe_name:-$self_host}
        printf 'Tailnet MagicDNS suffix: %s\n' "$gateway_suffix"
        return
    fi
}

gateway_suffix=${stored_suffix#.}
gateway_probe_name=$TARGET_HOST
if [ "$list_only" -eq 1 ] ||
    { [ "$gateway" -eq 1 ] && [ -z "$gateway_suffix" ] && [ "$check_only" -eq 0 ]; }; then
    discover_peers
    if [ "$list_only" -eq 1 ]; then exit 0; fi
fi
if [ -n "$TARGET_HOST" ]; then
    valid_target "$TARGET_HOST" || die 'The target must be a valid MagicDNS FQDN ending in .ts.net.'
fi
if [ "$gateway" -eq 1 ]; then
    gateway_suffix=${gateway_suffix:-${TARGET_HOST#*.}}
    if [ -z "$gateway_suffix" ] && [ "$check_only" -eq 1 ]; then
        discover_peers
        exit 0
    fi
    valid_target "$gateway_suffix" || die 'Invalid MagicDNS suffix.'
    if [ -n "$TARGET_HOST" ]; then
        case "$TARGET_HOST" in *."$gateway_suffix") ;; *) die 'The existing host is outside the authorized Tailnet.' ;; esac
    fi
    dns_rule=/$gateway_suffix/127.0.0.1#$TAILNET_DNS_PORT
    dns_extra_rule="rebind-domain-ok=/$gateway_suffix/"
    record=
    [ -x /sbin/ujail ] || die 'The TCP/UDP gateway requires OpenWrt ujail.'
    port_valid "$TAILNET_DNS_PORT" && [ "$TAILNET_DNS_PORT" -ne "$HTTP_PORT" ] &&
        [ "$TAILNET_DNS_PORT" -ne "$HTTPS_PORT" ] || die 'Invalid or conflicting TAILNET_DNS_PORT.'
    TAILNET_POOL=${TAILNET_POOL:-$(existing_setting '@.dns.servers[2].inet4_range')}
    TAILNET_POOL=${TAILNET_POOL:-10.255.240.0/24}
    pool_ip=${TAILNET_POOL%/24}
    virtual_ip_available "$pool_ip" && [ "${pool_ip##*.}" = 0 ] &&
        [ "$TAILNET_POOL" = "$pool_ip/24" ] || die 'TAILNET_POOL must be a free private IPv4 /24.'
    virtual_ip_available "${pool_ip%.*}.255" || die 'The Tailnet pool conflicts with routing or PassWall2.'
    [ -z "$(ip -4 route show table all root "$TAILNET_POOL")" ] ||
        die 'An existing route is inside TAILNET_POOL.'
    [ "${VIRTUAL_IP%.*}" != "${pool_ip%.*}" ] || die 'TAILNET_POOL overlaps the single-host address.'
    gateway_probe_name=${gateway_probe_name:-$NODE_NAME.$gateway_suffix}
    policy_rule=$(ip -4 rule show pref "$gateway_priority")
    if [ -n "$policy_rule" ]; then
        [ -n "$stored_suffix" ] &&
            printf '%s\n' "$policy_rule" | grep -Eq "^[0-9]+:[[:space:]]+from all fwmark $gateway_mark lookup $gateway_table$" ||
            die "IPv4 policy rule priority $gateway_priority is already in use."
    elif [ -n "$(ip -4 route show table "$gateway_table" 2>/dev/null || true)" ]; then
        die "IPv4 routing table $gateway_table is already in use."
    fi
else
    dns_rule=/$TARGET_HOST/
    dns_extra_rule=
    record="host-record=$TARGET_HOST,$VIRTUAL_IP"
fi
local_rule="server=$dns_rule"

if [ "$gateway" -eq 1 ]; then
    legacy_route=
    if [ -n "$TARGET_HOST" ]; then
        legacy_route="{\"inbound\":[\"tailnet-transparent\"],\"ip_cidr\":[\"$VIRTUAL_IP/32\"],\"action\":\"route-options\",\"override_address\":\"$TARGET_HOST\"},"
    fi
    cat >"$work/config.json" <<EOF
{
  "log":{"level":"info"},
  "inbounds":[
    {"type":"tproxy","tag":"tailnet-transparent","listen":"127.0.0.1","listen_port":$HTTPS_PORT},
    {"type":"direct","tag":"tailnet-dns","listen":"127.0.0.1","listen_port":$TAILNET_DNS_PORT}
  ],
  "endpoints":[{
    "type":"tailscale","tag":"ts-ep","hostname":"$NODE_NAME",
    "state_directory":"$state","taildrop_directory":"$state/Taildrop",
    "system_interface":false,"domain_resolver":"system-dns"
  }],
  "dns":{
    "servers":[
      {"type":"local","tag":"system-dns"},
      {"type":"tailscale","tag":"tailnet-magicdns","endpoint":"ts-ep"},
      {"type":"fakeip","tag":"tailnet-virtual-ip","inet4_range":"$TAILNET_POOL"}
    ],
    "rules":[
      {"inbound":["tailnet-dns"],"domain_suffix":[".$gateway_suffix"],"query_type":["A"],"action":"evaluate","server":"tailnet-magicdns","tag":"known-node","disable_cache":true},
      {"inbound":["tailnet-dns"],"match_response":"known-node","ip_accept_any":true,"action":"route","server":"tailnet-virtual-ip","rewrite_ttl":60},
      {"inbound":["tailnet-dns"],"match_response":"known-node","action":"respond"},
      {"inbound":["tailnet-dns"],"domain_suffix":[".$gateway_suffix"],"action":"predefined","rcode":"NOERROR"},
      {"inbound":["tailnet-dns"],"action":"reject"}
    ],
    "final":"system-dns"
  },
  "outbounds":[{"type":"block","tag":"blocked"}],
  "route":{
    "rules":[
      {"inbound":["tailnet-dns"],"action":"hijack-dns"},
      $legacy_route
      {"inbound":["tailnet-transparent"],"domain_suffix":[".$gateway_suffix"],"action":"resolve","server":"tailnet-magicdns","strategy":"ipv4_only","disable_cache":true,"timeout":"5s"},
      {"inbound":["tailnet-transparent"],"domain_suffix":[".$gateway_suffix"],"action":"route","outbound":"ts-ep"}
    ],
    "final":"blocked"
  },
  "experimental":{"cache_file":{"enabled":true,"path":"$state/gateway.db","store_fakeip":true}}
}
EOF
    cat >"$work/capabilities.json" <<'EOF'
{"bounding":["CAP_NET_RAW","CAP_NET_BIND_SERVICE"],"effective":["CAP_NET_RAW","CAP_NET_BIND_SERVICE"],"ambient":["CAP_NET_RAW","CAP_NET_BIND_SERVICE"],"permitted":["CAP_NET_RAW","CAP_NET_BIND_SERVICE"],"inheritable":["CAP_NET_RAW","CAP_NET_BIND_SERVICE"]}
EOF
    legacy_redirect=
    legacy_accept=
    tproxy_destinations=$TAILNET_POOL
    legacy_bypass=
    if [ -n "$TARGET_HOST" ]; then
        tproxy_destinations="{ $TAILNET_POOL, $VIRTUAL_IP }"
        legacy_bypass="ip daddr $VIRTUAL_IP tcp dport 80 return"
        legacy_redirect="iifname \"$LAN_IF\" ip saddr $LAN_CIDR ip daddr $VIRTUAL_IP tcp dport 80 counter dnat ip to $ROUTER_IP:$HTTP_PORT"
        legacy_accept="iifname \"$LAN_IF\" ip saddr $LAN_CIDR tcp dport $HTTP_PORT ct status dnat ct original ip daddr $VIRTUAL_IP ct original proto-dst 80 accept"
    fi
    cat >"$work/rules.nft" <<EOF
destroy table inet $table
table inet $table {
    chain transparent {
        type filter hook prerouting priority mangle; policy accept;
        $legacy_bypass
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $tproxy_destinations meta l4proto { tcp, udp } counter tproxy ip to 127.0.0.1:$HTTPS_PORT meta mark set $gateway_mark accept
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $tproxy_destinations meta l4proto { tcp, udp } drop
    }
    chain lan_redirect {
        type nat hook prerouting priority dstnat + 1; policy accept;
        $legacy_redirect
    }
    chain listener_guard {
        type filter hook input priority filter - 1; policy accept;
        $legacy_accept
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $tproxy_destinations meta mark $gateway_mark accept
        iifname != "lo" ip daddr { $ROUTER_IP, 127.0.0.1 } meta l4proto { tcp, udp } th dport { $HTTP_PORT, $HTTPS_PORT, $TAILNET_DNS_PORT } drop
    }
}
EOF
else
cat >"$work/config.json" <<EOF
{
  "log": {"level": "info"},
  "inbounds": [{
    "type": "direct", "tag": "istoreos-https-in",
    "listen": "$ROUTER_IP", "listen_port": $HTTPS_PORT, "network": "tcp",
    "override_address": "$TARGET_HOST", "override_port": 443
  }],
  "endpoints": [{
    "type": "tailscale", "tag": "ts-ep", "hostname": "$NODE_NAME",
    "state_directory": "$state", "taildrop_directory": "$state/Taildrop",
    "accept_routes": true, "system_interface": false,
    "domain_resolver": "system-dns"
  }],
  "dns": {
    "servers": [
      {"type": "local", "tag": "system-dns"},
      {"type": "tailscale", "tag": "tailnet-magicdns", "endpoint": "ts-ep"}
    ],
    "final": "system-dns"
  },
  "outbounds": [{"type": "block", "tag": "blocked"}],
  "route": {
    "rules": [
      {"inbound": ["istoreos-https-in"], "action": "resolve", "server": "tailnet-magicdns", "strategy": "ipv4_only", "disable_cache": true, "timeout": "5s"},
      {"inbound": ["istoreos-https-in"], "action": "route", "outbound": "ts-ep"}
    ],
    "final": "blocked"
  }
}
EOF

cat >"$work/rules.nft" <<EOF
destroy table inet $table
table inet $table {
    chain lan_redirect {
        type nat hook prerouting priority dstnat + 1; policy accept;
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $VIRTUAL_IP tcp dport 80 counter dnat ip to $ROUTER_IP:$HTTP_PORT
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $VIRTUAL_IP tcp dport 443 counter dnat ip to $ROUTER_IP:$HTTPS_PORT
    }
    chain listener_guard {
        type filter hook input priority filter - 1; policy accept;
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $ROUTER_IP tcp dport $HTTP_PORT ct status dnat ct original ip daddr $VIRTUAL_IP ct original proto-dst 80 accept
        iifname "$LAN_IF" ip saddr $LAN_CIDR ip daddr $ROUTER_IP tcp dport $HTTPS_PORT ct status dnat ct original ip daddr $VIRTUAL_IP ct original proto-dst 443 accept
        iifname "lo" ip saddr $ROUTER_IP ip daddr $ROUTER_IP tcp dport $HTTPS_PORT accept
        ip daddr $ROUTER_IP tcp dport { $HTTP_PORT, $HTTPS_PORT } counter drop
    }
}
EOF
fi

cat >"$work/init" <<EOF
#!/bin/sh /etc/rc.common
START=99
USE_PROCD=1

start_service() {
    if [ '$gateway' -eq 1 ]; then
        policy=\$(ip -4 rule show pref '$gateway_priority') || return 1
        if [ -z "\$policy" ]; then
            [ -z "\$(ip -4 route show table '$gateway_table' 2>/dev/null)" ] || return 1
            ip -4 route add local 0.0.0.0/0 dev lo table '$gateway_table' || return 1
            if ! ip -4 rule add pref '$gateway_priority' fwmark '$gateway_mark' lookup '$gateway_table'; then
                ip -4 route del local 0.0.0.0/0 dev lo table '$gateway_table'
                return 1
            fi
        else
            printf '%s\n' "\$policy" | grep -Eq '^[0-9]+:[[:space:]]+from all fwmark $gateway_mark lookup $gateway_table\$' || return 1
        fi
    fi
    nft -f '$base/istoreos-web.nft' || return 1

    procd_open_instance https-tunnel
    if [ '$gateway' -eq 1 ]; then
        procd_set_param command /sbin/ujail -C '$base/capabilities.json' -U '$run_user' -G '$run_group' -- '$bin' run -c '$base/config.json'
    else
        procd_set_param command '$bin' run -c '$base/config.json'
        procd_set_param user '$run_user'
        procd_set_param group '$run_group'
    fi
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param respawn 3600 5 5
    procd_close_instance

    if [ -n '$TARGET_HOST' ]; then
        procd_open_instance http-redirect
        procd_set_param command /usr/sbin/uhttpd -f -p '$ROUTER_IP:$HTTP_PORT' -h '$base/redirect' -I index.cgi -x / -D -E /index.cgi
        procd_set_param user '$run_user'
        procd_set_param group '$run_group'
        procd_set_param stderr 1
        procd_set_param respawn 3600 5 5
        procd_close_instance
    fi
}

stop_service() {
    nft destroy table inet '$table'
    if [ '$gateway' -eq 1 ]; then
        if ip -4 rule del pref '$gateway_priority' fwmark '$gateway_mark' lookup '$gateway_table' 2>/dev/null; then
            ip -4 route del local 0.0.0.0/0 dev lo table '$gateway_table' 2>/dev/null || true
        fi
    fi
}
EOF

cat >"$work/index.cgi" <<EOF
#!/bin/sh
printf 'Status: 302 Found\r\nLocation: https://$TARGET_HOST/\r\nCache-Control: no-store\r\nContent-Length: 0\r\n\r\n'
EOF

printf '%s\n' "$record" "$local_rule" "$dns_extra_rule" | sed '/^$/d' >"$work/dns-record.conf"
"$bin" check -c "$work/config.json"
sh -n "$work/init"
sh -n "$work/index.cgi"
nft -c -f "$work/rules.nft"
dnsmasq --test -C "$work/dns-record.conf"

[ -z "$(uci changes dhcp)" ] || die 'Resolve pending UCI changes in dhcp first.'
if uci -q get "$section" >/dev/null; then
    [ "$(uci -q get "$section.name")" = "$TARGET_HOST" ] &&
        [ "$(uci -q get "$section.ip")" = "$VIRTUAL_IP" ] ||
        die "The existing $section belongs to a different host or virtual IP."
fi

: >"$work/workers"
for conf in "$pw"/acl/*_dnsmasq.conf; do
    [ -f "$conf" ] || continue
    name=${conf##*/}
    name=${name%_dnsmasq.conf}
    case "$name" in ''|*[!a-zA-Z0-9_.-]*) die "Unexpected PassWall2 DNS worker name: $name" ;; esac
    pidfile=${conf%.conf}.pid
    binary=$pw/bin/dnsmasq_$name
    [ -s "$pidfile" ] && [ -x "$binary" ] || continue
    pid=$(cat "$pidfile")
    case "$pid" in ''|*[!0-9]*) die "Unexpected PID file: $pidfile" ;; esac
    if ! kill -0 "$pid" 2>/dev/null; then continue; fi
    tr '\000' '\n' <"/proc/$pid/cmdline" | grep -Fxq "$conf" ||
        die "Unexpected process owns $pidfile."
    port=$(sed -n 's/^port=//p' "$conf")
    case "$port" in ''|*[!0-9]*) die "Cannot detect DNS port in $conf." ;; esac
    printf '%s %s %s %s %s\n' "$conf" "$pidfile" "$binary" "$name" "$port" >>"$work/workers"
done
if nft list chain inet passwall2 PSW2_DNS 2>/dev/null | grep -q 'redirect to'; then
    [ -s "$work/workers" ] || die 'PassWall2 redirects DNS, but no supported active DNS worker was found.'
fi
if [ -x "$init" ]; then
    if "$init" status >/dev/null 2>&1; then old_running=1; fi
    if "$init" enabled; then old_enabled=1; fi
fi
ports="$HTTP_PORT $HTTPS_PORT"
if [ "$gateway" -eq 1 ]; then ports="$ports $TAILNET_DNS_PORT"; fi
for port in $ports; do
    listener=$(netstat -lntp 2>/dev/null | awk -v suffix=":$port" '
        $4 ~ (suffix "$") && $6 == "LISTEN" {print $7; exit}
    ')
    if [ -z "$listener" ]; then continue; fi
    pid=${listener%%/*}
    if [ "$old_running" -eq 1 ] && [ -r "/proc/$pid/cmdline" ] &&
        tr '\000' '\n' <"/proc/$pid/cmdline" | grep -Fxq -e "$base/config.json" -e "$base/redirect"; then
        continue
    fi
    die "TCP port $port is already in use. Set HTTP_PORT or HTTPS_PORT to a free port."
done
if [ "$check_only" -eq 1 ]; then
    printf 'Checks passed. sing-box: %s\n' "$bin"
    printf 'LAN: %s %s on %s\n' "$ROUTER_IP" "$LAN_CIDR" "$LAN_IF"
    if [ "$gateway" -eq 1 ]; then
        printf 'Tailnet suffix: %s, address pool: %s, node: %s\n' "$gateway_suffix" "$TAILNET_POOL" "$NODE_NAME"
    else
        printf 'Target: https://%s/ (local address %s), Tailnet node: %s\n' "$TARGET_HOST" "$VIRTUAL_IP" "$NODE_NAME"
    fi
    exit 0
fi
snapshot=$(mktemp -d /root/istoreos-tailnet-web.XXXXXX)
for name in config.json istoreos-web.nft capabilities.json; do
    if [ -f "$base/$name" ]; then cp -p "$base/$name" "$snapshot/$name"; fi
done
if [ -f "$base/redirect/index.cgi" ]; then cp -p "$base/redirect/index.cgi" "$snapshot/index.cgi"; fi
if [ -f "$init" ]; then cp -p "$init" "$snapshot/service.init"; fi
cp -p "$dhcp" "$snapshot/dhcp"
cp "$work/workers" "$snapshot/workers"
printf 'running=%s\nenabled=%s\n' "$old_running" "$old_enabled" >"$snapshot/service-status"

changed=0
if ! cmp -s "$work/config.json" "$base/config.json" ||
    ! cmp -s "$work/init" "$init" ||
    ! cmp -s "$work/rules.nft" "$base/istoreos-web.nft" ||
    ! cmp -s "$work/index.cgi" "$base/redirect/index.cgi" ||
    { [ "$gateway" -eq 1 ] && ! cmp -s "$work/capabilities.json" "$base/capabilities.json"; } ||
    [ "$old_running" -eq 0 ]; then changed=1; fi

if [ "$changed" -eq 1 ]; then
    service_changed=1
    mkdir -p "$base/redirect"
    chmod 0755 "$base" "$base/redirect"
    ensure_state
    cp "$work/config.json" "$base/config.json"
    cp "$work/rules.nft" "$base/istoreos-web.nft"
    cp "$work/index.cgi" "$base/redirect/index.cgi"
    cp "$work/init" "$init"
    if [ "$gateway" -eq 1 ]; then
        cp "$work/capabilities.json" "$base/capabilities.json"
        chmod 0644 "$base/capabilities.json"
    fi
    chmod 0644 "$base/config.json" "$base/istoreos-web.nft"
    chmod 0755 "$base/redirect/index.cgi" "$init"
    if [ "$old_running" -eq 1 ]; then "$init" restart; else "$init" start; fi
fi

probe_tls() {
    curl --noproxy '*' --connect-to "$TARGET_HOST:443:$ROUTER_IP:$HTTPS_PORT" --connect-timeout 2 --max-time 4 \
        --silent --show-error --fail --output /dev/null "https://$TARGET_HOST/"
}

probe_gateway_dns() {
    nslookup -type=A "$gateway_probe_name" "$1" 2>/dev/null |
        awk -v prefix="${pool_ip%.*}." -v legacy="$VIRTUAL_IP" -v name="$TARGET_HOST" -v probe="$gateway_probe_name" '
        $1 == "Address:" && (index($2,prefix) == 1 || (name == probe && $2 == legacy)) {found=1}
        END {exit !found}
    '
}

started=$(date +%s)
login_url=
while :; do
    if [ "$gateway" -eq 1 ]; then
        if probe_gateway_dns "127.0.0.1:$TAILNET_DNS_PORT"; then break; fi
    elif probe_tls 2>/dev/null; then
        break
    fi
    if [ -z "$login_url" ]; then
        login_url=$(login_url_for_config "$base/config.json")
        if [ -n "$login_url" ]; then
            printf 'Authorize this Tailscale node, then return here:\n%s\n' "$login_url"
        fi
    fi
    elapsed=$(($(date +%s) - started))
    if [ "$elapsed" -ge 20 ] && [ -z "$login_url" ]; then
        [ "$gateway" -eq 0 ] || die 'The authorized Tailnet DNS probe could not resolve a peer.'
        probe_tls || die 'The target HTTPS service could not be reached with a valid certificate.'
        break
    fi
    if [ -n "$login_url" ] && [ "$elapsed" -ge "$AUTH_WAIT" ]; then
        keep_service=1
        printf '%s\n' 'Waiting for authorization. DNS was left unchanged. Authorize the node and rerun this script.'
        exit 2
    fi
    sleep 1
done

dns_has_record() {
    if [ "$gateway" -eq 1 ]; then
        probe_gateway_dns "$1" || return 1
        name="gateway-missing-$$.$gateway_suffix"
        nslookup -type=A "$name" "$1" 2>&1 | grep -q NXDOMAIN
        return
    fi
    nslookup -type=A "$TARGET_HOST" "$1" 2>/dev/null | grep -Fxq "Address: $VIRTUAL_IP"
}

configured=0
if uci -q get 'dhcp.@dnsmasq[0].server' | tr ' ' '\n' | grep -Fxq "$dns_rule" &&
    dns_has_record 127.0.0.1; then configured=1; fi

if [ "$configured" -eq 0 ]; then
    dns_changed=1
    if [ "$gateway" -eq 0 ]; then
        uci set "$section=hostrecord"
        uci set "$section.name=$TARGET_HOST"
        uci set "$section.ip=$VIRTUAL_IP"
    elif ! uci -q get 'dhcp.@dnsmasq[0].rebind_domain' | tr ' ' '\n' | grep -Fxq "$gateway_suffix"; then
        uci add_list "dhcp.@dnsmasq[0].rebind_domain=$gateway_suffix"
    fi
    if ! uci -q get 'dhcp.@dnsmasq[0].server' | tr ' ' '\n' | grep -Fxq "$dns_rule"; then
        uci add_list "dhcp.@dnsmasq[0].server=$dns_rule"
    fi
    uci commit dhcp
    /etc/init.d/dnsmasq reload
    attempts=0
    until dns_has_record 127.0.0.1; do
        attempts=$((attempts + 1))
        [ "$attempts" -lt 10 ] || die 'System dnsmasq did not load the new record.'
        sleep 1
    done
fi

while read -r conf pidfile binary name port; do
    if grep -Fxq "$local_rule" "$conf" &&
        { [ -z "$record" ] || grep -Fxq "$record" "$conf"; } &&
        { [ -z "$dns_extra_rule" ] || grep -Fxq "$dns_extra_rule" "$conf"; } &&
        dns_has_record "127.0.0.1:$port"; then
        continue
    fi
    cp -p "$conf" "$snapshot/$name.dnsmasq"
    candidate=$snapshot/$name.candidate
    awk -v record="$record" -v local_rule="$local_rule" -v extra="$dns_extra_rule" '
        $0 != local_rule && (record == "" || $0 != record) && (extra == "" || $0 != extra)
    ' "$conf" >"$candidate"
    cat "$work/dns-record.conf" >>"$candidate"
    dnsmasq --test -C "$candidate"
    dns_changed=1
    touch "$snapshot/$name.changed"
    cat "$candidate" >"$conf"
    worker_restart "$binary" "$conf" "$pidfile"
    dns_has_record "127.0.0.1:$port" || die "PassWall2 DNS worker $name did not load the record."
done <"$work/workers"

if [ "$old_enabled" -eq 0 ]; then
    service_changed=1
    "$init" enable
fi
"$init" enabled
"$init" status
if [ "$gateway" -eq 1 ]; then
    printf 'Use any *.%s hostname with IPv4 gateway and DNS set to %s.\n' "$gateway_suffix" "$ROUTER_IP"
else
    printf 'Open http://%s/ with IPv4 gateway and DNS set to %s.\n' "$TARGET_HOST" "$ROUTER_IP"
fi
printf 'Configuration backup: %s\n' "$snapshot"
TAILNET_END_g
cat > "$tmp/r" <<'TAILNET_END_r' || exit 1
#!/bin/sh
# v2.1.0 - Enable LuCI, built-in Tailscale SSH and LAN routes on an existing
# dedicated sing-box gateway. POSIX/BusyBox ash; no external stat required.
# Never run against a PassWall2-generated or unrelated configuration.
# Run locally: the dedicated service is restarted during apply/rollback.
set -eu
umask 077

die() { printf '%s\n' "$*" >&2; exit 1; }

mode=apply
lan_network=lan
router_ip=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check|--rollback)
            [ "$mode" = apply ] || die 'Choose one of --check and --rollback.'
            mode=${1#--}
            ;;
        --lan-network|--router-ip)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 requires a value."
            if [ "$1" = --lan-network ]; then lan_network=$2; else router_ip=$2; fi
            shift
            ;;
        --version) printf '%s\n' 'istoreos-tailnet-remote 2.1.0'; exit 0 ;;
        -h|--help)
            printf 'Usage: sh %s [--check | --rollback] [--lan-network NAME] [--router-ip IP]\n' "$0"
            printf '%s\n' 'Uses the existing dedicated sing-box node for LuCI, built-in Tailscale SSH and LAN routes.'
            printf '%s\n' 'No arguments: enable all on unmanaged gateways only. --check: validate only. --rollback: restore initial configuration.'
            printf '%s\n' 'Default LAN network: lan; auto-detect IPv4 address and prefix; use --router-ip if ambiguous.'
            printf '%s\n' 'No packages are installed and no package feeds are changed.'
            printf '%s\n' 'The dedicated gateway runs as root to support SSH policy mappings to the root account.'
            printf '%s\n' 'Tailscale device Web UI (5252) is unavailable on this sing-box endpoint.'
            exit 0
            ;;
        *) die "Unknown option: $1" ;;
    esac
    shift
done
case "$lan_network" in ''|*[!a-zA-Z0-9_-]*) die 'Invalid LAN network name.' ;; esac

base=/etc/sing-box-tailscale
config=$base/config.json
state=$base/state
service=sing-box-tailscale
init=/etc/init.d/$service
legacy=$base/remote-access-backup.json
backup=$base/native-access-backup
lock=/var/lock/istoreos-tailnet-web.lock

[ "$(id -u)" -eq 0 ] || die 'Run as root on iStoreOS.'
[ -d "$base" ] && [ ! -L "$base" ] && [ -f "$config" ] && [ ! -L "$config" ] && [ -d "$state" ] && [ ! -L "$state" ] &&
    [ -x "$init" ] && [ ! -L "$init" ] || die 'Install and authorize the dedicated sing-box gateway first.'
# These are normal OpenWrt tools; use BusyBox applets where available.
for tool in ucode ubus jsonfilter uci awk sed sort cmp mktemp mkdir rmdir cp mv rm chown sleep grep cat; do
    command -v "$tool" >/dev/null 2>&1 || die "Missing required command: $tool (check the firmware packages)."
done
if command -v ip >/dev/null 2>&1; then
    ip_cmd() { ip "$@"; }
elif command -v busybox >/dev/null 2>&1 && busybox --list | grep -qx ip; then
    ip_cmd() { busybox ip "$@"; }
else
    die 'Missing ip. Install ip-full using apk or opkg for this firmware.'
fi
if command -v netstat >/dev/null 2>&1; then
    socket_cmd() { netstat "$@"; }
elif command -v busybox >/dev/null 2>&1 && busybox --list | grep -qx netstat; then
    socket_cmd() { busybox netstat "$@"; }
else
    die 'Missing netstat (including BusyBox applet). Enable/install a netstat provider for this firmware.'
fi
# fs is already used by the original JSON patcher. Check it before touching files.
ucode - <<'UCODE' >/dev/null || die 'ucode fs module is missing or incompatible (ucode-mod-fs).'
import { lstat, lsdir, readfile, stat } from "fs";
const info = lstat("/");
if (!info || info.type != "directory" || info.uid == null ||
    info.gid == null || info.nlink == null || type(lsdir("/")) != "array")
    exit(1);
UCODE

# Avoid relying on ip-full's -o support on stripped-down firmware.
# Produce canonical records: interface address/prefix.
ipv4_addresses() {
    output=$(ip_cmd -4 addr show) || return 1
    printf '%s\n' "$output" | awk '
        /^[0-9]+: / { dev=$2; sub(/:$/, "", dev); sub(/@.*/, "", dev) }
        $1 == "inet" && dev != "" { print dev, $2 }
    '
}


detect_luci() {
    pids=$(ubus call service list '{"name":"uhttpd"}' |
        jsonfilter -e '@.uhttpd.instances.*.pid') || return 1
    [ -n "$pids" ] || return 1
    sockets=$(socket_cmd -lntp) || return 1
    for scheme in http https; do
        if [ "$scheme" = http ]; then front=80; else front=443; fi
        listeners=$(uci -q get "uhttpd.main.listen_$scheme" || true)
        [ -n "$listeners" ] || continue
        printf '%s\n' "$sockets" |
            awk -v pids="$pids" -v configured="$listeners" -v lan="$1" -v front="$front" '
                function address(socket, host) {
                    host = socket
                    sub(/:[0-9]+$/, "", host)
                    sub(/^\[/, "", host)
                    sub(/\]$/, "", host)
                    return host
                }
                function port(socket) {
                    sub(/^.*:/, "", socket)
                    return socket
                }
                BEGIN {
                    count = split(pids, entries, /[[:space:]]+/)
                    for (i = 1; i <= count; i++) owner[entries[i]] = 1
                    count = split(configured, entries, /[[:space:]]+/)
                    for (i = 1; i <= count; i++)
                        allow[address(entries[i]) SUBSEP port(entries[i])] = 1
                }
                $6 == "LISTEN" {
                    split($7, process, "/")
                    if (!(process[1] in owner)) next
                    host = address($4)
                    number = port($4)
                    if (number !~ /^[0-9]+$/) next
                    number += 0
                    if (number < 1 || number > 65535) next
                    if (!((host SUBSEP number) in allow) &&
                        !((host == "0.0.0.0" || host == "::") && (("" SUBSEP number) in allow))) next
                    if (host == lan || host == "0.0.0.0") { target = lan; rank = 3 }
                    else if (host == "127.0.0.1") { target = host; rank = 2 }
                    else if (host == "::" || host == "::1") { target = "::1"; rank = 1 }
                    else next
                    if (rank > best[number]) { best[number] = rank; backend[number] = target }
                }
                END {
                    if (front in backend) {
                        print front, backend[front], front
                    } else {
                        for (number in backend) { selected = number; count_ports++ }
                        if (count_ports == 1) print front, backend[selected], selected
                        if (count_ports > 1) exit 1
                    }
                }
            ' || return 1
    done
}

pid_of_gateway() {
    ubus call service list '{"name":"sing-box-tailscale"}' |
        jsonfilter -e '@["sing-box-tailscale"].instances["https-tunnel"].pid'
}

wait_for_gateway() {
    previous=
    stable=0
    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        pid=$(pid_of_gateway 2>/dev/null || true)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            if [ "$pid" = "$previous" ]; then
                stable=$((stable + 1))
            else
                stable=1
            fi
            [ "$stable" -lt 3 ] || return 0
            previous=$pid
        else
            previous=
            stable=0
        fi
        sleep 2
    done
    return 1
}

stop_gateway() {
    old_pid=$(pid_of_gateway 2>/dev/null || true)
    "$init" stop || return 1
    [ -n "$old_pid" ] || return 0
    timeout=0
    while kill -0 "$old_pid" 2>/dev/null; do
        [ "$timeout" -lt 10 ] || return 1
        timeout=$((timeout + 1))
        sleep 1
    done
}

# Inspect every entry without following symlinks, and reject hardlinked files.
# This replaces both uses of the external stat command. No package installation.
state_metadata() {
    ucode - "$state" "$1" <<'UCODE'
import { lstat, lsdir } from "fs";
function fail(message) { warn(message + "\n"); exit(1); }
const root = lstat(ARGV[0]);
if (!root || root.type != "directory" || root.uid == null || root.gid == null)
    fail("Invalid state directory metadata.");
function walk(path) {
    const entries = lsdir(path);
    if (type(entries) != "array") fail("Cannot read state directory: " + path);
    for (let name in entries) {
        if (name == "." || name == "..") continue;
        const child = path + "/" + name;
        const st = lstat(child);
        if (!st) fail("Cannot inspect state entry: " + child);
        if (st.type == "directory") walk(child);
        else if (st.type != "file" || st.nlink != 1)
            fail("Unsafe state entry (link or special file): " + child);
    }
}
if (ARGV[1] == "owner") printf("%d:%d\n", root.uid, root.gid);
else if (ARGV[1] == "verify") walk(ARGV[0]);
else fail("Unknown metadata operation.");
UCODE
}

verify_state() { state_metadata verify; }

set_state_owner() {
    verify_state || return 1
    chown -Rh "$1" "$state"
}

mkdir -p /var/lock
mkdir "$lock" 2>/dev/null || die "The gateway lock is in use: $lock"
work=
recover=0
backup_moved=0
backup_installed=0
cleanup() {
    result=$?
    trap - EXIT HUP INT TERM
    if [ "$recover" -eq 1 ]; then
        if [ -d "$work/site-old" ]; then
            if [ -d "$site" ]; then mv "$site" "$work/site-failed" || exit 1; fi
            mv "$work/site-old" "$site" || exit 1
        fi
        # Restore the backup bookkeeping as well as the live service.
        if [ "$backup_installed" -eq 1 ]; then
            mv "$backup" "$work/new-backup" || { printf '%s\n' 'Cannot recover backup directory.' >&2; exit 1; }
        fi
        if [ "$backup_moved" -eq 1 ]; then
            mv "$work/old-backup" "$backup" || { printf '%s\n' 'Cannot restore original backup directory.' >&2; exit 1; }
        fi
        if stop_gateway &&
            set_state_owner "$current_owner" &&
            mv -f "$work/config.before" "$config" &&
            install_init "$work/init.before" &&
            "$init" start && wait_for_gateway; then
            printf '%s\n' 'The previous gateway configuration was restored.' >&2
            result=1
        else
            printf 'Gateway recovery needs attention. Inspect %s and %s.\n' "$work" "$backup" >&2
            rmdir "$lock"
            exit 1
        fi
    fi
    if [ -n "$work" ]; then
        # work was created by mktemp in a trusted directory; remove only its own staging files.
        rm -rf "$work"
    fi
    rmdir "$lock"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
site=$base/site-route-backup
plain=$config
[ ! -L "$site" ] || die 'Unsafe site backup.'
if [ -e "$site" ]; then
    for f in before.json after.json before.nft after.nft; do
        [ -f "$site/$f" ] && [ ! -L "$site/$f" ] || die 'Invalid site snapshot.'
    done
    cmp -s "$config" "$site/after.json" && cmp -s "$base/istoreos-web.nft" "$site/after.nft" || die 'Site configuration changed.'
    plain=$site/before.json
fi
bin=$(sed -n "s@^[[:space:]]*procd_set_param command '\\(/[^']*\\)' run -c '$config'\$@\\1@p" "$init" | sort -u)
case "$bin" in /*) ;; *) die 'Cannot identify the dedicated sing-box binary.' ;; esac
case "$bin" in *[!a-zA-Z0-9_./-]*) die 'Unsupported or ambiguous binary path in dedicated init script.' ;; esac
[ -x "$bin" ] || die "Cannot execute $bin."
if [ "$mode" != rollback ]; then
    [ -n "$(pid_of_gateway)" ] || die 'Start the dedicated sing-box gateway first.'
fi

if [ -L "$backup" ] || { [ -e "$backup" ] && [ ! -d "$backup" ]; }; then
    die 'Unsafe backup path (not a real directory).'
fi
if [ -d "$backup" ]; then
    if [ -z "${TN_EXPECT:-}" ] && { [ "$mode" != rollback ] || [ -s "$backup/hosts" ]; }; then
        die '已有托管权限，请使用 tailnet.sh 分项管理，以免重置权限或丢失名单。'
    fi
    [ ! -L "$backup/hosts" ] || die 'Unsafe hosts path.'
    if [ -e "$backup/managed-v3" ]; then
        [ -f "$backup/hosts" ] || die '缺少已保存的本地名单，操作停止。'
    fi
    for f in config.before config.after init.before init.after state-owner; do
        [ -f "$backup/$f" ] && [ ! -L "$backup/$f" ] || die "Invalid backup file: $f"
    done
    if ! cmp -s "$backup/config.after" "$plain" || ! cmp -s "$backup/init.after" "$init"; then
        die "The gateway has changed since this script ran. Inspect $backup before continuing."
    fi
elif [ "$mode" = rollback ]; then
    die 'There is no saved built-in SSH configuration.'
fi

if [ "$mode" = check ]; then
    work=$(mktemp -d)
else
    work=$(mktemp -d "$base/.native-access.XXXXXX")
fi
cp -p "$config" "$work/config.before"
cp -p "$init" "$work/init.before"
cp -p "$config" "$work/config.after"
cp -p "$init" "$work/init.after"
current_owner=$(state_metadata owner) || die 'Cannot determine current state owner.'
printf '%s\n' "$current_owner" | grep -Eq '^[0-9]+:[0-9]+$' || die 'Invalid state owner.'
printf '%s\n' "$current_owner" >"$work/state-owner"

cp -p "$plain" "$work/plain"
web=${TN_WEB:-1}
ssh=${TN_SSH:-1}
share=${TN_SHARE:-all}
hosts=${TN_HOSTS:-}
case "$web$ssh" in 00|01|10|11) ;; *) die 'Invalid permissions.';; esac
case "$share" in off|all) ;; list) [ -n "$hosts" ] || die 'Empty list.';; *) die 'Invalid mode.';; esac
if [ -n "${TN_EXPECT:-}" ]; then
    [ ! -e "$legacy" ] || [ -d "$backup" ] || die '请先核对旧版远程访问配置，避免覆盖旧权限。'
    [ "$(sha256sum "$config")" = "$TN_EXPECT" ] || die '配置已变化，请重试。'
    [ "$(cat "$backup/hosts" 2>/dev/null || true)" = "${TN_PREV:-}" ] || die '名单已变化，请重试。'
fi
if [ "$mode" = rollback ] || { [ "$web$ssh$share" = 00off ] && [ -z "$hosts" ]; }; then
    [ -d "$backup" ] || exit 0
    if [ "$mode" != check ]; then mode=rollback; fi
    cp -p "$backup/config.before" "$work/config.after"
    cp -p "$backup/init.before" "$work/init.after"
    target_owner=$(cat "$backup/state-owner")
    printf '%s\n' "$target_owner" | grep -Eq '^[0-9]+:[0-9]+$' || die 'Invalid owner in rollback record.'
else
    lan_status=$(ubus call "network.interface.$lan_network" status) || die "Unknown network: $lan_network"
    lan_device=$(printf '%s\n' "$lan_status" | jsonfilter -e '@.l3_device') ||
        die "Network $lan_network has no active layer-3 device."
    [ -n "$lan_device" ] || die "Network $lan_network has no active layer-3 device."
    all_addresses=$(ipv4_addresses) || die 'Cannot enumerate IPv4 addresses.'
    [ -n "$all_addresses" ] || die 'No IPv4 addresses found.'
    lan_address=$(printf '%s\n' "$all_addresses" | awk -v dev="$lan_device" -v addr="$router_ip" '
        $1 == dev {
            split($2, address, "/")
            if (addr == "" || addr == address[1]) { found = $2; count++ }
        }
        END { if (count != 1) exit 1; print found }
    ') || die "Cannot select a unique LAN IPv4 on $lan_device. Use --lan-network NAME and/or --router-ip IP."
    local_addresses=$(printf '%s\n' "$all_addresses" | awk 'NF == 2 { sub(/\/.*/, "", $2); print $2 }' | sort -u)
    printf 'LAN network: %s; device: %s; address: %s\n' "$lan_network" "$lan_device" "$lan_address"
    virtual_ip=$(uci -q get dhcp.istoreos_tailnet_http.ip || true)
    web_targets=
    if [ "$web" = 1 ]; then
        if [ "${TN_ACTION:-}" != w1 ] && [ -d "$backup" ]; then
            web_targets=$(ucode - "$plain" <<'UCODE'
import { readfile } from "fs";
const c = json(readfile(ARGV[0]));
for (let i = length(c.route.rules) - 1; i >= 0; i--) {
    let rule = c.route.rules[i];
    if (rule.outbound == "istoreos-tailnet-luci")
        printf("%d %s %d\n", rule.port[0], rule.override_address, rule.override_port);
}
UCODE
            ) || die 'Cannot read current LuCI rules.'
        else
            web_targets=$(detect_luci "${lan_address%/*}") ||
                die 'Could not uniquely identify the LuCI HTTP or HTTPS listener.'
        fi
        [ -n "$web_targets" ] || die 'No matching LuCI listener was found in the running uhttpd service.'
    fi
    config_source=$work/plain
    init_source=$work/init.before
    if [ -d "$backup" ]; then
        config_source=$backup/config.before
        init_source=$backup/init.before
    fi

    ucode - "$config_source" "$legacy" "$lan_address" "$local_addresses" "$lan_device" "$virtual_ip" "$web_targets" "$share" "$hosts" "$ssh" "$plain" <<'UCODE' >"$work/config.after"
import { readfile, stat } from "fs";

function fail(message) {
    warn(message + "\n");
    exit(1);
}

const live = readfile(ARGV[0]);
const legacy = stat(ARGV[1]) ? json(readfile(ARGV[1])) : null;
const config = json(legacy?.applied == live ? legacy.original : live);
const endpoint = config.endpoints?.[0];
const inbound = join(",", map(config.inbounds ?? [], (rule) => rule.tag));
if (length(config.endpoints) != 1 || endpoint?.type != "tailscale" || endpoint.tag != "ts-ep" ||
    endpoint.state_directory != "/etc/sing-box-tailscale/state" || endpoint.system_interface != false ||
    config.route?.final != "blocked" || type(config.route.rules) != "array" ||
    (inbound != "istoreos-https-in" && inbound != "tailnet-transparent,tailnet-dns"))
    fail("Unrecognized dedicated gateway configuration.");

const direct = "istoreos-tailnet-subnet";
const luci = "istoreos-tailnet-luci";
if (endpoint.ssh_server?.enabled || endpoint.advertise_exit_node ||
    length(filter(config.outbounds, (outbound) => outbound.tag in [direct, luci, "istoreos-tailnet-management"])) ||
    length(filter(config.route.rules, (rule) => rule.type == "logical" ||
        rule.inbound == "ts-ep" || "ts-ep" in (rule.inbound ?? []))))
    fail("The gateway already has custom Tailnet inbound settings or changed since the legacy script ran.");

function range(cidr) {
    const fields = split(cidr, "/");
    const prefix = int(fields[1], 10);
    if (length(fields) != 2 || !match(fields[1], /^[0-9]{1,2}$/) || prefix < 0 || prefix > 32)
        fail("Invalid IPv4 CIDR: " + cidr);
    let address = 0;
    if (!match(fields[0], /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/))
        fail("Invalid IPv4 CIDR: " + cidr);
    for (let value in split(fields[0], ".")) {
        const octet = int(value, 10);
        if (octet > 255)
            fail("Invalid IPv4 CIDR: " + cidr);
        address = address * 256 + octet;
    }
    let width = 1;
    for (let bit = prefix; bit < 32; bit++) width *= 2;
    const first = address - (address % width);
    return {first, last: first + width - 1, prefix};
}

function formatIP(value) {
    return join(".", map([24, 16, 8, 0], (shift) => (value >> shift) & 255));
}

const lan = range(ARGV[2]);
if (lan.prefix < 1 || lan.prefix > 30)
    fail("Select a usable LAN IPv4 subnet.");
const conflicts = ["0.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "224.0.0.0/3"];
if (length(ARGV[5]))
    push(conflicts, ARGV[5] + "/32");
for (let dns in (config.dns?.servers ?? []))
    if (dns.type == "fakeip" && dns.inet4_range)
        push(conflicts, dns.inet4_range);
for (let prefix in conflicts) {
    const other = range(prefix);
    if (lan.first <= other.last && other.first <= lan.last)
        fail("The LAN subnet conflicts with " + prefix + ".");
}
const cidr = formatIP(lan.first) + "/" + lan.prefix;
const current = json(readfile(ARGV[10]));
const previous = current.endpoints[0].advertise_routes ?? [];
if (ARGV[7] != "off" && length(previous)) {
    for (let out in current.outbounds)
        if (out.tag == direct && (out.bind_interface != ARGV[4] || out.inet4_bind_address != split(ARGV[2], "/")[0]))
            fail("LAN 接口或地址已变化，请先关闭本地访问再切换。");
    if (ARGV[7] == "all" && !match(previous[0], /\/32$/) && previous[0] != cidr)
        fail("共享网段已变化，请先关闭本地访问再切换。");
}
if (length(endpoint.advertise_routes) && join(",", endpoint.advertise_routes) != cidr)
    fail("The existing advertised routes differ from the selected LAN subnet.");
const local = map(split(ARGV[3], "\n"), (address) => address + "/32");
push(local, formatIP(lan.first) + "/32", formatIP(lan.last) + "/32");

let targets = [];
if (ARGV[7] == "list") for (let ip in split(ARGV[8], " ")) {
    let host = range(ip + "/32");
    if (formatIP(host.first) != ip || host.first <= lan.first || host.first >= lan.last ||
        length(filter(local, item => item == ip + "/32")) || length(filter(targets, item => item == ip + "/32")))
        fail("无效、重复或属于路由器的本地地址 " + ip);
    push(targets, ip + "/32");
}
if (ARGV[7] == "all") targets = [cidr];
if (ARGV[7] == "off") targets = [];
endpoint.advertise_routes = targets;
if (ARGV[9] == "1") endpoint.ssh_server = {enabled: true, disable_sftp: true, disable_forwarding: true};
if (length(targets))
    push(config.outbounds, {type: "direct", tag: direct, domain_resolver: endpoint.domain_resolver,
    bind_interface: ARGV[4], inet4_bind_address: split(ARGV[2], "/")[0]});
if (length(ARGV[6])) push(config.outbounds, {type: "direct", tag: luci, domain_resolver: endpoint.domain_resolver});
unshift(config.route.rules, {inbound: ["ts-ep"], action: "reject"});
if (length(targets)) unshift(config.route.rules,
    {inbound: ["ts-ep"], ip_cidr: local, action: "reject"},
    {inbound: ["ts-ep"], network: ["tcp", "udp"], ip_cidr: targets, action: "route", outbound: direct});
if (length(ARGV[6])) for (let line in split(ARGV[6], "\n")) {
    const target = split(line, " ");
    const front = int(target[0], 10), host = target[1], back = int(target[2], 10);
    unshift(config.route.rules, {
        inbound: ["ts-ep"], network: "tcp", ip_cidr: ["127.0.0.1/32", "::1/128"],
        port: [front], action: "route", outbound: luci, override_address: host, override_port: back
    });
    warn(sprintf("LuCI TCP %d -> %s port %d\n", front, host, back));
}
printf("%.J\n", config);
warn("Advertise LAN: " + join(", ", targets) + "\n");
UCODE

    if [ "$ssh" = 1 ]; then
    # The transparent gateway can launch through ujail or directly. Its
    # unprivileged ujail profile cannot start shells as the Tailnet-mapped user.
    # Use the known direct command as root and retain the gateway's network setup.
    awk -v entry="procd_set_param command '$bin' run -c '$config'" \
        -v gateway_config="$base/capabilities.json" '
        /^[[:space:]]*procd_open_instance[[:space:]]+https-tunnel[[:space:]]*$/ {
            print; active=1; instances++; next
        }
        active && /^[[:space:]]*procd_set_param[[:space:]]+command[[:space:]]/ {
            line=$0
            sub(/^[[:space:]]+/, "", line)
            if (line == entry) direct++
            else {
                prefix="procd_set_param command /sbin/ujail -C \047" gateway_config "\047 -U "
                if (index(line, prefix) != 1) exit 1
                launch=substr(line, length(prefix) + 1)
                if (launch !~ /^\047[[:alnum:]_-]+\047 -G \047[[:alnum:]_-]+\047 -- /) exit 1
                sub(/^\047[[:alnum:]_-]+\047 -G \047[[:alnum:]_-]+\047 -- /, "", launch)
                if ("procd_set_param command " launch != entry) exit 1
                jailed++
            }
            match($0, /^[[:space:]]*/)
            print substr($0, RSTART, RLENGTH) entry
            next
        }
        active && /^[[:space:]]*procd_set_param[[:space:]]+(user|group)[[:space:]]/ { next }
        active && /^[[:space:]]*procd_close_instance[[:space:]]*$/ {
            print "    procd_set_param user root"
            print "    procd_set_param group root"
            active=0; closed++; print; next
        }
        { print }
        END { if (instances != 1 || direct != 1 || jailed > 1 || closed != 1 || active) exit 1 }
    ' "$init_source" >"$work/init.after" || die 'Unrecognized dedicated gateway init script.'
    target_owner=0:0
    else
        cp -p "$init_source" "$work/init.after"
        target_owner=$current_owner
        if [ -d "$backup" ]; then target_owner=$(cat "$backup/state-owner"); fi
        printf '%s\n' "$target_owner" | grep -Eq '^[0-9]+:[0-9]+$' || die 'Invalid owner.'
    fi
fi

cp -p "$work/config.after" "$work/clean"
if [ -d "$site" ]; then
    cp -Rp "$site" "$work/site-new"
    cp -p "$work/clean" "$work/site-new/before.json"
    ucode - "$work/clean" "$config" <<'UCODE' >"$work/config.after"
import { readfile } from "fs";
let c = json(readfile(ARGV[0]));
let rule = json(readfile(ARGV[1])).route.rules[0];
if (rule.inbound[0] != "tailnet-transparent" || rule.outbound != "ts-ep" || !length(rule.ip_cidr)) exit(1);
c.endpoints[0].accept_routes = true;
unshift(c.route.rules, rule);
printf("%.J\n", c);
UCODE
    cp -p "$work/config.after" "$work/site-new/after.json"
fi
"$bin" check -c "$work/config.after"
sh -n "$work/init.after"
verify_state || die 'The dedicated state directory contains an unsupported file or link.'
if [ "$mode" = check ]; then
    printf '%s\n' 'Candidate configuration passed.'
    exit 0
fi
# Stage the init file next to its destination before replacing it.
install_init() {
    tmp=$(mktemp /etc/init.d/.sing-box-tailnet.XXXXXX) || return 1
    if cp -p "$1" "$tmp" && mv -f "$tmp" "$init"; then return 0; fi
    rm -f "$tmp"
    return 1
}

# Prepare the entire next rollback record before changing the running service.
if [ "$mode" != rollback ]; then
    if [ -d "$backup" ] && [ "$hosts" = "${TN_PREV:-}" ] &&
        cmp -s "$work/config.before" "$work/config.after" && cmp -s "$work/init.before" "$work/init.after"; then
        echo '权限和名单未变化，无需重启。'
        exit 0
    fi
    mkdir "$work/new-backup"
    : >"$work/new-backup/managed-v3"
    if [ -d "$backup" ]; then baseline=$backup; else baseline=$work; fi
    cp -p "$baseline/init.before" "$baseline/state-owner" "$work/new-backup/"
    cp -p "$config_source" "$work/new-backup/config.before"
    printf '%s\n' "$hosts" >"$work/new-backup/hosts"
    cp -p "$work/clean" "$work/new-backup/config.after"
    cp -p "$work/init.after" "$work/new-backup/"
fi

recover=1
stop_gateway || die 'Could not stop the dedicated gateway.'
set_state_owner "$target_owner" || die 'Could not transfer ownership of the dedicated state directory.'
install_init "$work/init.after" || die 'Could not install the dedicated gateway init script.'
cp -p "$work/config.after" "$work/init-install"
mv -f "$work/init-install" "$config"
"$init" start
wait_for_gateway || die 'The dedicated gateway failed to stabilize.'
if [ -d "$backup" ]; then
    mv "$backup" "$work/old-backup"
    backup_moved=1
fi
if [ "$mode" != rollback ]; then
    mv "$work/new-backup" "$backup"
    backup_installed=1
fi
if [ -d "$work/site-new" ]; then
    mv "$site" "$work/site-old"
    mv "$work/site-new" "$site"
fi
recover=0
printf '%s\n' 'Dedicated gateway process is running; remote reachability still requires client-side verification.'

echo '权限已更新。请核对 Tailscale 路由审批、访问策略和 SSH 授权。'
TAILNET_END_r
cat > "$tmp/s" <<'TAILNET_END_s' || exit 1
#!/bin/sh
# Add selected remote IPv4 routes to the dedicated iStoreOS sing-box gateway.
set -eu
umask 077

die() { printf '%s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: sh istoreos-tailnet-site-route.sh --check IPv4[/PREFIX] ...
       sh istoreos-tailnet-site-route.sh --apply IPv4[/PREFIX] ...
       sh istoreos-tailnet-site-route.sh --show
       sh istoreos-tailnet-site-route.sh --rollback

Run on the source iStoreOS gateway after installing its dedicated sing-box
Tailscale gateway and completing any V2.1 remote-access setup. The remote
router must advertise an approved route, and tailnet policy must allow
the source gateway node to access the targets.

--check validates candidate files without restarting the service.
--apply replaces the complete list of destinations managed by this patch.
--show lists managed destinations without restarting the service.
--rollback restores the saved config and firewall files.

For example: --check 192.0.2.34
Sources are limited to the LAN already configured for transparent proxying.
The patch forwards TCP/UDP. Verify a real application port from a LAN client.
Roll back this patch before reconfiguring the gateway with V2.1.
EOF
}

mode=${1:-}
case "$mode" in
    -h|--help) usage; exit 0 ;;
    --check|--apply) shift; [ "$#" -gt 0 ] || die 'Specify at least one IPv4 address or CIDR.' ;;
    --rollback|--show) [ "$#" -eq 1 ] || die "$mode takes no destinations."; shift ;;
    *) usage >&2; exit 1 ;;
esac

[ "$(id -u)" = 0 ] || die 'Run as root on the source iStoreOS gateway.'
base=/etc/sing-box-tailscale
config=$base/config.json
firewall=$base/istoreos-web.nft
init=/etc/init.d/sing-box-tailscale
backup=$base/site-route-backup
lock=/var/lock/istoreos-tailnet-web.lock

mkdir -p /var/lock
mkdir "$lock" 2>/dev/null || die "Gateway configuration is locked: $lock"
work=
changed=0
created_backup=0

install_pair() {
    cp -p "$1" "$work/config.install" && cp -p "$2" "$work/nft.install" &&
        mv -f "$work/config.install" "$config" && mv -f "$work/nft.install" "$firewall"
}

restart_gateway() {
    "$init" restart || return 1
    for attempt in 1 2 3 4 5; do
        if "$init" running && nft list chain inet istoreos_tailnet_http transparent >/dev/null 2>&1; then
            sleep 1
            "$init" running && return 0
        fi
        sleep 1
    done
    return 1
}

cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    if [ "$changed" -eq 1 ]; then
        printf '%s\n' 'Restoring gateway files after an incomplete change.' >&2
        if [ -d "$work/previous-backup" ]; then
            if [ -d "$backup" ]; then mv "$backup" "$work/rejected-backup"; fi
            mv "$work/previous-backup" "$backup"
        fi
        if ! install_pair "$work/live.json" "$work/live.nft" || ! restart_gateway; then
            printf 'Recovery failed. Original files are available in %s.\n' "$work" >&2
            rmdir "$lock"
            exit 1
        fi
    fi
    if [ "$created_backup" -eq 1 ] && [ -d "$backup" ]; then
        rm -f "$backup/before.json" "$backup/before.nft" "$backup/after.json" "$backup/after.nft"
        rmdir "$backup"
    fi
    if [ -n "$work" ]; then rm -rf "$work"; fi
    rmdir "$lock"
    exit "$status"
}

trap cleanup EXIT
trap 'exit 1' HUP INT TERM
for f in "$config" "$firewall" "$init"; do
    [ -f "$f" ] && [ ! -L "$f" ] || die "Missing or unsafe gateway file: $f"
done
[ -x "$init" ] || die 'The dedicated gateway init script is not executable.'
bin=$(sed -n \
    -e "s@^[[:space:]]*procd_set_param command '\(/[^']*\)' run -c '$config'\$@\1@p" \
    -e "s@^[[:space:]]*procd_set_param command /sbin/ujail .* -- '\(/[^']*\)' run -c '$config'\$@\1@p" \
    "$init" | sort -u)
[ -x "$bin" ] || die 'Cannot identify the dedicated sing-box binary.'
grep -Fq "nft -f '$firewall'" "$init" || die 'The dedicated init script does not load the expected firewall file.'

work=$(mktemp -d "$base/.site-route.XXXXXX")

[ ! -L "$backup" ] || die "Unsafe backup path: $backup"
if [ -e "$backup" ]; then
    [ -d "$backup" ] || die "Invalid backup path: $backup"
    for file in before.json before.nft after.json after.nft; do
        [ -f "$backup/$file" ] && [ ! -L "$backup/$file" ] || die "Invalid backup file: $backup/$file"
    done
    cmp -s "$config" "$backup/after.json" &&
        cmp -s "$firewall" "$backup/after.nft" ||
        die "Gateway files changed since this patch ran. Inspect $backup before proceeding."
    source_config=$backup/before.json
    source_firewall=$backup/before.nft
else
    source_config=$config
    source_firewall=$firewall
fi

# Compare the menu's preview under the shared lock.
if [ "${MENU_EXPECT+x}" = x ]; then
    actual=''
    if [ -d "$backup" ]; then
        actual=$(jsonfilter -i "$config" -e '@.route.rules[0].ip_cidr[*]') || die 'Cannot verify current routes.'
        [ -n "$actual" ] || die 'Missing managed destinations.'
    fi
    [ "$actual" = "$MENU_EXPECT" ] || die '设备名单已被其他操作修改，请返回菜单重新选择。'
fi

if [ "$mode" = --show ]; then
    [ -d "$backup" ] || { printf '%s\n' 'No managed site routes.'; exit 0; }
    targets=$(jsonfilter -i "$config" -e '@.route.rules[0].ip_cidr[*]') ||
        die 'Cannot read managed destinations.'
    [ -n "$targets" ] || die 'Missing managed destinations.'
    printf '%s\n' "$targets"
    exit 0
fi

if [ "$mode" = --rollback ]; then
    [ -d "$backup" ] || { printf '%s\n' 'No managed routes to roll back.'; exit 0; }
    next_config=$source_config
    next_firewall=$source_firewall
else
    next_config=$work/config.new
    next_firewall=$work/firewall.new
    cp -p "$source_config" "$next_config"
    cp -p "$source_firewall" "$next_firewall"
    cat > "$work/render.uc" <<'UCODE'
import { readfile, writefile } from "fs";

function cidr(value) {
    let fields = split(value, "/");
    let octets = split(fields[0], ".");
    if (length(fields) > 2 || length(octets) != 4 ||
        (length(fields) == 2 && !match(fields[1], /^(0|[1-9][0-9]?)$/)))
        die("Invalid IPv4 address or prefix: " + value);
    let prefix = length(fields) == 2 ? int(fields[1]) : 32;
    if (prefix < 1 || prefix > 32)
        die("Use an IPv4 prefix between /1 and /32: " + value);
    let addr = 0;
    for (let octet in octets) {
        if (!match(octet, /^(0|[1-9][0-9]?[0-9]?)$/) || int(octet) > 255)
            die("Invalid IPv4 address: " + value);
        addr = addr * 256 + int(octet);
    }
    let size = 2 ** (32 - prefix);
    if (addr % size != 0)
        die("Use the network address for a CIDR: " + value);
    return { first: addr, last: addr + size - 1, cidr: fields[0] + "/" + prefix,
        nft: prefix == 32 ? fields[0] : value };
}

function overlaps(a, b) {
    return a.first <= b.last && b.first <= a.last;
}

let c = json(readfile(ARGV[0]));
let endpoint = c.endpoints?.[0];
let inbound;
for (let item in c.inbounds)
    if (item.tag == "tailnet-transparent")
        inbound = item;
if (length(c.endpoints) != 1 || endpoint?.type != "tailscale" || endpoint.tag != "ts-ep" ||
    endpoint.system_interface != false || inbound?.type != "tproxy" ||
    inbound.listen != "127.0.0.1" || type(c.route?.rules) != "array" || c.route.final != "blocked")
    die("Expected the dedicated userspace sing-box Tailscale gateway with transparent LAN ingress.");

let lines = split(readfile(ARGV[1]), "\n");
let template;
let prerouting = -1;
let guard = -1;
let existing = [cidr("127.0.0.0/8"), cidr("224.0.0.0/3")];
for (let i = 0; i < length(lines); i++) {
    let line = lines[i];
    if (match(line, /^\s*type filter hook prerouting priority mangle; policy accept;\s*$/))
        prerouting = i;
    if (match(line, /^\s*type filter hook input priority filter - 1; policy accept;\s*$/))
        guard = i;
    let m = match(line, /^\s*iifname "([a-zA-Z0-9._-]+)" ip saddr ([0-9.\/]+) ip daddr (.+) meta l4proto \{ tcp, udp \} counter tproxy ip to 127\.0\.0\.1:([0-9]+) meta mark set (0x[0-9a-fA-F]+) accept\s*$/);
    if (!m)
        continue;
    if (int(m[4]) != inbound.listen_port ||
        (template && (m[1] != template[1] || m[2] != template[2] || m[5] != template[5])))
        die("The LAN transparent-proxy rules do not match the sing-box listener.");
    template = m;
    for (let address in split(replace(m[3], /[{}\s]/g, ""), ","))
        push(existing, cidr(address));
}
if (!template || prerouting < 0 || guard < 0)
    die("Could not identify the existing transparent-proxy and listener-guard chains.");
push(existing, cidr(template[2]));

let destinations = [];
for (let i = 4; i < length(ARGV); i++) {
    let target = cidr(ARGV[i]);
    for (let previous in existing)
        if (overlaps(target, previous))
            die(target.cidr + " overlaps a local, reserved, existing or repeated destination: " + previous.cidr);
    push(existing, target);
    push(destinations, target);
}

c.endpoints[0].accept_routes = true;
unshift(c.route.rules, {
    inbound: ["tailnet-transparent"], ip_cidr: map(destinations, d => d.cidr),
    network: ["tcp", "udp"], action: "route", outbound: "ts-ep"
});
let nft_destinations = map(destinations, d => d.nft);
let dst = length(nft_destinations) == 1 ? nft_destinations[0] : "{ " + join(", ", nft_destinations) + " }";
let selector = "        iifname \"" + template[1] + "\" ip saddr " + template[2] + " ip daddr " + dst;
let transport = " meta l4proto { tcp, udp }";
let rendered = [];
for (let i = 0; i < length(lines); i++) {
    push(rendered, lines[i]);
    if (i == prerouting) {
        push(rendered, selector + transport + " counter tproxy ip to 127.0.0.1:" + template[4] +
            " meta mark set " + template[5] + " accept");
        push(rendered, selector + transport + " counter drop");
    }
    if (i == guard)
        push(rendered, selector + transport + " meta mark " + template[5] + " accept");
}
if (writefile(ARGV[2], sprintf("%.2J\n", c)) == null ||
    writefile(ARGV[3], join("\n", rendered)) == null)
    die("Could not write the candidate files.");
UCODE
    ucode "$work/render.uc" "$source_config" "$source_firewall" "$next_config" "$next_firewall" "$@"
fi

"$bin" check -c "$next_config"
nft --check -f "$next_firewall"
if [ "$mode" = --check ]; then
    printf '%s\n' 'Candidate sing-box and nftables configuration validated.'
    exit 0
fi
if [ "$mode" = --apply ] && cmp -s "$config" "$next_config" && cmp -s "$firewall" "$next_firewall"; then
    printf '%s\n' 'These destinations are already configured.'
    exit 0
fi

cp -p "$config" "$work/live.json"
cp -p "$firewall" "$work/live.nft"
if [ "$mode" = --apply ]; then
    mkdir "$work/snapshot"
    cp -p "$source_config" "$work/snapshot/before.json"
    cp -p "$source_firewall" "$work/snapshot/before.nft"
    cp -p "$next_config" "$work/snapshot/after.json"
    cp -p "$next_firewall" "$work/snapshot/after.nft"
    if [ ! -d "$backup" ]; then
        created_backup=1
        mv "$work/snapshot" "$backup"
    fi
fi

changed=1
install_pair "$next_config" "$next_firewall"
restart_gateway || die 'The dedicated gateway did not start with the candidate files.'
if [ "$mode" = --rollback ]; then
    mv "$backup" "$work/previous-backup"
    printf '%s\n' 'Restored the previous gateway files.'
else
    if [ "$created_backup" -eq 0 ]; then
        mv "$backup" "$work/previous-backup"
        if ! mv "$work/snapshot" "$backup"; then
            mv "$work/previous-backup" "$backup"
            die 'Could not update the route backup.'
        fi
    fi
    printf '%s\n' 'Applied site routes. Test the service from a client using this LAN gateway.'
fi
changed=0 created_backup=0
TAILNET_END_s
if [ "${1:-}" = --self-test ]; then
    for f in "$tmp/g" "$tmp/r" "$tmp/s"; do
        sh -n "$f" && sh "$f" --help >/dev/null || exit 1
    done
    say '三个内置脚本均通过语法和帮助检查。'
    exit 0
fi
main
