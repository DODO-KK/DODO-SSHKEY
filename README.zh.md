# DODO-SSHKEY

[English](README.md) · [日本語](README.ja.md) · **中文**

导入 DODO株式会社的 SSH key，并加固服务器的 SSH 服务。同一个脚本适用于新版和很旧的 Linux、Proxmox VE 以及 OpenWrt。

## 快速开始

以 root 运行（使用 `sudo` 时，把命令末尾改为 `| sudo sh`）：

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

没有 `curl` 时，例如 OpenWrt：

```sh
wget -qO- https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

运行后会打开菜单。确认设置摘要之前，不会做任何修改。

命令末尾的写法决定脚本做什么：

| 命令末尾 | 作用 |
|---|---|
| `\| sh` | 打开菜单 |
| `\| DODO_CHECK=1 sh` | [检查当前设置](#检查)，不做修改 |
| `\| DODO_RESTORE=latest sh` | [撤销最近一次运行](#撤销) |
| `\| DODO_NONINTERACTIVE=1 sh` | [不提问，直接应用推荐配置](#无人值守运行) |

使用 `sudo` 时，写在变量之前：`| sudo DODO_CHECK=1 sh`

## 菜单

| 选项 | 作用 |
|---|---|
| `推荐配置` | 导入 key、端口 10022、关闭密码登录、fail2ban、关闭隧道和端口转发 |
| `Key和端口` | 导入 key、端口 10022、关闭密码登录 |
| `自定义设置` | 逐项选择，例如需要使用 SSH 隧道的服务器 |
| `检查状态` | 查看当前设置 |
| `恢复设置` | 撤销以前的运行（有记录时显示） |
| `导入PVE防火墙` | 只配置 [Proxmox VE 防火墙](#proxmox-ve-防火墙)（在 Proxmox VE 上显示） |
| `升级Debian` | [升级 Debian](#debian-升级)（在 Debian 11 和 12 上显示） |

结束时会显示修改了哪些内容：

```text
[ ok ] root 现有 DODO key 4 个，已删除其他 key 1 个
[ .. ] 正在应用 SSH 设置
[ ok ] 登录测试: 通过（RSA 2048 key，端口 10022）
[ ok ] SSH 设置已应用
[ .. ] 正在安装，请稍候: fail2ban
[ ok ] fail2ban: 已启用，端口 10022（nftables）

结果
------------------------------------------------------------
SSH key           root 现有 DODO key 4 个，已删除其他 key 1 个
SSH 端口           22 -> 10022
密码登录           开启 -> 关闭
隧道               关闭
登录测试           通过（RSA 2048 key，端口 10022）
fail2ban          已启用，端口 10022（nftables）
备份               /root/dodo-sshkey-backup/20261227-101500
登录命令           ssh -p 10022 root@203.0.113.10
```

## 处理过程

1. **Key**：先逐行检查 key 列表，再开始修改。如果服务器上还有其他 key，会列出并询问是否删除。Proxmox VE 的 key 文件由整个集群共用，因此其他 key 始终保留。DODO 已停用的 key 会被删除。
2. **设置**：以一个整块写在 `/etc/ssh/sshd_config` 的开头，然后检查 SSH 服务实际生效的值，避免因为其他文件中的设置而仍然允许密码登录。以前运行时关闭的功能会保持关闭，直到[撤销](#撤销)该次运行。
3. **防火墙**：在 UFW、firewalld 和 iptables 中，为新端口设置与原端口相同的规则，包括对地址或网卡的限制，同时写入开机时载入的已保存规则。SELinux 中也会登记新端口。
4. **登录测试**：脚本使用临时 RSA key 登录本机，确认 key 登录可用。
5. **手动确认**：从第二个窗口登录成功之前，新旧端口同时开启。选择“成功”会关闭旧端口，“未测试”保留两个端口，“恢复”回到原来的设置。在 OpenWrt 上，确认期间只开启新端口。
6. **fail2ban**：10 分钟内登录失败 3 次的地址封禁 12 小时，一天内被封禁 5 次的地址封禁一周。只有确认测试封禁已写入防火墙，才会显示“已启用”。如果 fail2ban 已在运行，但不在所选设置之内，则只把它的端口改为新端口。

在第 5 步确认之前，如果某一步失败、连接中断或按下 `Ctrl-C`，会自动恢复原来的设置。

**不会自动处理：** 直接写在 nftables 中的规则、由其他程序（如 CSF）或自写脚本在开机时载入的规则，以及服务器外部的防火墙和端口转发（如云安全组、路由器）。请自行添加 TCP 10022。如果本机防火墙可能拦截新端口，或者重启后会拦截，旧端口会保持开启。如需关闭，请通过新端口登录后再运行一次脚本。

## 检查

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_CHECK=1 sh
```

