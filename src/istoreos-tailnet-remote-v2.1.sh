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
