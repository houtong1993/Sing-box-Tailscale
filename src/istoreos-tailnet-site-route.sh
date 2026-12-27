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
