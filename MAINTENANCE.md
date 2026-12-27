# AI 维护手册

## 代码和发布

src/menu.in 为入口，src 下三个 sh 分别负责基础网关、远程管理和目标路由。执行 python src/build.py 重建 tailnet.sh。用 Git Bash 运行 sh tailnet.sh --self-test，在 Windows 项目根目录执行 python src/test_menu.py。发布前运行 sha256sum tailnet.sh > tailnet.sha256（Git Bash），同一次提交上传脚本和校验文件。禁止提交真实清单、SSH 材料、授权链接、状态和现场日志。

BAT 从自身读取 PowerShell，按自身路径找清单。按 9 时，路由器使用 HTTPS 获取 main 的校验文件和脚本，信任该仓库的发布权限。SHA256 用于检出文件损坏与版本错配，不能防止仓库本身被篡改。通过语法检查和自检才在 /root/tailnet-manager 内替换，保留上一份 tailnet.previous.sh。若需退回菜单，先检查该文件并在 LAN SSH 中用 sh 运行它。菜单版本回退不会恢复网关配置。

## 运维顺序

权限和名单可独立修改。native-access-backup/hosts 保存指定 IPv4。更改权限时先从 site-route-backup/before.json 读取不含附加远端规则的配置，再重建权限并重新插入远端规则，同步更新两层快照。重新安装基础网关前须记录并清空名单、关闭权限。

基础安装无通用卸载，保留 LuCI 备份、DNS 配置和安装输出的备份路径。不要直接删除 /etc/sing-box-tailscale/state。配置漂移时先比对备份，不强行覆盖。

故障时检查 /etc/init.d/sing-box-tailscale status 和 nft list chain inet istoreos_tailnet_http transparent。计数不动先核对客户端网关、接口和目标。计数增加仍超时先核对异地路由、权限及服务。验收时测试实际 TCP/UDP 服务、普通上网、DNS 和本地管理。不要用 ping 代替应用测试。

已有托管配置请使用菜单操作。底层 remote 脚本不带参数会在未托管网关上同时启用三项权限。已有配置时禁止直接重复应用，保存了本地名单时也禁止直接回滚。切换 LAN 前先关闭本地访问。重新探测 LuCI 监听端口可再次选择开启网页管理。
