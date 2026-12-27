# Sing-box Tailscale 网关

通过 Windows 中文菜单管理 iStoreOS 的独立 sing-box Tailscale 服务。每台路由器保存自己的节点身份和远端设备名单。

## 在 Windows 上使用

下载 [Tailscale网关管理.bat](./Tailscale网关管理.bat)，放在已有的 istoreOS-devices.txt 旁边。没有清单时新建同名 UTF-8 文本，每行填写路由器 IPv4、空格和地点名，例如 `192.0.2.1 示例网关`。这是文档示例地址，请换成实际地址。不要将清单上传到 GitHub。

1. 安装 Windows OpenSSH 客户端。在本地局域网双击 BAT，选路由器，核对 SSH 主机指纹。按 2 可选配免密登录。
2. 按 9 并输入 YES，让路由器从本项目 main 分支下载管理程序并校验 SHA256。要求有 curl、base64、sha256sum 和 ubus。此步只安装菜单。按 1 通过 SSH 打开已安装的菜单，不检查更新。
3. 首次部署前先备份 iStoreOS。确认 PassWall2 正常、sing-box 1.14+ 含 with_tailscale、同一 Tailnet 开启 MagicDNS。进入网关菜单选 1，核对 LAN 和授权链接，完成注册。
4. 只从本地 Wi-Fi 访问异地设备，选 2 加入异地 LAN IPv4。选 4 查看，选 3 按序号删除。两地网段不能重叠，异地子网路由须获批准，访问策略须允许本地网关连接目标端口。用本机作为 Wi-Fi 网关，关闭手机 Tailscale 和移动数据，测试实际服务端口。

仅在需要远程管理时，于添加名单之前选 5。此操作会启用 LuCI 访问、内置 SSH 和本地子网发布，专用服务将以 root 运行。操作可能中断远程连接。请限制访问策略。详见 [维护手册](MAINTENANCE.md)。
