from pathlib import Path
import subprocess as sp, tempfile
s=Path('tailnet.sh').read_text(encoding='utf8').split('case "${1:-}" in\n    --help|-h)')[0]+"""
tmp=$(mktemp -d)
trap 'rm -f "$tmp/s" "$tmp/r" "$tmp/g"; rmdir "$tmp"' EXIT
ready(){ return 0; }
cat > "$tmp/s" <<'EOF'
case "$1" in
--show) printf '%s\\n' "$LIST";;
*) echo "CALL $*";;
esac
EOF
echo 'echo "GATE $*"' > "$tmp/g"
echo 'echo "REMOTE $TN_WEB $TN_SSH $TN_SHARE [$TN_HOSTS] $*"' > "$tmp/r"
load_access(){
    export TN_WEB=1 TN_SSH=0 TN_SHARE=list TN_HOSTS="10.1.1.2 10.1.1.3"
}
export LIST
main
"""
cases=[
 ('2|1|192.0.2.50|y','CALL --apply 192.0.2.34/32 192.0.2.50'),
 ('2|2|1|y','CALL --rollback'),('2|2|1|n','!CALL --rollback'),
 ('2|2|9','!CALL'),('2|1|bad','!CALL'),('2|4|y','CALL --rollback'),
 ('2|1|192.0.2.50|n','!CALL --apply'),('1||||y','GATE --tailnet'),
 ('2|2|2|y','CALL --apply 192.0.2.34/32\n'),
 ('2|1|198.51.100.1 198.51.100.2|y','CALL --apply 198.51.100.1 198.51.100.2'),
 ('3|2|10.1.1.4|||y','REMOTE 1 0 list [10.1.1.2 10.1.1.3 10.1.1.4] --lan-network lan'),
 ('3|3|1|||y','REMOTE 1 0 list [10.1.1.3] --lan-network lan'),
 ('3|7|||y','REMOTE 1 0 off [] --lan-network lan'),
 ('3|5|||n','!REMOTE 1 0 off [10.1.1.2 10.1.1.3] --lan-network lan'),
 ('2|3|3|0|4|3|||y','REMOTE 1 1 list [10.1.1.2 10.1.1.3] --lan-network lan')]
for choice,flags in [('3|1','1 0 all'),('3|5','1 0 off'),('3|6','1 0 list'),('4|1','1 0 list'),('4|2','0 0 list'),('4|3','1 1 list'),('4|4','1 0 list')]:
 cases.append((choice+'|||y','REMOTE '+flags+' [10.1.1.2 10.1.1.3] --lan-network lan'))
for cmds,expected in cases:
 lst='192.0.2.34/32'
 if cmds.startswith('2|2|2'): lst+='\n192.0.2.50/32'
 if '198.51.100.1 ' in cmds: lst='No managed site routes.'
 with tempfile.TemporaryDirectory() as d:
  script=Path(d)/'menu.sh'
  script.write_bytes(("LIST='"+lst+"'\n"+s).encode())
  r=sp.run(['C:/Program Files/Git/bin/bash.exe','--posix',script.as_posix()],input=(cmds.replace('|','\n')+'\n0\n0\n').encode(),capture_output=True)
 assert not r.stderr and r.returncode==0 and (expected.lstrip('!').encode() in r.stdout)!=expected.startswith('!'),(cmds,r.stderr,r.stdout.decode()[:600])
 print(cmds,'OK')

# Display-only paths must never write a gateway config or invoke its service.
fixture=r'''
alias_file=$tmp/alias
base=$tmp/base
init=$tmp/init
trap 'rm -f "$tmp/s" "$tmp/g" "$tmp/r" "$alias_file" "$tmp/init" "$tmp/touched" "$base/config.json"; rmdir "$base" "$tmp"' EXIT
mkdir "$base"
echo original >"$base/config.json"
printf '#!/bin/sh\ntouch "%s/touched"\n' "$tmp" >"$init"
chmod +x "$init"
color=0 rule=--- ui_cols=80
get_field(){ cat "$base/config.json"; }
show_name
name_settings <<'INPUT' || exit 1
1
义乌家里
INPUT
[ "$(cat "$alias_file")" = 义乌家里 ] || exit 2
show_name
if valid_alias "$(printf 'bad\033[2J')"; then exit 3; fi
name_settings <<'INPUT' || exit 4
2
n
INPUT
[ -f "$alias_file" ] || exit 5
name_settings <<'INPUT' || exit 6
2
y
INPUT
[ ! -e "$alias_file" ] || exit 7
show_name
[ ! -e "$tmp/touched" ] && [ "$(get_field)" = original ] || exit 9
'''
r=sp.run(['C:/Program Files/Git/bin/bash.exe','--posix','-s'],input=(s.rsplit('\nmain',1)[0]+'\n'+fixture).encode(),capture_output=True)
out=r.stdout.decode()
assert not r.returncode and not r.stderr and '节点名称    义乌家里' in out and out.count('节点名称    original')==2 and '当前名称    义乌家里' in out and '[3]' not in out,(r.returncode,r.stderr,out[-400:])
print('Display alias, cancellation, reset, no restart and menu options OK')

import unicodedata
frame=[line.split("'")[-2] for line in Path('tailnet.sh').read_text(encoding='utf8').splitlines() if any(c in line for c in '╔║╚')]
assert [sum(2 if unicodedata.east_asian_width(c) in 'WF' else 1 for c in line) for line in frame]==[42]*3
print('Title alignment OK')
