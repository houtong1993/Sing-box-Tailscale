from pathlib import Path
import subprocess as sp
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
echo 'echo "REMOTE $*"' > "$tmp/r"
export LIST
main
"""
for cmds,expected in [('2|192.0.2.50|y','CALL --apply 192.0.2.34/32 192.0.2.50'),('3|1|y','CALL --rollback'),('3|1|n','!CALL --rollback'),('3|9','!CALL'),('2|192.0.2.50|n','!CALL --apply'),('2|bad','!CALL'),('1||||y','GATE --tailnet\n'),('5|||y','REMOTE --lan-network lan'),('6|||y','REMOTE --rollback --lan-network lan'),('7|y','CALL --rollback'),('3|2|y','CALL --apply 192.0.2.34/32\n'),('2|198.51.100.1 198.51.100.2|y','CALL --apply 198.51.100.1 198.51.100.2')]:
 lst='192.0.2.34/32'
 if cmds.startswith('3|2'): lst+='\n192.0.2.50/32'
 if '198.51.100.1 ' in cmds: lst='No managed site routes.'
 r=sp.run(['C:/Program Files/Git/bin/bash.exe','--posix','-c',"LIST='"+lst+"'\n"+s],input=(cmds.replace('|','\n')+'\n0\n').encode(),capture_output=True)
 assert r.returncode==0 and (expected.lstrip('!').encode() in r.stdout)!=expected.startswith('!'),(cmds,r.stderr,r.stdout.decode()[:600])
 print(cmds,'OK')
import re
source=Path('tailnet.sh').read_text(encoding='utf8').split('main() {')[0]
for term in ['xterm','xterm-256color']:
 def render(color):
  return sp.check_output(['C:/Program Files/Git/bin/bash.exe','-c',source+f'init=/missing; TERM={term}; color={color}; draw_menu'],encoding='utf8')
 raw=render(1)
 rows=re.findall(r'^  \x1b\[([0-9;]+)m\[([0-9])\]  ([^\x1b\n]+)\x1b\[0m$',raw,re.M)
 assert len(rows)==len(set(r[0] for r in rows))==9,rows
 assert re.sub(r'\x1b\[[0-9;]*m','',raw)==render(0)
 print(term,'9 full-color rows OK')