```text
Debian GNU/Linux 13 (trixie), OpenSSH

[ ok ] SSH 端口           10022
[ ok ] 密码登录           关闭
[ -- ] root 登录          仅限 key
[ -- ] 隧道               关闭
[ ok ] DODO key          root: 4 / 4
[ -- ] 其他账号           deploy (1)
[ ok ] fail2ban          开启，当前封禁地址: 2
[ -- ] 防火墙             nftables
```

`[warn]` 表示需要处理：仍可使用密码登录、缺少 DODO key、仍有旧的 DODO key、fail2ban 封禁的端口与 SSH 端口不一致，或防火墙规则在下次重启后会失效。此时退出码为 1，否则为 0。“其他账号”列出服务器上其他持有 SSH key 的用户。

## 撤销

每次运行都会把原文件保存在 `/root/dodo-sshkey-backup/` 中单独的文件夹里。菜单中的“恢复设置”会列出这些记录。不使用菜单时：

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_RESTORE=latest sh
```

`latest` 撤销最近一次运行。填写文件夹名称，例如 `DODO_RESTORE=20261227-101500`，则撤销该次以及之后的所有运行。Key、端口、密码登录和 fail2ban 会恢复原状；如果原来的端口此后已在防火墙中关闭，脚本会重新放行；无法放行时保持当前设置。已安装的软件包、已放行的防火墙端口和 Debian 升级不会撤销。

## 无人值守运行

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_NONINTERACTIVE=1 sh
```

此命令应用推荐配置，删除其他 key（保留备份），并在登录测试通过后立即关闭旧端口。如果测试未通过或无法执行，则保持原来的设置。如果服务器外部的防火墙或端口转发尚未添加新端口，请加上 `DODO_KEEP_OLD_SSH_PORT=1`。

在没有终端的环境中（如 cloud-init，或不带 `-t` 的 `ssh`），必须设置 `DODO_NONINTERACTIVE=1`。

<details>
<summary><b>全部变量</b></summary>

| 变量 | 默认值 | 含义 |
|---|---|---|
| `DODO_NONINTERACTIVE` | `0` | `1`：不提问 |
| `DODO_CHECK` | `0` | `1`：只显示当前设置 |
| `DODO_RESTORE` | 空 | `latest` 或备份文件夹的名称：撤销 |
| `DODO_LANG` | 询问 | `en`、`ja` 或 `zh`；不提问时使用终端的语言 |
| `DODO_INSTALL_KEYS` | `1` | 导入 key |
| `DODO_KEEP_OTHER_KEYS` | `0` | `1`：保留不属于 DODO 的 key |
| `DODO_USER` | `root` | 导入 key 的用户 |
| `DODO_KEY_URL` | 本仓库 | key 列表：`https://…` 或 `file:///路径` |
| `DODO_DISABLE_PASSWORD_LOGIN` | `1` | 关闭密码登录 |
| `DODO_CHANGE_SSH_PORT` | `1` | 修改端口 |
| `DODO_SSH_PORT` | `10022` | 新端口 |
| `DODO_KEEP_OLD_SSH_PORT` | `0` | `1`：旧端口也保持开启 |
| `DODO_DISABLE_TCP_FORWARDING` | `1` | 关闭隧道和端口转发 |
| `DODO_LOGIN_TEST` | `1` | `0`：跳过登录测试 |
| `DODO_ENABLE_FAIL2BAN` | `1` | 配置 fail2ban |
| `DODO_ENABLE_ABUSE_REPORTS` | `0` | `1`：向被封禁地址的 abuse 联系人发送邮件（需要 `sendmail` 或 `mail`） |
| `DODO_SPAMHAUS_REPORT_TO` | 空 | 上述邮件的额外收件人 |
| `DODO_CONFIGURE_PVE_FIREWALL` | `0` | `1`：配置 Proxmox VE 防火墙 |
| `DODO_UPGRADE_DEBIAN13` | `0` | `1`：只升级 Debian |
| `DODO_DEBIAN13_MIRROR` | `global` | `global`（deb.debian.org）或 `cn`（mirrors.aliyun.com） |

