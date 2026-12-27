from pathlib import Path
p=Path(__file__).resolve().parent
out=(p/'menu.in').read_text(encoding='utf8')
for k,pattern in [('g','*gateway.sh'),('r','*remote*.sh'),('s','*site-route.sh')]:
    script,=p.glob(pattern)
    source=script.read_text(encoding='utf8')
    end='TAILNET_END_'+k
    assert end not in source
    out+=f"""cat > "$tmp/{k}" <<'{end}' || exit 1
{source.rstrip()}
{end}
"""
out+='''if [ "${1:-}" = --self-test ]; then
    for f in "$tmp/g" "$tmp/r" "$tmp/s"; do
        sh -n "$f" && sh "$f" --help >/dev/null || exit 1
    done
    say '三个内置脚本均通过语法和帮助检查。'
    exit 0
fi
main
'''
(p.parent/'tailnet.sh').write_bytes(out.encode())
