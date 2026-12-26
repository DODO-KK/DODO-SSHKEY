# DODO-SSHKEY

**English** · [日本語](README.ja.md) · [中文](README.zh.md)

Imports the SSH keys of DODO K.K. and secures the SSH service of a server. One script for current and very old Linux systems, Proxmox VE and OpenWrt.

## Quick start

Run as root (with `sudo`, end the command with `| sudo sh`):

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

Without `curl`, for example on OpenWrt:

```sh
wget -qO- https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh | sh
```

A menu opens. Nothing is changed before you confirm the summary.

The end of the command decides what the script does:

| End of the command | What it does |
|---|---|
| `\| sh` | menu |
| `\| DODO_CHECK=1 sh` | [shows the current settings](#check), changes nothing |
| `\| DODO_RESTORE=latest sh` | [undoes the last run](#undo) |
| `\| DODO_NONINTERACTIVE=1 sh` | [recommended settings without questions](#without-questions) |

`sudo` goes before the variable: `| sudo DODO_CHECK=1 sh`

## Menu

| Entry | What it does |
|---|---|
| `recommended` | keys, port 10022, no password login, fail2ban, no tunnels or port forwarding |
| `key-and-port` | keys, port 10022, no password login |
| `custom-setup` | every option separately, for example for servers that are used for SSH tunnels |
| `check` | shows the current settings |
| `restore` | undoes earlier runs (shown if there are any) |
| `import-pve-fw` | [firewall of Proxmox VE](#proxmox-ve-firewall) only (shown on Proxmox VE) |
| `debian-upgrade` | [upgrades Debian](#debian-upgrade) (shown on Debian 11 and 12) |

At the end the script shows what has changed:

```text
[ ok ] 4 DODO keys for root, other keys removed: 1
[ .. ] Applying the SSH settings
[ ok ] Login test: passed (RSA 2048 key, port 10022)
[ ok ] SSH settings applied
[ .. ] Installing, please wait: fail2ban
[ ok ] fail2ban: active on port 10022 (nftables)

Result
------------------------------------------------------------
SSH keys          4 DODO keys for root, other keys removed: 1
SSH port          22 -> 10022
Password login    on -> off
Tunnels           off
Login test        passed (RSA 2048 key, port 10022)
fail2ban          active on port 10022 (nftables)
Backup            /root/dodo-sshkey-backup/20261227-101500
Log in with       ssh -p 10022 root@203.0.113.10
```

## What happens on the server

1. **Keys.** The list is checked line by line before anything is changed. If the server has other keys, the menu shows them and asks whether to remove them. On Proxmox VE they always stay, because the file belongs to the whole cluster. A key that DODO no longer uses is removed.
2. **Settings.** They are written as one block at the top of `/etc/ssh/sshd_config`. The script then checks what the SSH server really uses, so another file cannot leave password login on. What an earlier run has turned off stays off until you [undo](#undo) that run.
3. **Firewall.** In UFW, firewalld and iptables the new port gets the same rules as the old one, with the same limits to addresses or network cards, and also in the saved rules that are loaded at boot. SELinux is told about the new port.
4. **Login test.** The script logs in to the server itself with a temporary RSA key.
5. **Your test.** SSH listens on the old and the new port until you have logged in from a second window. `works` closes the old port, `later` keeps both, `restore` brings the previous settings back. On OpenWrt only the new port is open during this test.
6. **fail2ban.** Three failed logins within 10 minutes block an address for 12 hours; five blocks within a day, for a week. It counts as active only after a test block has really arrived in the firewall. If fail2ban already runs and is not part of the chosen settings, it only follows the new port.

If a step fails, the connection drops or you press `Ctrl-C` before step 5 is confirmed, the previous settings come back by themselves.

**Not covered:** rules written directly in nftables, rules that another program such as CSF or a script of your own loads at boot, and firewalls or port forwarding outside the server, such as cloud security groups or a router. Add TCP 10022 there yourself. If the firewall of the server may block the new port, or would block it after a restart, the old one stays open. To close it later, log in on the new port and run the script again.

## Check

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_CHECK=1 sh
```

```text
Debian GNU/Linux 13 (trixie), OpenSSH

[ ok ] SSH port          10022
[ ok ] Password login    off
[ -- ] Root login        keys only
[ -- ] Tunnels           off
[ ok ] DODO keys         root: 4 / 4
[ -- ] Other accounts    deploy (1)
[ ok ] fail2ban          on, blocked addresses: 2
[ -- ] Firewall          nftables
```

`[warn]` marks what needs attention: password login that is still possible, missing DODO keys, an old DODO key, fail2ban blocking another port than the one SSH uses, or a firewall rule that is lost at the next restart. The exit code is then 1, otherwise 0. `Other accounts` lists the other users of the server with SSH keys.

## Undo

Every run keeps the original files in its own folder in `/root/dodo-sshkey-backup/`. The menu entry `restore` shows these runs. Without the menu:

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_RESTORE=latest sh
```

`latest` undoes the last run. The name of a folder, such as `DODO_RESTORE=20261227-101500`, undoes that run and all later ones. Keys, port, password login and fail2ban return to what they were. If the earlier port has been closed in the firewall since then, the script opens it again; where it cannot, it keeps the present settings. Installed packages, opened firewall ports and a Debian upgrade stay.

## Without questions

```sh
curl -fsSL https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh |
  DODO_NONINTERACTIVE=1 sh
```

This applies the recommended settings, removes other keys (with a backup) and closes the old port as soon as the login test has passed. If the test fails or cannot run, the previous settings stay. If a firewall or port forwarding outside the server does not have the new port yet, add `DODO_KEEP_OLD_SSH_PORT=1`.

Where there is no terminal, for example in cloud-init or over `ssh` without `-t`, `DODO_NONINTERACTIVE=1` is required.

<details>
<summary><b>All variables</b></summary>

| Variable | Default | Meaning |
|---|---|---|
| `DODO_NONINTERACTIVE` | `0` | `1`: ask nothing |
| `DODO_CHECK` | `0` | `1`: only show the current settings |
| `DODO_RESTORE` | empty | `latest` or the name of a backup folder: undo |
| `DODO_LANG` | ask | `en`, `ja` or `zh`; without questions the language of the terminal |
| `DODO_INSTALL_KEYS` | `1` | import the keys |
| `DODO_KEEP_OTHER_KEYS` | `0` | `1`: keep keys that are not from DODO |
| `DODO_USER` | `root` | user who gets the keys |
| `DODO_KEY_URL` | this repository | list of keys: `https://…` or `file:///path` |
| `DODO_DISABLE_PASSWORD_LOGIN` | `1` | turn password login off |
| `DODO_CHANGE_SSH_PORT` | `1` | change the port |
| `DODO_SSH_PORT` | `10022` | the new port |
| `DODO_KEEP_OLD_SSH_PORT` | `0` | `1`: keep the old port open as well |
| `DODO_DISABLE_TCP_FORWARDING` | `1` | turn tunnels and port forwarding off |
| `DODO_LOGIN_TEST` | `1` | `0`: skip the login test |
| `DODO_ENABLE_FAIL2BAN` | `1` | set up fail2ban |
| `DODO_ENABLE_ABUSE_REPORTS` | `0` | `1`: mail the abuse contact of a blocked address (needs `sendmail` or `mail`) |
| `DODO_SPAMHAUS_REPORT_TO` | empty | one more recipient of these mails |
| `DODO_CONFIGURE_PVE_FIREWALL` | `0` | `1`: set up the Proxmox VE firewall |
| `DODO_UPGRADE_DEBIAN13` | `0` | `1`: upgrade Debian, nothing else |
| `DODO_DEBIAN13_MIRROR` | `global` | `global` (deb.debian.org) or `cn` (mirrors.aliyun.com) |

Switches only accept `0` or `1`. In the menu, the entries decide what is turned on; the other values apply there as well.

</details>

## Security

- This repository holds public keys only: [`authorized_keys`](authorized_keys). After the import, DODO can log in with the matching private keys. To take this access back, delete the lines from `# BEGIN DODO-SSHKEY keys` to `# END DODO-SSHKEY keys` in `~/.ssh/authorized_keys`.
- To read the script before you run it:

  ```sh
  curl -fsSLO https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/main/import_key.sh
  less import_key.sh
  sh import_key.sh
  ```

- The list of keys is only accepted over HTTPS or from a local file.
- Besides the port and password login, these settings are made: root only with a key, no empty passwords, 6 login attempts and 4 sessions per connection, 30 seconds to log in, no agent or X11 forwarding, a detailed login log. Connections that no longer answer are closed after 10 minutes.
- The key of the login test is created for this test, can only run `true` and is deleted right afterwards.

## Special cases

**No access to GitHub.** Copy `import_key.sh` and `authorized_keys` to `/root` and run:

```sh
DODO_KEY_URL=file:///root/authorized_keys sh /root/import_key.sh
```

**OpenWrt 19.07.** Run `opkg update && opkg install ca-bundle libustream-openssl` first.

**Very old servers.** The first key in the list is RSA 2048, so it also fits systems and devices that do not accept long keys. For RSA keys, OpenSSH before 7.2 (CentOS 6, Debian 8, Ubuntu 14.04) only knows SHA-1 signatures, which current clients refuse by default. Allow them for that one connection:

```sh
ssh -o PubkeyAcceptedAlgorithms=+ssh-rsa -o HostKeyAlgorithms=+ssh-rsa \
  -o KexAlgorithms=+diffie-hellman-group14-sha1 -p 10022 root@SERVER
```

### Debian upgrade

- Debian 11 goes to 12 first. Reboot, then run the script again for 13; Debian does not support skipping a release.
- Third-party package sources are turned off; the original files are in the backup. Configuration files you have changed are kept.
- The upgrade goes on if the connection drops. Its log is `/var/log/dodo-debian-upgrade-*.log`.
- Not available on Proxmox VE.

### Proxmox VE firewall

| Level | Settings |
|---|---|
| Datacenter options | firewall on, ebtables on, log limit `enable=1,rate=1/second,burst=5`, input `DROP`, output `ACCEPT`, forward `ACCEPT` |
| Datacenter rules | accept TCP 10022, the port SSH uses now, `Web` and TCP 8006 |
| Node options | firewall on, SMURFS filter on, TCP flags filter off, NDP on, nftables preview off, log levels `nolog` |

Existing rules, aliases and groups stay. The datacenter options apply to every node of the cluster.

## If something goes wrong

| Situation | What to do |
|---|---|
| The new port does not answer | Add TCP 10022 to the firewall or port forwarding outside the server. Until then choose `later` or `restore`. |
| The old port is still open | The script could not make sure that the firewall lets the new port in. Log in on the new port, then run the script again. |
| Your address is blocked by fail2ban | On the console or from another address: `fail2ban-client set sshd unbanip ADDRESS` |
| An address must never be blocked | Add it to `ignoreip` in the section `[DEFAULT]` of `/etc/fail2ban/jail.local`, then restart fail2ban. |
| No login works any more | On the console of the server, [undo](#undo) the last run. |
| A program reported an error | Its messages are in the file `log` in the backup folder. |

## Tested systems

Debian 9 to 13 and sid, Ubuntu 16.04 to 26.04 LTS, CentOS 6 and 7, Rocky Linux 8 to 10, Fedora 45, openSUSE Leap 15.6 and Tumbleweed, Alpine 3.25, Arch Linux, Proxmox VE 9.3, OpenWrt 19.07 to 24.10 (Dropbear: keys, port and password login only). fail2ban is installed where the system still offers the package; CentOS 6 and 7 do not.