开关类变量只接受 `0` 或 `1`。在菜单中，启用哪些功能由所选的选项决定，其他变量同样有效。

</details>

## 安全说明

- 本仓库只包含公钥：[`authorized_keys`](authorized_keys)。导入后，DODO 可以用对应的私钥登录。如需收回权限，请删除 `~/.ssh/authorized_keys` 中从 `# BEGIN DODO-SSHKEY keys` 到 `# END DODO-SSHKEY keys` 的内容。
- 如需先阅读脚本再运行：

  ```sh
  curl -fsSLO https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh
  less import_key.sh
  sh import_key.sh
  ```

- Key 列表只接受 HTTPS 地址或本地文件。
- 除端口和密码登录外，还会应用以下设置：root 只能用 key 登录、禁止空密码、每个连接最多尝试登录 6 次、打开 4 个会话、登录限时 30 秒、关闭 agent 和 X11 转发、记录详细的登录日志、无响应的连接在 10 分钟后断开。
- 登录测试使用的 key 只为该测试生成，只能执行 `true`，测试后立即删除。

## 特殊情况

**无法访问 GitHub。** 把 `import_key.sh` 和 `authorized_keys` 复制到 `/root`，然后运行：

```sh
DODO_KEY_URL=file:///root/authorized_keys sh /root/import_key.sh
```

**OpenWrt 19.07。** 请先运行 `opkg update && opkg install ca-bundle libustream-openssl`。

**很旧的服务器。** 列表中的第一个 key 是 RSA 2048，不支持长 key 的系统和设备也能使用。7.2 之前的 OpenSSH（CentOS 6、Debian 8、Ubuntu 14.04）对 RSA key 只支持 SHA-1 签名，新版客户端默认拒绝。请仅在连接这类服务器时放行：

```sh
ssh -o PubkeyAcceptedAlgorithms=+ssh-rsa -o HostKeyAlgorithms=+ssh-rsa \
  -o KexAlgorithms=+diffie-hellman-group14-sha1 -p 10022 root@SERVER
```

### Debian 升级

- Debian 11 先升级到 12，重启后再运行一次脚本升级到 13。Debian 不支持跨版本升级。
- 第三方软件源会被停用，原文件在备份中。修改过的配置文件会保留。
- 连接中断时升级会继续进行，日志为 `/var/log/dodo-debian-upgrade-*.log`。
- Proxmox VE 不能使用此选项。

### Proxmox VE 防火墙

| 级别 | 设置 |
|---|---|
| 数据中心选项 | 启用、ebtables 启用、日志限速 `enable=1,rate=1/second,burst=5`、Input `DROP`、Output `ACCEPT`、Forward `ACCEPT` |
| 数据中心规则 | 放行 TCP 10022、SSH 当前使用的端口、`Web` 和 TCP 8006 |
| 节点选项 | 启用、SMURFS 过滤启用、TCP flags 过滤关闭、NDP 启用、nftables 预览关闭、日志级别 `nolog` |

原有的规则、别名和组会保留。数据中心选项对集群的所有节点生效。

## 遇到问题时

| 情况 | 处理方法 |
|---|---|
| 新端口没有响应 | 在服务器外部的防火墙或端口转发中添加 TCP 10022。在此之前请选择“未测试”或“恢复”。 |
| 旧端口仍然开启 | 脚本无法确认防火墙已放行新端口。请通过新端口登录，然后再运行一次脚本。 |
| 自己的地址被 fail2ban 封禁 | 在控制台或从其他地址运行：`fail2ban-client set sshd unbanip 地址` |
| 某个地址不应被封禁 | 将其加入 `/etc/fail2ban/jail.local` 中 `[DEFAULT]` 部分的 `ignoreip`，然后重启 fail2ban。 |
| 完全无法登录 | 在服务器控制台[撤销](#撤销)最近一次运行。 |
| 某个程序报错 | 详细信息在备份文件夹的 `log` 文件中。 |

## 已测试的系统

Debian 9 至 13 和 sid、Ubuntu 16.04 至 26.04 LTS、CentOS 6 和 7、Rocky Linux 8 至 10、Fedora 45、openSUSE Leap 15.6 和 Tumbleweed、Alpine 3.25、Arch Linux、Proxmox VE 9.3、OpenWrt 19.07 至 24.10（Dropbear 仅支持 key、端口和密码登录设置）。只有系统仍提供 fail2ban 软件包时才会安装；CentOS 6 和 7 已不再提供。
