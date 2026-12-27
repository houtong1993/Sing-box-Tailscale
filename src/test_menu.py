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

# Run display and OAuth error paths with offline fixtures only.
fixture = r'''
name_file=$tmp/test-name
get_field(){
    case "$1" in
        *hostname*) echo local-router;;
        *domain_suffix*) echo .demo.ts.net;;
    esac
}
curl(){
    case "$*" in *fixture-secret*|*fixture-token*) exit 2;; esac
    payload=$(cat)
    case "$*" in
        *oauth/token)
            [ "$scenario" != offline ] || return 1
            [ "$payload" = 'client_id=test&client_secret=tskey-client-fixture-secret&grant_type=client_credentials&scope=devices%3Acore%3Aread' ] || return 1
            echo fixture-token;;
        */device/nTest)
            [ "$payload" = 'Authorization: Bearer fixture-token' ] || return 1
            echo device;;
        *) return 1;;
    esac
}
jsonfilter(){
    data=$(cat)
    case "$data:$2" in
        fixture-token:@.access_token) echo fixture-token;;
        device:@.nodeId) echo "$node";;
        device:@.name) echo "$dns";;
        *) return 1;;
    esac
}
color=0
trap 'rm -f "$tmp/s" "$tmp/r" "$tmp/g" "$name_file"; rmdir "$tmp"' EXIT
show_name
printf '%s\n' nTest test tskey-client-fixture-secret local-router > "$name_file"
scenario=ok node=nTest dns=renamed.demo.ts.net
show_name
dns=new-name.demo.ts.net.
show_name
node=nOther
show_name
node=nTest dns=wrong.other.ts.net
show_name
dns='bad name.demo.ts.net'
show_name
scenario=offline
show_name
scenario=ok
printf '%s\n' nTest test tskey-client-fixture-secret changed-router > "$name_file"
show_name
'''
r=sp.run(['C:/Program Files/Git/bin/bash.exe','--posix','-s'],input=(s.rsplit('\nmain',1)[0]+'\n'+fixture).encode(),capture_output=True)
out=r.stdout.decode()
assert not r.returncode and not r.stderr and out.count('本地名称    local-router')==8,(out,r.stderr)
assert out.count('同步不可用')==5 and 'renamed' in out and 'new-name' in out and 'fixture-' not in out,out
print('Name display and fallback tests OK')

# Simulate an interactive terminal without accessing the actual router or /root.
setup = r'''
interactive=0
ui_cols=80
rule=---
stty(){ return 0; }
scenario=ok node=nTest dns=verified.demo.ts.net
name_settings <<'INPUT'
1
nTest
test
tskey-client-fixture-secret
y
INPUT
[ "$?" = 0 ] || exit 1
show_name
scenario=offline
name_settings <<'INPUT'
1
nOther
test
tskey-client-other
INPUT
scenario=ok
show_name
name_settings <<'INPUT'
2
y
INPUT
[ ! -e "$name_file" ] || exit 1
'''
mock=s.rsplit('\nmain',1)[0].replace('[ -t 0 ]','true')+'\n'+fixture.split('\nshow_name')[0]+setup
r=sp.run(['C:/Program Files/Git/bin/bash.exe','--posix','-s'],input=mock.encode(),capture_output=True)
out=r.stdout.decode()
assert not r.returncode and not r.stderr and out.count('节点名称    verified')==2 and 'fixture-' not in out,(out,r.stderr)
print('Setup, failed update retention and removal OK')
