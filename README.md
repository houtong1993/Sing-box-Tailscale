# Sing-box Tailscale 网关

通过 Windows 中文菜单管理 iStoreOS 的独立 sing-box Tailscale 服务。每台路由器保存自己的节点身份和远端设备名单。

## 在 Windows 上使用

下载 [Tailscale网关管理.bat](./Tailscale网关管理.bat)，放在已有的 istoreOS-devices.txt 旁边。没有清单时新建同名 UTF-8 文本，每行填写路由器 IPv4、空格和地点名，例如 `192.0.2.1 示例网关`。这是文档示例地址，请换成实际地址。不要将清单上传到 GitHub。

1. 安装 Windows OpenSSH 客户端。在本地局域网双击 BAT，选路由器，核对 SSH 主机指纹。按 2 可选配免密登录。
2. 按 9 并输入 YES，让路由器从本项目 main 分支下载管理程序并校验 SHA256。要求有 curl、base64、sha256sum 和 ubus。此步只安装菜单。按 1 通过 SSH 打开已安装的菜单，不检查更新。
3. 首次部署前先备份 iStoreOS。确认 PassWall2 正常、sing-box 1.14+ 含 with_tailscale、同一 Tailnet 开启 MagicDNS。进入网关菜单选 1，核对 LAN 和授权链接，完成注册。

## 二级菜单

在本地 LAN 操作，变更可能重启专用服务并中断远程连接。子菜单操作后留在当前页，按 0 返回，主菜单按 0 退出。

- **1 网关配置**  首次安装或重新配置。已有网关只改权限时无需重装。
- **2 远端访问管理**  本地访问异地设备。子菜单 1 添加 IPv4 或 CIDR，多项空格分隔，2 按序号删除，3 查看，4 清空。两地网段不能重叠。
- **3 本地访问管理**  异地访问本地设备。1 开放整个所选 LAN，2 添加本地 IPv4 并切换至指定开放，3 按序号删除，4 查看名单，5 关闭并保留名单，6 恢复指定开放，7 清空并关闭。全部开放期间删除指定条目不会限制整段访问。指定模式删除最后一项会关闭共享。
- **4 路由访问权限管理**  1 和 2 开关 LuCI，3 和 4 开关内置 Tailscale SSH。开启 SSH 会让专用服务以 root 运行。请预先核对 SSH 授权。这里不修改本地登录设置。
- **5 查看服务状态**  查看专用服务、发布路由和防火墙计数。主菜单显示配置状态和节点名。

指定开放按主机发布 /32 路由。切换模式后请核对 Tailscale 控制台中的路由审批和访问策略。通过外部客户端测试已授权设备、未授权设备、LuCI 和 SSH，再从本地验证原有远端名单。

## 6 节点名称同步（可选）

默认关闭，不配置也可正常使用网关。此功能只改变菜单显示，不改本机 hostname，不启动 sing-box API，不重启服务。

1. 在 [Tailscale Machines](https://login.tailscale.com/admin/machines) 打开这台网关的详情，复制 Node ID（通常以 n 开头）。
2. 按 [Tailscale OAuth 客户端说明](https://tailscale.com/docs/features/oauth-clients) 创建独立客户端，只授予 Devices Core 读取权限（`devices:core:read`）。该权限可能读取整个 Tailnet 的设备信息，脚本只请求指定设备。请勿使用登录授权密钥或提供写权限。
3. 通过本地可信 SSH 进入菜单，选 **6 → 1**，依次输入 Node ID、OAuth Client ID 和 Client Secret。输入 Secret 时不回显。核对两个名称后按 y 保存。请勿把凭据发给他人。
4. 每次进入主菜单时查询一次。页面停留期间不会轮询。网络异常、设备不匹配或授权失效时显示本地名称。需 curl、可用的 HTTPS 证书和正确的路由器时间，每次查询包含两次最长各 3 秒的请求。

凭据明文保存在路由器 `/root/.tailnet-menu-name`（权限 600）。请保护路由器和备份。**6 → 2** 只移除本机凭据，不再使用时请同时在管理端撤销 OAuth 客户端。更换节点身份后请重新绑定。
