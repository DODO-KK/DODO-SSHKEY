#!/bin/sh
# shellcheck disable=SC3043  # "local" works in every /bin/sh this script runs on (dash, ash, bash)
#
# DODO-SSHKEY: imports the DODO SSH keys and hardens the SSH service.
# Manual and supported systems: https://github.com/DODO-KK/DODO-SSHKEY
#
# Environment variables, with their defaults (switches take 0 or 1):
#   DODO_NONINTERACTIVE=0           1 = ask nothing, use the values below; needed where there is no terminal
#   DODO_CHECK=0                    1 = only show the current settings, change nothing
#   DODO_RESTORE=                   name of a backup folder, or latest: undo that run and all later ones
#   DODO_LANG=                      en, ja or zh; empty = ask, without questions the language of the terminal
#   DODO_INSTALL_KEYS=1             import the keys
#   DODO_KEEP_OTHER_KEYS=0          1 = keep the keys that are not in the DODO list
#   DODO_USER=root                  the user who gets the keys
#   DODO_KEY_URL=...                where the list of keys is: https://... or file:///path
#   DODO_DISABLE_PASSWORD_LOGIN=1
#   DODO_CHANGE_SSH_PORT=1
#   DODO_SSH_PORT=10022
#   DODO_KEEP_OLD_SSH_PORT=0        1 = keep listening on the old port too
#   DODO_DISABLE_TCP_FORWARDING=1
#   DODO_LOGIN_TEST=1               0 = skip the automatic login test
#   DODO_ENABLE_FAIL2BAN=1
#   DODO_ENABLE_ABUSE_REPORTS=0     1 = mail the network owner about every ban
#   DODO_SPAMHAUS_REPORT_TO=        one more address for these mails
#   DODO_CONFIGURE_PVE_FIREWALL=0
#   DODO_UPGRADE_DEBIAN13=0
#   DODO_DEBIAN13_MIRROR=global     global or cn

set -eu

DODO_NONINTERACTIVE="${DODO_NONINTERACTIVE:-0}"
DODO_CHECK="${DODO_CHECK:-0}"
DODO_RESTORE="${DODO_RESTORE:-}"
DODO_LANG="${DODO_LANG:-}"
DODO_INSTALL_KEYS="${DODO_INSTALL_KEYS:-1}"
DODO_KEEP_OTHER_KEYS="${DODO_KEEP_OTHER_KEYS:-0}"
DODO_USER="${DODO_USER:-root}"
DODO_KEY_URL="${DODO_KEY_URL:-https://raw.githubusercontent.com/DODO-KK/DODO-SSHKEY/refs/heads/main/authorized_keys}"
DODO_DISABLE_PASSWORD_LOGIN="${DODO_DISABLE_PASSWORD_LOGIN:-1}"
DODO_CHANGE_SSH_PORT="${DODO_CHANGE_SSH_PORT:-1}"
DODO_SSH_PORT="${DODO_SSH_PORT:-10022}"
DODO_KEEP_OLD_SSH_PORT="${DODO_KEEP_OLD_SSH_PORT:-0}"
DODO_DISABLE_TCP_FORWARDING="${DODO_DISABLE_TCP_FORWARDING:-1}"
DODO_LOGIN_TEST="${DODO_LOGIN_TEST:-1}"
DODO_ENABLE_FAIL2BAN="${DODO_ENABLE_FAIL2BAN:-1}"
DODO_ENABLE_ABUSE_REPORTS="${DODO_ENABLE_ABUSE_REPORTS:-0}"
DODO_SPAMHAUS_REPORT_TO="${DODO_SPAMHAUS_REPORT_TO:-}"
DODO_CONFIGURE_PVE_FIREWALL="${DODO_CONFIGURE_PVE_FIREWALL:-0}"
DODO_UPGRADE_DEBIAN13="${DODO_UPGRADE_DEBIAN13:-0}"
DODO_DEBIAN13_MIRROR="${DODO_DEBIAN13_MIRROR:-global}"

# Keys DODO no longer uses (start of the key). They are removed from the file that gets the DODO keys.
RETIRED_KEYS="AAAAB3NzaC1yc2EAAAADAQABAAAIAQC3OkRw3RUYX+/fSt8s+j0NSeTxeumcuoC4fACD7h4+"

SSHD_CONFIG=/etc/ssh/sshd_config
SSHD_DROPIN=/etc/ssh/sshd_config.d/00-dodo-sshkey.conf
# fail2ban reads .local files last: a jail.local, often a copy of jail.conf, would bring its own port back otherwise.
JAIL=/etc/fail2ban/jail.d/dodo-sshd.local
OLD_JAIL=/etc/fail2ban/jail.d/dodo-sshd.conf    # the name in earlier versions

PLATFORM=linux          # linux, proxmox or openwrt
OS_ID=unknown
OS_NAME=unknown
OS_VERSION_ID=""
PKG_MANAGER=""
SSH_IMPL=openssh        # openssh or dropbear
CAN_PROMPT=0            # 1 = questions can be asked
USE_MENU=0              # 1 = the user chooses in the menu, 0 = the variables above say what to do
UI_TOOL=""
UI_DEFAULT=""           # entry a menu starts on; empty = the first one
UI_FLAGS=""             # more options for whiptail and dialog
STAMP="$(date +%Y%m%d-%H%M%S)"
WORK=""                 # private temporary directory, removed at the end
LOCK=/var/run/dodo-sshkey.pid
LOCKED=0
BACKUP_ROOT=/root/dodo-sshkey-backup
BACKUP_DIR=""           # original files of this run, and the output of other programs
UNDO=0                  # 1 = SSH settings not confirmed yet: leaving now restores the originals
SSHD=""                 # path of the OpenSSH server
SSH_RUNNING=0
SSH_SOCKET=""           # the systemd socket that opens the SSH port, if there is one
CURRENT_PORTS=""        # the ports SSH uses before the change
ROOT_LOGIN=""           # PermitRootLogin before the change
STATE_PORTS=""          # what read_state found: ports,
STATE_PASSWORDS=""      # password login (1, 0 or empty = unknown),
STATE_FAIL2BAN=0        # whether fail2ban watches SSH,
STATE_FAIL2BAN_RUNS=0   # and whether it runs at all
AUTH_FILE=""            # the file with the keys of the user
MORE_KEY_FILES=""       # other files sshd reads keys of this user from
SHARED_KEY_FILES=""     # files with keys that open every account
KEY_ERROR=""            # why the list of keys or this file cannot be used
FIREWALL_NOTE=""        # why the new port may be blocked; empty = no reason found
FIREWALL_UNSAVED=0      # 1 = it is open now, but closed again after a restart
NOTES=""                # lines for the final report
KEY_RESULT=""
LOGIN_RESULT=""
FAIL2BAN_RESULT=""
PVE_RESULT=""
GREEN=""
YELLOW=""
RED=""
BOLD=""
PLAIN=""

# A login without "-", for example "su", can leave the sbin directories out.
PATH="${PATH:-/usr/bin:/bin}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

# ----------------------------------------------------------------------------------------- output

# Colours on a terminal only
setup_colors() {
    if [ ! -t 1 ] || [ ! -t 2 ] || [ -n "${NO_COLOR:-}" ]; then return 0; fi
    case "${TERM:-dumb}" in dumb|unknown) return 0 ;; esac
    GREEN="$(printf '\033[32m')"
    YELLOW="$(printf '\033[33m')"
    RED="$(printf '\033[31m')"
    BOLD="$(printf '\033[1m')"
    PLAIN="$(printf '\033[0m')"
}

ok() {
    printf '%s\n' "${GREEN}[ ok ]${PLAIN} $*"
}

info() {
    printf '%s\n' "[ .. ] $*"
}

warn() {
    printf '%s\n' "${YELLOW}[warn]${PLAIN} $*" >&2
}

die() {
    printf '%s\n' "${RED}[fail]${PLAIN} $*" >&2
    exit 1
}

# Runs a program whose output is only of interest if something goes wrong
quiet() {
    "$@" >>"$WORK/log" 2>&1
}

last_message() {
    grep -v '^[[:space:]]*$' "${1:-$WORK/log}" 2>/dev/null | tail -n 1
}

# t ENGLISH JAPANESE CHINESE: the text in the language of the user
t() {
    case "$DODO_LANG" in
        ja) printf '%s\n' "$2" ;;
        zh) printf '%s\n' "$3" ;;
        *)  printf '%s\n' "$1" ;;
    esac
}

on_off() {
    case "$1" in
        1) t "on" "有効" "开启" ;;
        0) t "off" "無効" "关闭" ;;
        *) echo "?" ;;
    esac
}

# before_after OLD NEW: "OLD -> NEW", or only NEW if nothing changed or OLD is not known
before_after() {
    case "$1" in ''|'?'|"$2") echo "$2" ;; *) echo "$1 -> $2" ;; esac
}

# pad TEXT COLUMNS: adds blanks. Chinese and Japanese characters have three bytes and take two columns.
pad() {
    local bytes wide space
    bytes="$(printf '%s' "$1" | wc -c)"
    wide="$(printf '%s' "$1" | LC_ALL=C tr -d '\001-\177' | wc -c)"
    space=$(($2 - bytes + wide / 3))
    if [ "$space" -lt 1 ]; then space=1; fi
    printf "%s%${space}s" "$1" ""
}

# row LABEL VALUE: a line of a table
row() {
    printf '%s%s\n' "$(pad "$1" 18)" "$2"
}

note() {
    NOTES="$NOTES- $*
"
}

have_cmd() {
    command -v "$1" >/dev/null 2>&1
}

# --------------------------------------------------------------------------------- windows, menus

setup_ui() {
    if [ "$DODO_NONINTERACTIVE" = 1 ] || ! (: </dev/tty >/dev/tty) 2>/dev/null; then
        return 0
    fi
    CAN_PROMPT=1
    if [ "$DODO_CHECK" != 1 ] && [ -z "$DODO_RESTORE" ]; then USE_MENU=1; fi
    case "${TERM:-dumb}" in dumb|unknown) return 0 ;; esac
    if have_cmd whiptail; then
        UI_TOOL=whiptail
    elif have_cmd dialog; then
        UI_TOOL=dialog
    fi
}

tty_print() {
    printf '%s\n' "$@" >/dev/tty
}

# tty_prompt QUESTION DEFAULT: fails when the terminal is gone or the user presses Ctrl-D
tty_prompt() {
    local answer
    printf '%s%s: ' "$1" "${2:+ [$2]}" >/dev/tty
    IFS= read -r answer </dev/tty || return 1
    printf '%s\n' "${answer:-$2}"
}

# box_size TEXT ENTRIES: sets BOX_H, BOX_W and BOX_FLAGS so that the window fits the terminal
box_size() {
    local size rows cols
    size="$(stty size </dev/tty 2>/dev/null || echo "24 80")"
    rows="${size% *}"
    cols="${size#* }"
    if [ "$rows" -lt 10 ] || [ "$cols" -lt 40 ]; then rows=24; cols=80; fi
    BOX_FLAGS=""
    BOX_H=$(($(printf '%s\n' "$1" | wc -l) + $2 + 8))
    BOX_W=$((cols - 2))
    if [ "$BOX_W" -gt 90 ]; then BOX_W=90; fi
    if [ "$BOX_H" -ge "$rows" ]; then
        BOX_H=$((rows - 1))
        if [ "$UI_TOOL" = whiptail ]; then BOX_FLAGS="--scrolltext"; fi
    fi
}

ui_run() {
    local label=button
    if [ "$UI_TOOL" = dialog ]; then
        label=label
        set -- --no-collapse "$@"   # keep the columns of a table
    fi
    "$UI_TOOL" --backtitle "$(t "Package configuration" "パッケージの設定" "软件包设置")" \
        --title "$(t "Configuring dodo-sshkey" "dodo-sshkey の設定" "配置 dodo-sshkey")" --output-fd 3 \
        "--yes-$label" "$(t "Yes" "はい" "是")" "--no-$label" "$(t "No" "いいえ" "否")" \
        "--ok-$label" "$(t "OK" "OK" "确定")" "--cancel-$label" "$(t "Back" "戻る" "返回")" "$@" \
        3>&1 >/dev/tty 2>/dev/tty </dev/tty
}

# ui_menu TEXT TAG DESCRIPTION [TAG DESCRIPTION]...: prints the chosen tag
ui_menu() {
    local text="$1" count number=0 preset=1 answer
    shift
    count=$(($# / 2))
    if [ -n "$UI_TOOL" ]; then
        box_size "$text" "$count"
        # shellcheck disable=SC2086
        ui_run $BOX_FLAGS $UI_FLAGS --default-item "${UI_DEFAULT:-$1}" --menu "$text" "$BOX_H" "$BOX_W" "$count" "$@"
        return
    fi
    tty_print "" "$text" ""
    while [ "$number" -lt "$count" ]; do
        number=$((number + 1))
        eval "answer=\"\${$((number * 2 - 1))}\""
        if [ "$answer" = "$UI_DEFAULT" ]; then preset="$number"; fi
        eval "tty_print \"$number) \$answer: \${$((number * 2))}\""
    done
    while :; do
        answer="$(tty_prompt "$(t "Select" "番号を選択" "请选择")" "$preset")" || return 1
        case "$answer" in
            ''|*[!0-9]*|????*) ;;
            *)
                if [ "$answer" -ge 1 ] && [ "$answer" -le "$count" ]; then
                    eval "printf '%s\n' \"\${$((answer * 2 - 1))}\""
                    return 0
                fi
                ;;
        esac
        tty_print "$(t "Please enter a number from 1 to $count." "1 から $count の番号を入力してください。" "请输入 1 到 $count 的数字。")"
    done
}

# ui_checklist TEXT NAME DESCRIPTION on|off [...]: prints the numbers of the chosen entries, one per line
ui_checklist() {
    local text="$1" count number state answer=""
    shift
    count=$(($# / 3))
    if [ -n "$UI_TOOL" ]; then
        text="$text $(t "The space bar switches an entry on or off." "スペースキーで切り替えます。" "按空格键切换。")"
        for number in $(seq "$count"); do   # every entry moves to the end, so the order stays
            set -- "$@" "$number" "$(pad "$1" 16)$2" "$3"
            shift 3
        done
        box_size "$text" "$count"
        # shellcheck disable=SC2086
        ui_run $BOX_FLAGS --separate-output --checklist "$text" "$BOX_H" "$BOX_W" "$count" "$@"
        return
    fi
    while :; do
        tty_print "" "$text" ""
        for number in $(seq "$count"); do
            state="$3"
            if [ "$number" = "$answer" ]; then
                if [ "$state" = on ]; then state=off; else state=on; fi
            fi
            tty_print "$number) [$(if [ "$state" = on ]; then echo x; else echo " "; fi)] $(pad "$1" 16)$2"
            set -- "$@" "$1" "$2" "$state"
            shift 3
        done
        answer="$(tty_prompt "$(t "Number to switch on or off, Enter to continue" "番号で切り替え、Enter で次へ" "输入序号切换，按 Enter 继续")" "")" || return 1
        if [ -z "$answer" ]; then break; fi
    done
    for number in $(seq "$count"); do
        if [ "$3" = on ]; then echo "$number"; fi
        shift 3
    done
}

# chosen LIST NUMBER: prints 1 if the number is in the list, otherwise 0
chosen() {
    if printf '%s\n' "$1" | grep -qx "$2"; then echo 1; else echo 0; fi
}

# ui_yesno TEXT DEFAULT(1|0): 0 = yes, 1 = no, anything else = canceled
ui_yesno() {
    local answer
    if [ -n "$UI_TOOL" ]; then
        box_size "$1" 0
        if [ "$2" = 0 ]; then BOX_FLAGS="$BOX_FLAGS --defaultno"; fi
        # shellcheck disable=SC2086
        ui_run $BOX_FLAGS --yesno "$1" "$BOX_H" "$BOX_W"
        return
    fi
    tty_print "" "$1"
    while :; do
        if [ "$2" = 1 ]; then answer=y; else answer=n; fi
        answer="$(tty_prompt "y/n" "$answer")" || return 255
        case "$answer" in
            [Yy]|[Yy][Ee][Ss]) return 0 ;;
            [Nn]|[Nn][Oo]) return 1 ;;
        esac
    done
}

ui_input() {
    if [ -n "$UI_TOOL" ]; then
        box_size "$1" 1
        ui_run --inputbox "$1" "$BOX_H" "$BOX_W" "$2"
    else
        tty_prompt "$1" "$2"
    fi
}

ui_message() {
    if [ -n "$UI_TOOL" ]; then
        box_size "$1" 0
        # shellcheck disable=SC2086
        ui_run $BOX_FLAGS --msgbox "$1" "$BOX_H" "$BOX_W" || true
    else
        tty_print "" "$1"
    fi
}

# DODO_LANG, or the choice of the user, or the language of the terminal (ssh usually passes it on)
select_language() {
    local preset=en
    case "${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" in ja*) preset=ja ;; zh*) preset=zh ;; esac
    if [ -z "$DODO_LANG" ] && [ "$USE_MENU" = 1 ]; then
        UI_DEFAULT="$preset"
        DODO_LANG="$(ui_menu "Select display language." en English ja Japanese zh Chinese)" || cancel
        UI_DEFAULT=""
    fi
    case "${DODO_LANG:-$preset}" in
        zh|ZH|cn|CN) DODO_LANG=zh ;;
        ja|JA|jp|JP) DODO_LANG=ja ;;
        *) DODO_LANG=en ;;
    esac
    if [ "$DODO_LANG" != en ] && [ -t 1 ] && ! terminal_shows_cjk; then
        warn "This terminal cannot show Japanese or Chinese text; using English."
        DODO_LANG=en
    fi
}

terminal_shows_cjk() {
    local name
    case "${TERM:-dumb}" in linux|vt*|dumb|unknown) return 1 ;; esac
    if [ -z "$UI_TOOL" ]; then return 0; fi
    # whiptail and dialog need a UTF-8 locale; without one the plain menu is used
    case "$(locale charmap 2>/dev/null)" in *UTF-8*|*utf8*) return 0 ;; esac
    for name in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
        if locale -a 2>/dev/null | grep -qx "$name"; then
            LANG="$name"
            LC_ALL="$name"
            export LANG LC_ALL
            return 0
        fi
    done
    UI_TOOL=""
}

cancel() {
    info "$(t "Canceled. Nothing was changed." "中止しました。変更はありません。" "已取消，未做任何修改。")"
    exit 1
}

# ------------------------------------------------------------------------------------------ system

detect_platform() {
    local name
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        OS_ID="$(. /etc/os-release; printf '%s' "${ID:-unknown}")"
        # shellcheck disable=SC1091
        OS_NAME="$(. /etc/os-release; printf '%s' "${PRETTY_NAME:-${NAME:-unknown}}")"
        # shellcheck disable=SC1091
        OS_VERSION_ID="$(. /etc/os-release; printf '%s' "${VERSION_ID:-}")"
    elif [ -r /etc/redhat-release ]; then
        OS_ID=rhel
        OS_NAME="$(head -n 1 /etc/redhat-release)"
        OS_VERSION_ID="$(sed -n '1s/[^0-9]*\([0-9]*\).*/\1/p' /etc/redhat-release)"
    fi

    if [ -r /etc/openwrt_release ] || [ "$OS_ID" = openwrt ] || [ -f /etc/config/dropbear ]; then
        PLATFORM=openwrt
        if have_cmd dropbear; then SSH_IMPL=dropbear; fi
    elif have_cmd pveversion || [ -d /etc/pve ]; then
        PLATFORM=proxmox
        OS_NAME="Proxmox VE $(pveversion 2>/dev/null | cut -d / -f 2), $OS_NAME"
    elif ! have_cmd sshd && have_cmd dropbear; then
        SSH_IMPL=dropbear
    fi
    SSHD="$(command -v sshd)" || SSHD=""
    if [ "$SSH_IMPL" = openssh ] && systemd_running; then
        for name in ssh.socket sshd.socket; do
            if systemctl is-active --quiet "$name"; then SSH_SOCKET="$name"; fi
        done
    fi

    for PKG_MANAGER in apt-get dnf yum zypper apk pacman opkg none; do
        if have_cmd "$PKG_MANAGER"; then break; fi
    done
}

# Installs packages. The messages of the package manager go to a file.
pkg_install() {
    info "$(t "Installing, please wait:" "インストールしています。お待ちください:" "正在安装，请稍候:") $*"
    quiet pkg_run "$@"
}

# No questions; existing configuration files stay as they are.
pkg_run() {
    case "$PKG_MANAGER" in
        apt-get)
            if [ -z "${APT_UPDATED:-}" ]; then
                apt-get update || echo "apt-get update reported errors."
                APT_UPDATED=1
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y -o DPkg::Lock::Timeout=120 \
                -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
            ;;
        dnf|yum) "$PKG_MANAGER" install -y "$@" ;;
        zypper) zypper --non-interactive install "$@" ;;
        apk) apk add "$@" ;;
        pacman) pacman -S --noconfirm --needed "$@" || pacman -Sy --noconfirm --needed "$@" ;;
        opkg) opkg update && opkg install "$@" ;;
        *) return 1 ;;
    esac
}

# "Debian GNU/Linux 13 (trixie), OpenSSH"
system_name() {
    if [ "$SSH_IMPL" = dropbear ]; then echo "$OS_NAME, Dropbear"; else echo "$OS_NAME, OpenSSH"; fi
}

systemd_running() {
    [ -d /run/systemd/system ] && have_cmd systemctl
}

valid_port() {
    case "$1" in ''|0*|*[!0-9]*|??????*) return 1 ;; esac
    [ "$1" -le 65535 ]
}

port_listening() {
    cat /proc/net/tcp /proc/net/tcp6 2>/dev/null |
        awk -v port="$(printf '%04X' "$1")" '
            $4 == "0A" && substr($2, length($2) - 3) == port { found = 1 }
            END { exit found ? 0 : 1 }'
}

wait_for_port() {
    local tries=0
    while [ "$tries" -lt 10 ]; do
        if port_listening "$1"; then return 0; fi
        sleep 1
        tries=$((tries + 1))
    done
    return 1
}

user_home() {
    { getent passwd "$1" 2>/dev/null || grep "^$1:" /etc/passwd; } | awk -F: 'NR == 1 { print $6 }'
}

# "client-ip client-port server-ip server-port" of the SSH session this script runs in.
# sudo drops the variable, so the parent processes are searched as well.
ssh_connection() {
    local pid=$$ value="${SSH_CONNECTION:-}"
    while [ -z "$value" ] && [ "${pid:-0}" -gt 1 ]; do
        value="$(cat "/proc/$pid/environ" 2>/dev/null | tr '\0' '\n' | sed -n 's/^SSH_CONNECTION=//p')"
        pid="$(awk '$1 == "PPid:" { print $2 }' "/proc/$pid/status" 2>/dev/null)" || pid=0
    done
    printf '%s\n' "$value"
}

login_command() {
    local server
    server="$(ssh_connection | awk '{ sub(/^::ffff:/, "", $3); print $3 }')"
    case "$server" in ""|127.*|::1) server=SERVER ;; esac
    printf 'ssh %s%s@%s\n' "$(if [ "$1" != 22 ]; then echo "-p $1 "; fi)" "$DODO_USER" "$server"
}

# --------------------------------------------------------------------------------- backup and undo

start_work() {
    umask 022
    WORK="$(mktemp -d)"
    trap leave EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 141' PIPE
    if [ ! -d /root ]; then BACKUP_ROOT=/var/backups/dodo-sshkey; fi
}

# Before the first change: no second run at the same time, and room for the backup
prepare_changes() {
    local directory free need=10240 other name last
    if ! (set -C; echo "$$" >"$LOCK") 2>/dev/null; then
        # Left over from a run that was killed? Then the process is gone, or another program has its number.
        other="$(cat "$LOCK" 2>/dev/null)" || other=""
        name="$({ tr '\0' '\n' <"/proc/${other:-none}/cmdline" | head -n 1; } 2>/dev/null)" || name=""
        case "${name##*/}" in
            sh|ash|bash|dash|busybox)
                die "$(t "Another run of this script is not finished yet (process $other)." "このスクリプトは別の画面で実行中です（プロセス $other）。" "本脚本的另一次运行尚未结束（进程 $other）。")" ;;
        esac
        { echo "$$" >"$LOCK"; } 2>/dev/null || true
    fi
    LOCKED=1

    if [ "$PLATFORM" = openwrt ]; then need=128; fi
    for directory in "$WORK" /etc "${BACKUP_ROOT%/*}"; do
        free="$(df -Pk "$directory" 2>/dev/null | awk 'NR == 2 { print $4 }')"
        case "$free" in ''|*[!0-9]*) continue ;; esac
        if [ "$free" -lt "$need" ]; then
            die "$(t "The disk is almost full: $free KB left for $directory. Nothing was changed." "ディスクの空き容量が不足しています: $directory の残り $free KB。変更はありません。" "磁盘空间不足：$directory 只剩 $free KB。未做任何修改。")"
        fi
    done
    # The names tell the order of the runs, also when the clock was set back or the time zone changed since the last one
    last="$(for directory in "$BACKUP_ROOT"/[12]*; do if [ -d "$directory" ]; then echo "${directory##*/}"; fi; done | LC_ALL=C sort | tail -n 1)"
    if [ "$(printf '%s\n' "$last" "$STAMP" | LC_ALL=C sort | tail -n 1)" = "$last" ]; then STAMP="${last}a"; fi
    BACKUP_DIR="$BACKUP_ROOT/$STAMP"
}

# Keeps the original of a file before its first change. Without a backup nothing is changed.
save_file() {
    if ! mkdir -p "$BACKUP_DIR" || ! chmod 700 "$BACKUP_DIR"; then
        die "$(t "Cannot write to $BACKUP_DIR" "$BACKUP_DIR に書き込めません" "无法写入 $BACKUP_DIR")"
    fi
    if [ -f "$BACKUP_DIR/changes" ] && grep -qxF -e "restore $1" -e "remove $1" "$BACKUP_DIR/changes"; then
        return 0
    fi
    case "$1" in
        /etc/fail2ban/*) if [ "$STATE_FAIL2BAN_RUNS" = 0 ]; then echo "stop fail2ban" >>"$BACKUP_DIR/changes"; fi ;;
    esac
    if [ -e "$1" ]; then
        mkdir -p "$BACKUP_DIR$(dirname "$1")"
        cp -p "$1" "$BACKUP_DIR$1" || die "$(t "Cannot back up $1" "$1 をバックアップできません" "无法备份 $1")"
        echo "restore $1" >>"$BACKUP_DIR/changes"
    else
        echo "remove $1" >>"$BACKUP_DIR/changes"
    fi
}

# Writes stdin to a file. Owner, mode and links stay as they are.
write_file() {
    save_file "$1"
    cat >"$1" || die "$(t "Cannot write $1 (disk full, or the file is write-protected)" "$1 に書き込めません（空き容量不足、または書き込み禁止）" "无法写入 $1（磁盘已满，或文件受写保护）")"
}

# Puts the files of this run back
undo_changes() {
    local action file failed=0
    if [ ! -f "$BACKUP_DIR/changes" ]; then return 0; fi
    warn "$(t "Restoring the previous settings." "以前の設定に戻しています。" "正在恢复原来的设置。")"
    while read -r action file; do
        case "$action" in
            restore)
                if ! cat "$BACKUP_DIR$file" >"$file"; then
                    failed=1
                    warn "$(t "Could not restore $file. The original is" "$file を元に戻せませんでした。元のファイル:" "无法恢复 $file，原文件:") $BACKUP_DIR$file"
                fi
                ;;
            remove) rm -f "$file" ;;
        esac
    done <"$BACKUP_DIR/changes"
    # shellcheck disable=SC2119
    if [ "$SSH_RUNNING" = 1 ] && ! restart_ssh >/dev/null 2>&1; then
        failed=1
        warn "$(t "The SSH service could not be restarted." "SSH サービスを再起動できませんでした。" "SSH 服务重启失败。")"
    fi
    if [ "$failed" = 0 ]; then
        mv "$BACKUP_DIR/changes" "$BACKUP_DIR/changes.undone"   # nothing left to undo later
        ok "$(t "The previous settings are in effect again." "以前の設定に戻りました。" "原来的设置已恢复。")"
    fi
}

leave() {
    local status=$?
    # The terminal, or a program the output goes to, may be gone: restoring must not depend on it.
    trap '' HUP INT TERM PIPE
    trap - EXIT
    set +e
    if [ "$UNDO" = 1 ]; then
        UNDO=0
        undo_changes
    fi
    if [ "$LOCKED" = 1 ]; then rm -f "$LOCK"; fi
    if [ -d "$BACKUP_DIR" ] && [ -s "$WORK/log" ]; then cp "$WORK/log" "$BACKUP_DIR/log"; fi
    if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
    exit "$status"
}

# --------------------------------------------------------------------------------- current settings

# Reads the settings in effect
read_state() {
    local index=0 value
    STATE_PORTS=""
    STATE_PASSWORDS=""
    STATE_FAIL2BAN=0
    STATE_FAIL2BAN_RUNS=0
    if [ "$SSH_IMPL" = dropbear ]; then
        if have_cmd uci && uci -q get dropbear.@dropbear[0] >/dev/null; then
            STATE_PORTS="$(uci -q get dropbear.@dropbear[0].Port || echo 22)"
            STATE_PASSWORDS=0
            while uci -q get "dropbear.@dropbear[$index]" >/dev/null; do
                value="$(uci -q get "dropbear.@dropbear[$index].PasswordAuth")" || value=on
                case "$value" in off|0|no|false|disabled) ;; *) STATE_PASSWORDS=1 ;; esac
                index=$((index + 1))
            done
        fi
    elif [ -n "$SSHD" ]; then
        STATE_PORTS="$(ssh_ports | tr '\n' ' ')"
        STATE_PORTS="${STATE_PORTS% }"
        if [ -n "$(sshd_effective passwordauthentication)" ]; then
            if password_login_on; then STATE_PASSWORDS=1; else STATE_PASSWORDS=0; fi
        fi
    fi
    if have_cmd fail2ban-client && fail2ban-client ping >/dev/null 2>&1; then
        STATE_FAIL2BAN_RUNS=1
        if fail2ban-client status sshd >/dev/null 2>&1; then STATE_FAIL2BAN=1; fi
    fi
}

# "name number-of-keys file" of every account with SSH keys
key_accounts() {
    local name file
    {
        if [ -n "$AUTH_FILE" ]; then echo "$DODO_USER $AUTH_FILE"; fi
        { getent passwd 2>/dev/null || cat /etc/passwd; } | awk -F: '$6 != "" { print $1, $6 "/.ssh/authorized_keys" }'
    } | awk '{ file = $0; sub(/^[^ ]* /, "", file); if (!seen[file]++) print }' | while read -r name file; do
        if [ -s "$file" ]; then echo "$name $(awk "$AWK_KEY"'key($0) != "" { n++ } END { print n + 0 }' "$file") $file"; fi
    done
}

# The accounts that still hold a key DODO no longer uses
retired_accounts() {
    local name count file
    key_accounts | while read -r name count file; do
        if grep -qF "$RETIRED_KEYS" "$file"; then echo "$name"; fi
    done | sort -u | tr '\n' ' ' | sed 's/ $//'
}

# unwatched_ports PORT...: the ports that the rules of fail2ban for SSH do not cover
unwatched_ports() {
    local action port covered=""
    if [ "$STATE_FAIL2BAN" != 1 ]; then return 0; fi
    for action in $(fail2ban-client get sshd actions 2>/dev/null | sed 1d | tr -d ,); do
        port="$(fail2ban-client get sshd action "$action" port 2>/dev/null)" || port=""
        covered="$covered,$port"
    done
    covered="$(printf '%s,' "$covered" | tr -d ' ' | sed 's/ssh/22/g')"
    case "$covered" in *[0-9]*) ;; *) return 0 ;; esac   # an action without ports blocks all of them
    for port in "$@"; do
        case "$covered" in *",$port,"*|*:*) ;; *) echo "$port" ;; esac
    done
}

# state_row good|bad|- LABEL VALUE
state_row() {
    case "$1" in
        good) printf '%s ' "${GREEN}[ ok ]${PLAIN}" ;;
        bad) printf '%s ' "${YELLOW}[warn]${PLAIN}" ;;
        *) printf '%s ' "[ -- ]" ;;
    esac
    row "$2" "$3"
}

# Shows the settings in effect and changes nothing. 0 = in order, 1 = something is marked [warn]
check_state() {
    local result=0 mark value total others count
    system_name
    echo
    mark=-
    if [ "$STATE_PORTS" = "$DODO_SSH_PORT" ]; then mark=good; fi
    state_row "$mark" "$(t "SSH port" "SSH ポート" "SSH 端口")" "${STATE_PORTS:-?}"

    case "$STATE_PASSWORDS" in 0) mark=good ;; 1) mark=bad; result=1 ;; *) mark=- ;; esac
    state_row "$mark" "$(t "Password login" "パスワード" "密码登录")" "$(on_off "$STATE_PASSWORDS")"
    if [ "$SSH_IMPL" = openssh ] && [ -n "$SSHD" ]; then
        value="$(password_sections)"
        if [ -n "$value" ]; then
            result=1
            state_row bad "" "$(t "allowed in:" "許可されている箇所:" "仍允许的部分:") $value"
        fi
        case "$(sshd_effective permitrootlogin)" in
            no) value="$(t "off" "無効" "关闭")" ;;
            yes) if [ "$STATE_PASSWORDS" = 0 ]; then value="$(t "keys only" "鍵のみ" "仅限 key")"; else value="$(t "with password" "パスワードで可能" "可用密码")"; fi ;;
            ?*) value="$(t "keys only" "鍵のみ" "仅限 key")" ;;
            *) value="?" ;;
        esac
        state_row - "$(t "Root login" "root ログイン" "root 登录")" "$value"
        case "$(sshd_effective allowtcpforwarding)" in no) value=0 ;; ?*) value=1 ;; *) value="" ;; esac
        state_row - "$(t "Tunnels" "トンネル" "隧道")" "$(on_off "$value")"
    fi

    if ! find_key_file; then
        result=1
        state_row bad "$(t "DODO keys" "DODO の鍵" "DODO key")" "$KEY_ERROR"
    elif fetch_keys; then
        total="$(count_dodo_keys "$WORK/dodo_keys")"
        count="$(count_dodo_keys "$AUTH_FILE")"
        mark=good
        if [ "$count" != "$total" ]; then mark=bad; result=1; fi
        state_row "$mark" "$(t "DODO keys" "DODO の鍵" "DODO key")" "$DODO_USER: $count / $total"
        # shellcheck disable=SC2086
        others="$(other_keys "$AUTH_FILE" $MORE_KEY_FILES $SHARED_KEY_FILES | sort -u)"
        if [ -n "$others" ]; then
            state_row - "$(t "Other keys" "他の鍵" "其他 key")" "$DODO_USER: $(printf '%s\n' "$others" | wc -l | tr -d ' ')"
            printf '%s\n' "$others" | head -n 5 | cut -c 1-48 | sed 's/^/                         /'
        fi
    else
        state_row - "$(t "DODO keys" "DODO の鍵" "DODO key")" "? ($KEY_ERROR)"
    fi
    value="$(retired_accounts)"
    if [ -n "$value" ]; then
        result=1
        state_row bad "$(t "Old DODO key" "旧 DODO の鍵" "旧 DODO key")" "$value"
    fi
    value="$(key_accounts | awk -v user="$DODO_USER" '$1 != user && $2 > 0 { print $1 " (" $2 ")" }' | head -n 5 | tr '\n' ' ')"
    if [ -n "$value" ]; then state_row - "$(t "Other accounts" "他のアカウント" "其他账号")" "$value"; fi

    if [ "$PLATFORM" != openwrt ]; then
        mark=-
        value="$(on_off "$STATE_FAIL2BAN")"
        # shellcheck disable=SC2086
        others="$(unwatched_ports $STATE_PORTS | tr '\n' ' ')"
        if [ -n "$others" ]; then
            mark=bad
            result=1
            value="$value$(t ", but not for port $others" "（対象外のポート: ${others% }）" "，但未覆盖端口 $others")"
        elif [ "$STATE_FAIL2BAN" = 1 ]; then
            mark=good
            count="$(fail2ban-client status sshd | sed -n 's/.*Currently banned:[^0-9]*//p')"
            value="$value$(t ", blocked addresses: $count" "、遮断中のアドレス: $count" "，当前封禁地址: $count")"
        fi
        state_row "$mark" fail2ban "$value"
        value="$(current_firewall | tr '\n' ' ')"
        state_row - "$(t "Firewall" "ファイアウォール" "防火墙")" "${value:-$(t "none" "なし" "无")}"
        for value in $STATE_PORTS; do
            if ! rule_lost "$value"; then continue; fi
            result=1
            state_row bad "" "$(t "the rule for TCP $value is lost at the next restart" "TCP $value のルールは次回の再起動で失われます" "TCP $value 的规则重启后会失效")"
        done
    fi
    return "$result"
}

# ------------------------------------------------------------------------------ settings of a backup

# The runs that changed settings, newest first
earlier_runs() {
    local directory
    for directory in "$BACKUP_ROOT"/[12]*; do
        if grep -qv ' /etc/apt/' "$directory/changes" 2>/dev/null; then echo "${directory##*/}"; fi
    done | LC_ALL=C sort -r
}

restore_menu() {
    local run
    set --
    for run in $(earlier_runs | head -n 8); do
        set -- "$@" "$run" "$(sed -n 's|.*/||p' "$BACKUP_ROOT/$run/changes" | sort -u | tr '\n' ' ' | cut -c 1-50)"
    done
    DODO_RESTORE="$(ui_menu "$(t "Go back to the settings before this run:" "この実行の前の設定に戻します:" "恢复到这次运行之前的设置:")" "$@")" || return 1
    ui_yesno "$(t "The settings from before $DODO_RESTORE will be restored,
including SSH keys, SSH port and password login.
Later runs are undone as well.

Continue?" "$DODO_RESTORE より前の設定に戻します。
SSH 鍵、SSH ポート、パスワードログインの設定も含みます。
それ以降の実行による変更も取り消します。

続行しますか？" "将恢复到 $DODO_RESTORE 之前的设置，
包括 SSH key、SSH 端口和密码登录。
之后各次运行的修改也会一并撤销。

是否继续？")" 1
}

# Undoes the run DODO_RESTORE and all later ones
restore_run() {
    local run action file ports="" port result=0 known=0 fail2ban=""
    if [ "$DODO_RESTORE" = latest ]; then DODO_RESTORE="$(earlier_runs | head -n 1)"; fi
    for run in $(earlier_runs); do
        if [ "$run" = "$DODO_RESTORE" ]; then known=1; fi
    done
    if [ "$known" = 0 ]; then
        die "$(t "There is no backup of this name in $BACKUP_ROOT." "$BACKUP_ROOT に指定のバックアップがありません。" "$BACKUP_ROOT 中没有这个备份。") ${DODO_RESTORE:-}"
    fi
    # sshd cannot tell its port while its configuration has an error; the session of the user can
    STATE_PORTS="${STATE_PORTS:-$(ssh_connection | awk '{ print $4 }')}"
    for port in $STATE_PORTS; do
        if port_listening "$port"; then SSH_RUNNING=1; fi
    done

    UNDO=1
    for run in $(earlier_runs); do
        if grep -q ' /etc/fail2ban/' "$BACKUP_ROOT/$run/changes"; then
            fail2ban=restart
            if grep -qx 'stop fail2ban' "$BACKUP_ROOT/$run/changes"; then fail2ban=stop; fi   # did not run before
        fi
        while read -r action file; do
            # Never the package sources: they may belong to an older release by now
            case "$file" in /etc/apt/*|fail2ban) continue ;; esac
            save_file "$file"
            if [ "$action" = remove ]; then
                rm -f "$file"
            else
                mkdir -p "$(dirname "$file")"
                if [ ! -e "$file" ]; then cp -p "$BACKUP_ROOT/$run$file" "$file" 2>/dev/null || true; fi   # owner and mode
                write_file "$file" <"$BACKUP_ROOT/$run$file"
            fi
        done <"$BACKUP_ROOT/$run/changes"
        if [ "$run" = "$DODO_RESTORE" ]; then break; fi
    done

    if [ "$SSH_IMPL" = openssh ] && [ -n "$SSHD" ] && ! sshd_test; then sshd_rejects; fi
    if [ "$SSH_RUNNING" = 1 ]; then
        if systemd_running; then systemctl daemon-reload; fi
        ports="$(read_state; echo "$STATE_PORTS")"
        for port in $ports; do
            case " $STATE_PORTS " in *" $port "*) continue ;; esac
            # Somebody may have closed this port in the firewall since then
            if firewall_blocks "${STATE_PORTS%% *}" "$port"; then open_firewall "${STATE_PORTS%% *}" "$port"; fi
        done
        if [ -n "$FIREWALL_NOTE" ] && [ "$CAN_PROMPT" = 0 ]; then
            die "$(t "The settings stay as they were." "設定は変更していません。" "设置保持原样。")"
        fi
        quiet restart_ssh || die "$(t "The SSH service could not be restarted." "SSH サービスを再起動できませんでした。" "SSH 服务重启失败。") $(last_message)"
        for port in $ports; do
            wait_for_port "$port" || die "$(t "SSH does not listen on port $port." "SSH がポート $port で待ち受けていません。" "SSH 没有监听端口 $port。")"
        done
        if [ "$CAN_PROMPT" = 1 ]; then
            confirm_login "${ports%% *}" "" || result=$?
            if [ "$result" != 0 ]; then die "$(t "The settings stay as they were." "設定は変更していません。" "设置保持原样。")"; fi
        fi
        if [ -n "$FIREWALL_NOTE" ]; then note "$FIREWALL_NOTE"; fi
    elif ssh_starts_at_boot && quiet restart_ssh; then   # undo is also the way out when SSH does not start any more
        SSH_RUNNING=1
        ports="$(read_state; echo "$STATE_PORTS")"
        wait_for_port "${ports%% *}" || SSH_RUNNING=0
    fi
    UNDO=0
    if [ "$SSH_RUNNING" = 0 ]; then note "$(t "The SSH service is not running. The settings apply when it starts." "SSH サービスは動作していません。設定は起動時に適用されます。" "SSH 服务未运行，设置将在启动时生效。")"; fi
    if have_cmd pve-firewall && grep -q ' /etc/pve/' "$BACKUP_DIR/changes"; then quiet pve-firewall restart || true; fi
    if have_cmd fail2ban-client; then
        # Somebody has added jails since then: they have to stay
        if [ "$fail2ban" = stop ] && other_jails; then fail2ban=restart; fi
        # shellcheck disable=SC2086
        case "$fail2ban" in
            "") if [ -n "$(unwatched_ports $ports)" ]; then move_jail "$ports"; fi ;;
            restart)
                quiet restart_fail2ban || true
                FAIL2BAN_RESULT="$(t "earlier settings" "以前の設定" "原来的设置")"
                ;;
            stop)
                quiet stop_fail2ban || true
                FAIL2BAN_RESULT="$(before_after "$(on_off "$STATE_FAIL2BAN")" "$(on_off 0)")"
                ;;
        esac
    fi
    ok "$(t "Settings restored: before $DODO_RESTORE" "設定を戻しました: $DODO_RESTORE より前" "已恢复到 $DODO_RESTORE 之前的设置")"
}

# ------------------------------------------------------------------------------------------- menus

current_firewall() {
    if have_cmd pve-firewall; then echo "pve-firewall: $(pve-firewall status 2>/dev/null | head -n 1)"; fi
    if have_cmd ufw; then echo "ufw: $(LC_ALL=C ufw status 2>/dev/null | head -n 1)"; fi
    if have_cmd firewall-cmd; then echo "firewalld: $(firewall-cmd --state 2>&1 | head -n 1)"; fi
    if have_cmd nft; then echo "nftables"; fi
    if have_cmd iptables; then echo "iptables"; fi
}

# Debian 11/12 without nftables: recommend the upgrade to Debian 13 first.
debian_without_nftables() {
    local firewall
    if [ "$OS_ID" != debian ] || have_cmd nft; then return 0; fi
    case "$OS_VERSION_ID" in 11|12) ;; *) return 0 ;; esac
    firewall="$(current_firewall)"
    ui_yesno "$(t "Debian $OS_VERSION_ID was detected, but nftables is not installed.

Current firewall:
${firewall:-none}

Recommended: go back and choose the Debian 13 upgrade first.
If you continue, the script installs nftables.

Continue with this profile?" "Debian $OS_VERSION_ID を検出しましたが、nftables がありません。

現在のファイアウォール:
${firewall:-なし}

先に Debian 13 への更新を行うことを推奨します。
続行する場合は、スクリプトが nftables をインストールします。

この設定を続行しますか？" "检测到 Debian $OS_VERSION_ID，但没有安装 nftables。

当前防火墙:
${firewall:-无}

建议先返回菜单，升级到 Debian 13。
如果继续，脚本会安装 nftables。

是否继续使用此配置？")" 0
}

confirm_pve_firewall() {
    ui_yesno "$(t "Only the Proxmox VE firewall will be configured.
SSH keys, SSH port and password login stay as they are.

Datacenter options: firewall on, ebtables on, log limit 1/second
  Input DROP, output ACCEPT, forward ACCEPT
Datacenter rules: allow TCP $DODO_SSH_PORT, Web, TCP 8006
  and the port SSH uses now
Node options: firewall on, SMURFS filter on, NDP on,
  TCP flags filter off, nftables preview off, no logging

No node-level rules are added.
The datacenter options apply to every node of the cluster.
Continue?" "Proxmox VE のファイアウォールのみを設定します。
SSH 鍵、SSH ポート、パスワードログインは変更しません。

データセンター設定: 有効、ebtables 有効、ログ制限 1/秒
  Input DROP、Output ACCEPT、Forward ACCEPT
データセンタールール: TCP $DODO_SSH_PORT、Web、TCP 8006 と
  現在の SSH ポートを許可
ノード設定: 有効、SMURFS フィルタ有効、NDP 有効、
  TCP flags フィルタ無効、nftables プレビュー無効、ログなし

ノードレベルのルールは追加しません。
データセンター設定はクラスタの全ノードに適用されます。
続行しますか？" "将只配置 Proxmox VE 防火墙。
SSH key、SSH 端口和密码登录保持不变。

数据中心选项: 启用、ebtables 启用、日志限速 1/秒
  Input DROP，Output ACCEPT，Forward ACCEPT
数据中心规则: 放行 TCP $DODO_SSH_PORT、Web、TCP 8006
  和 SSH 当前使用的端口
节点选项: 启用、SMURFS 过滤启用、NDP 启用、
  TCP flags 过滤关闭、nftables 预览关闭、不记录日志

不添加节点级别的规则。
数据中心选项对集群的所有节点生效。
是否继续？")" 0
}

# The release a Debian system is upgraded to. Debian does not support skipping one.
debian_target() {
    case "$OS_VERSION_ID" in
        11) echo "12 bookworm" ;;
        12) echo "13 trixie" ;;
        *) echo "13 current" ;;
    esac
}

check_debian_upgrade() {
    if [ "$PLATFORM" = proxmox ]; then
        t "Not available on Proxmox VE. Please use the upgrade path of Proxmox." \
            "Proxmox VE では利用できません。Proxmox の更新手順を使用してください。" \
            "Proxmox VE 不能使用此选项，请按 Proxmox 官方的升级步骤操作。"
    elif [ "$OS_ID" != debian ]; then
        t "Only available on Debian 11 and 12." "Debian 11 と 12 でのみ利用できます。" "此选项只适用于 Debian 11 和 12。"
    else
        case "$OS_VERSION_ID" in
            11|12|13) ;;
            *) t "Only available on Debian 11 and 12 (detected: ${OS_VERSION_ID:-unknown})." \
                "Debian 11 と 12 でのみ利用できます（検出: ${OS_VERSION_ID:-不明}）。" \
                "此选项只适用于 Debian 11 和 12（检测到: ${OS_VERSION_ID:-未知}）。" ;;
        esac
    fi
}

confirm_debian_upgrade() {
    local target source again=""
    target="$(debian_target)"
    if [ "$OS_VERSION_ID" = 11 ]; then
        again="
$(t "- For Debian 13, run this script again after the reboot." "- Debian 13 へは、再起動後にもう一度実行してください。" "- 要升到 Debian 13，请在重启后再运行一次本脚本。")"
    fi
    if [ "$OS_VERSION_ID" = 13 ]; then
        ui_yesno "$(t "This system already runs Debian 13.
Only the installed packages will be updated.

Continue?" "このシステムはすでに Debian 13 です。
インストール済みパッケージの更新のみを行います。

続行しますか？" "本系统已经是 Debian 13，只更新已安装的软件包。

是否继续？")" 1
        return
    fi
    DODO_DEBIAN13_MIRROR="$(ui_menu "$(t "Package source for the upgrade" "更新に使用するパッケージソース" "升级使用的软件源")" \
        global "deb.debian.org" cn "mirrors.aliyun.com")" || return 1
    source=deb.debian.org
    if [ "$DODO_DEBIAN13_MIRROR" = cn ]; then source=mirrors.aliyun.com; fi
    ui_yesno "$(t "Debian $OS_VERSION_ID will be upgraded to Debian ${target% *}.

- Package source: $source
- Third-party package sources are turned off.
- Your own configuration files are kept.
- The upgrade goes on if this connection drops.
- Reboot afterwards; have access to the console.$again

Start the upgrade?" "Debian $OS_VERSION_ID を Debian ${target% *} に更新します。

- パッケージソース: $source
- サードパーティのパッケージソースは無効になります。
- 変更済みの設定ファイルは維持されます。
- 接続が切れても更新は続行されます。
- 完了後に再起動が必要です。コンソールを使える状態にしてください。$again

更新を開始しますか？" "将把 Debian $OS_VERSION_ID 升级到 Debian ${target% *}。

- 软件源: $source
- 第三方软件源会被停用。
- 修改过的配置文件会保留。
- 连接中断时升级会继续进行。
- 完成后需要重启，请准备好控制台。$again

是否开始升级？")" 0
}

custom_menu() {
    local list answer
    list="$(ui_checklist "$(t "Select what to do." "実行する項目を選択してください。" "请选择要执行的项目。")" \
        "$(t "keys" "鍵の導入" "导入key")" "$(t "import the DODO SSH keys" "DODO の SSH 鍵を導入" "导入 DODO 的 SSH key")" on \
        "$(t "no-passwords" "パスワード無効" "关闭密码登录")" "$(t "log in with keys only" "鍵によるログインのみ許可" "只允许用 key 登录")" on \
        "$(t "port" "ポート変更" "修改端口")" "$(t "use another SSH port" "SSH のポートを変更" "更换 SSH 端口")" on \
        "fail2ban" "$(t "block addresses after failed logins" "ログインに失敗したアドレスを遮断" "封禁多次登录失败的地址")" on \
        "$(t "no-tunnels" "トンネル無効" "关闭隧道")" "$(t "no SSH tunnels, no port forwarding" "SSH トンネルとポート転送を禁止" "禁止 SSH 隧道和端口转发")" on \
        "$(t "abuse-mails" "abuseメール" "abuse邮件")" "$(t "report blocked addresses to their network" "遮断したアドレスの管理者に通知" "向被封禁地址的网络管理员举报")" off)" || return 1
    DODO_INSTALL_KEYS="$(chosen "$list" 1)"
    DODO_DISABLE_PASSWORD_LOGIN="$(chosen "$list" 2)"
    DODO_CHANGE_SSH_PORT="$(chosen "$list" 3)"
    DODO_ENABLE_FAIL2BAN="$(chosen "$list" 4)"
    DODO_DISABLE_TCP_FORWARDING="$(chosen "$list" 5)"
    DODO_ENABLE_ABUSE_REPORTS="$(chosen "$list" 6)"
    if [ "$DODO_ENABLE_FAIL2BAN" = 0 ]; then DODO_ENABLE_ABUSE_REPORTS=0; fi
    DODO_SPAMHAUS_REPORT_TO=""

    while [ "$DODO_INSTALL_KEYS" = 1 ]; do
        DODO_USER="$(ui_input "$(t "User who gets the SSH keys" "SSH 鍵を登録するユーザー" "导入 SSH key 的用户")" "$DODO_USER")" || return 1
        if [ -n "$(user_home "$DODO_USER")" ]; then break; fi
        ui_message "$(t "The user $DODO_USER does not exist." "ユーザー $DODO_USER は存在しません。" "用户 $DODO_USER 不存在。")"
        DODO_USER=root
    done
    while [ "$DODO_CHANGE_SSH_PORT" = 1 ]; do
        answer="$(ui_input "$(t "New SSH port" "新しい SSH ポート" "新的 SSH 端口")" "$DODO_SSH_PORT")" || return 1
        if valid_port "$answer"; then DODO_SSH_PORT="$answer"; break; fi
        ui_message "$(t "Please enter a number from 1 to 65535." "1 から 65535 の番号を入力してください。" "请输入 1 到 65535 的数字。")"
    done
    if [ "$DODO_ENABLE_ABUSE_REPORTS" = 1 ]; then
        DODO_SPAMHAUS_REPORT_TO="$(ui_input "$(t "One more address for the abuse mails, such as Spamhaus (optional)" "abuse メールの追加送信先（Spamhaus など、空欄可）" "abuse 邮件的额外收件地址，例如 Spamhaus（可留空）")" "")" || return 1
    fi
}

# What the chosen settings change, one line each
summary() {
    local passwords="$STATE_PASSWORDS" ports="$STATE_PORTS"
    if [ "$DODO_INSTALL_KEYS" = 1 ]; then
        row "$(t "SSH keys" "SSH 鍵" "SSH key")" "$(t "import for $DODO_USER" "$DODO_USER に導入" "导入到 $DODO_USER")"
    fi
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ] && [ "$DODO_KEEP_OLD_SSH_PORT" = 1 ]; then
        ports="$STATE_PORTS + $DODO_SSH_PORT"
    elif [ "$DODO_CHANGE_SSH_PORT" = 1 ]; then
        ports="$DODO_SSH_PORT"
    fi
    row "$(t "SSH port" "SSH ポート" "SSH 端口")" "$(before_after "$STATE_PORTS" "$ports")"
    if [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ]; then passwords=0; fi
    row "$(t "Password login" "パスワード" "密码登录")" "$(before_after "$(on_off "$STATE_PASSWORDS")" "$(on_off "$passwords")")"
    if [ "$DODO_DISABLE_TCP_FORWARDING" = 1 ]; then
        row "$(t "Tunnels" "トンネル" "隧道")" "$(on_off 0)"
    fi
    if [ "$DODO_ENABLE_FAIL2BAN" = 1 ]; then row fail2ban "$(before_after "$(on_off "$STATE_FAIL2BAN")" "$(on_off 1)")"; fi
    if [ "$DODO_ENABLE_ABUSE_REPORTS" = 1 ]; then
        row "$(t "Abuse mails" "abuse メール" "abuse 邮件")" "$(on_off 1) $DODO_SPAMHAUS_REPORT_TO"
    fi
}

confirm_summary() {
    ui_yesno "$(t "These settings will be applied:" "以下の設定を適用します:" "将应用以下设置:")

$(summary)

$(t "Keep this session open until a new login has worked.
Continue?" "新しいログインを確認するまで、このセッションを閉じないでください。
続行しますか？" "在新的登录成功之前，请不要关闭当前会话。
是否继续？")" 1
}

# profile KEYS PASSWORD_OFF PORT FAIL2BAN TUNNELS_OFF PVE_FIREWALL UPGRADE
profile() {
    DODO_INSTALL_KEYS="$1"
    DODO_DISABLE_PASSWORD_LOGIN="$2"
    DODO_CHANGE_SSH_PORT="$3"
    DODO_ENABLE_FAIL2BAN="$4"
    DODO_DISABLE_TCP_FORWARDING="$5"
    DODO_CONFIGURE_PVE_FIREWALL="$6"
    DODO_UPGRADE_DEBIAN13="$7"
    DODO_ENABLE_ABUSE_REPORTS=0
}

state_line() {
    printf '%s: %s | %s: %s | fail2ban: %s\n' "$(t "SSH port" "SSH ポート" "SSH 端口")" "${STATE_PORTS:-?}" \
        "$(t "password login" "パスワードログイン" "密码登录")" "$(on_off "$STATE_PASSWORDS")" "$(on_off "$STATE_FAIL2BAN")"
}

main_menu() {
    local recommended keys custom check restore pve debian stop answer
    while :; do
        recommended="$(t "recommended" "推奨設定" "推荐配置")"
        keys="$(t "key-and-port" "鍵とポート" "Key和端口")"
        custom="$(t "custom-setup" "カスタム設定" "自定义设置")"
        check="$(t "check" "状態の確認" "检查状态")"
        restore="$(t "restore" "設定を戻す" "恢复设置")"
        pve="$(t "import-pve-fw" "PVE-FW導入" "导入PVE防火墙")"
        debian="$(t "debian-upgrade" "Debian更新" "升级Debian")"
        stop="$(t "cancel" "中止" "取消")"
        # Only what makes sense on this server
        set -- \
            "$recommended" "$(t "keys, port $DODO_SSH_PORT, no passwords, fail2ban, no tunnels" "鍵、ポート$DODO_SSH_PORT、パスワード無効、fail2ban、トンネル無効" "key、端口 $DODO_SSH_PORT、关闭密码、fail2ban、关闭隧道")" \
            "$keys" "$(t "keys, port $DODO_SSH_PORT, no passwords" "鍵、ポート$DODO_SSH_PORT、パスワード無効" "key、端口 $DODO_SSH_PORT、关闭密码")" \
            "$custom" "$(t "choose every option yourself" "各項目を個別に選択" "逐项选择")" \
            "$check" "$(t "show the current settings, change nothing" "現在の設定を表示（変更なし）" "查看当前设置，不做修改")"
        if [ -n "$(earlier_runs)" ]; then
            set -- "$@" "$restore" "$(t "undo an earlier run of this script" "以前の実行による変更を取り消す" "撤销本脚本以前的修改")"
        fi
        if [ "$PLATFORM" = proxmox ]; then
            set -- "$@" "$pve" "$(t "Proxmox VE firewall rules and options" "Proxmox VE ファイアウォールのルールと設定" "Proxmox VE 防火墙规则和选项")"
        elif [ "$OS_ID" = debian ] && [ "$OS_VERSION_ID" != 13 ] && [ -z "$(check_debian_upgrade)" ]; then
            answer="$(debian_target)"
            set -- "$@" "$debian" "$(t "upgrade to Debian ${answer% *}" "Debian ${answer% *} に更新" "升级到 Debian ${answer% *}")"
        fi
        set -- "$@" "$stop" "$(t "exit without changes" "変更せずに終了" "不做修改并退出")"

        answer="$(ui_menu "$(system_name)
$(state_line)

$(t "Select what to do." "実行する項目を選択してください。" "请选择要执行的操作。")" "$@")" || {
            # Esc and Back go to the language menu
            DODO_LANG=""
            select_language
            continue
        }
        case "$answer" in
            "$recommended")
                debian_without_nftables || continue
                profile 1 1 1 1 1 0 0
                confirm_summary && return 0
                ;;
            "$keys")
                profile 1 1 1 0 0 0 0
                confirm_summary && return 0
                ;;
            "$custom")
                profile 1 1 1 1 1 0 0
                if ! custom_menu; then continue; fi
                if [ "$DODO_INSTALL_KEYS$DODO_DISABLE_PASSWORD_LOGIN$DODO_CHANGE_SSH_PORT$DODO_DISABLE_TCP_FORWARDING$DODO_ENABLE_FAIL2BAN" = 00000 ]; then continue; fi
                confirm_summary && return 0
                ;;
            "$check")
                ui_message "$(GREEN="" YELLOW="" PLAIN=""; check_state || true)"
                if [ -z "$UI_TOOL" ]; then tty_prompt "$(t "Enter to continue" "Enter で続行" "按 Enter 继续")" "" >/dev/null || cancel; fi
                ;;
            "$restore")
                profile 0 0 0 0 0 0 0
                restore_menu && return 0
                DODO_RESTORE=""
                ;;
            "$pve")
                profile 0 0 0 0 0 1 0
                confirm_pve_firewall && return 0
                ;;
            "$debian")
                profile 0 0 0 0 0 0 1
                confirm_debian_upgrade && return 0
                ;;
            *) cancel ;;
        esac
    done
}

invalid_value() {
    die "$(t "Invalid value:" "無効な値:" "无效的值:") $1=$2"
}

# "true" or "yes" must not count as 0 without a word
check_switches() {
    local name value
    for name in NONINTERACTIVE CHECK INSTALL_KEYS KEEP_OTHER_KEYS DISABLE_PASSWORD_LOGIN CHANGE_SSH_PORT KEEP_OLD_SSH_PORT \
        DISABLE_TCP_FORWARDING LOGIN_TEST ENABLE_FAIL2BAN ENABLE_ABUSE_REPORTS CONFIGURE_PVE_FIREWALL UPGRADE_DEBIAN13; do
        eval "value=\"\$DODO_$name\""
        case "$value" in 0|1) ;; *) invalid_value "DODO_$name" "$value (0 / 1)" ;; esac
    done
}

check_options() {
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ] || [ "$DODO_CONFIGURE_PVE_FIREWALL" = 1 ]; then
        valid_port "$DODO_SSH_PORT" || invalid_value DODO_SSH_PORT "$DODO_SSH_PORT"
    fi
    case "$DODO_DEBIAN13_MIRROR" in global|cn) ;; *) invalid_value DODO_DEBIAN13_MIRROR "$DODO_DEBIAN13_MIRROR" ;; esac
    # Whoever can change this list on its way gets root on the server: no plain http
    case "$DODO_KEY_URL" in https://?*|file:///?*) ;; *) invalid_value DODO_KEY_URL "$DODO_KEY_URL (https:// / file:///)" ;; esac
    case "$DODO_SPAMHAUS_REPORT_TO" in
        '') ;;
        *[!A-Za-z0-9._%+@-]*|*@*@*|@*|*@) invalid_value DODO_SPAMHAUS_REPORT_TO "$DODO_SPAMHAUS_REPORT_TO" ;;
        *@*) ;;
        *) invalid_value DODO_SPAMHAUS_REPORT_TO "$DODO_SPAMHAUS_REPORT_TO" ;;
    esac
}

# -------------------------------------------------------------------------------------------- keys

# awk function: the key itself (AAAA...) of an authorized_keys line, also after options such as from="..."
AWK_KEY='
    function key(line) {
        if (line ~ /^[ \t]*#/ || !match(line, /(ssh|ecdsa|sk)-[a-z0-9-]+(@openssh[.]com)?[ \t]+AAAA[A-Za-z0-9+\/]+=*/))
            return ""
        line = substr(line, RSTART, RLENGTH)
        sub(/^.*[ \t]/, "", line)
        return line
    }'

# Puts the list of keys into $WORK/dodo_keys. Fails with the reason in KEY_ERROR.
fetch_keys() {
    local bad list="$WORK/dodo_keys"
    if [ -s "$list" ]; then return 0; fi
    KEY_ERROR="$(t "could not read $DODO_KEY_URL" "$DODO_KEY_URL を取得できません" "无法读取 $DODO_KEY_URL")"
    case "$DODO_KEY_URL" in
        file://*) cat "${DODO_KEY_URL#file://}" >"$WORK/download" 2>/dev/null || return 1 ;;   # a server without access to GitHub
        *)
            if have_cmd curl; then
                set -- curl -fsSL --connect-timeout 15 --retry 3 -o "$WORK/download" "$DODO_KEY_URL"
                # Nor may a redirect lead to plain http. Versions before 7.20 do not know the option.
                if curl --proto-redir =https --version >/dev/null 2>&1; then set -- "$@" --proto-redir =https; fi
            elif have_cmd wget; then
                set -- wget -O "$WORK/download" "$DODO_KEY_URL"
            else
                KEY_ERROR="$(t "neither curl nor wget is available" "curl も wget もありません" "没有 curl 和 wget")"
                return 1
            fi
            if ! quiet "$@"; then
                KEY_ERROR="$KEY_ERROR ($(last_message))"
                return 1
            fi
            ;;
    esac
    tr -d '\r' <"$WORK/download" | sed -n '/^[ \t]*$/!p' | grep -v '^[[:space:]]*#' >"$WORK/list" || true
    # Every line has to be a complete key: an error page or half a file must never replace the keys of a server.
    bad="$(awk "$AWK_KEY"'
        length(key($0)) < 60 { print NR; exit }' "$WORK/list")"
    if [ ! -s "$WORK/list" ] || [ -n "$bad" ]; then
        KEY_ERROR="$(t "the list of keys is not valid" "鍵の一覧が正しくありません" "key 列表无效")${bad:+ ($(t "line" "行" "行") $bad)}"
        return 1
    fi
    mv "$WORK/list" "$list"
}

download_keys() {
    case "$DODO_KEY_URL" in
        file://*) ;;
        *) if ! have_cmd curl && ! have_cmd wget; then pkg_install curl ca-certificates || true; fi ;;
    esac
    fetch_keys || die "$KEY_ERROR. $(t "Nothing was changed." "変更はありません。" "未做任何修改。")"
}

# other_keys FILE...: "type ...end-of-key comment" of every key that is not from DODO
other_keys() {
    local file
    for file in "$@"; do
        if [ ! -s "$file" ]; then continue; fi
        awk -v retired="$RETIRED_KEYS" "$AWK_KEY"'
            { k = key($0) }
            NR == FNR { dodo[k] = 1; next }
            k == "" || (k in dodo) || index(k, retired) == 1 || /dodo-sshkey-login-test$/ { next }
            {
                type = $0; sub(/[ \t]+AAAA.*$/, "", type); sub(/^.*[ \t]/, "", type)
                comment = $0; sub(/^.*AAAA[A-Za-z0-9+\/=]*[ \t]*/, "", comment)
                print type " ..." substr(k, length(k) - 11) " " comment
            }' "$WORK/dodo_keys" "$file"
    done | tr -d '\001-\010\013-\037\177'   # a comment must not control the terminal
}

# kept_lines FILE: FILE without the keys of DODO, old and new
kept_lines() {
    awk -v retired="$RETIRED_KEYS" "$AWK_KEY"'
        NR == FNR { dodo[key($0)] = 1; next }
        /^# (BEGIN|END) DODO-SSHKEY keys/ || /dodo-sshkey-login-test$/ { next }
        { k = key($0) }
        k != "" && ((k in dodo) || index(k, retired) == 1) { next }
        { print }' "$WORK/dodo_keys" "$1"
}

# new_key_file FILE KEEP: the new content of FILE
new_key_file() {
    if [ "$2" = 1 ] && [ -s "$1" ]; then kept_lines "$1"; fi
    if [ "$PLATFORM" = openwrt ]; then   # LuCI shows comment lines as unknown keys
        cat "$WORK/dodo_keys"
    else
        echo "# BEGIN DODO-SSHKEY keys"
        cat "$WORK/dodo_keys"
        echo "# END DODO-SSHKEY keys"
    fi
}

# Finds the files the SSH server reads the keys of DODO_USER from. The first one gets the DODO keys.
# Fails with the reason in KEY_ERROR.
find_key_file() {
    local home name shared other
    AUTH_FILE=""
    MORE_KEY_FILES=""
    SHARED_KEY_FILES=""
    if [ "$PLATFORM" = openwrt ] && [ "$SSH_IMPL" = dropbear ] && [ "$DODO_USER" = root ]; then
        AUTH_FILE=/etc/dropbear/authorized_keys
        return 0
    fi
    home="$(user_home "$DODO_USER")"
    if [ -z "$home" ] || [ ! -d "$home" ]; then
        KEY_ERROR="$(t "The user $DODO_USER does not exist or has no home directory." "ユーザー $DODO_USER が存在しないか、ホームディレクトリがありません。" "用户 $DODO_USER 不存在，或没有主目录。")"
        return 1
    fi
    if [ "$SSH_IMPL" = openssh ] && [ -n "$SSHD" ]; then
        for name in $(sshd_effective authorizedkeysfile); do
            shared=0
            case "$name" in
                none) continue ;;
                *%[huU]*|[!/]*) ;;
                *) shared=1 ;;   # such as /etc/ssh/authorized_keys
            esac
            name="$(printf '%s\n' "$name" | sed "s|%h|$home|g; s|%u|$DODO_USER|g; s|%U|$(id -u "$DODO_USER")|g; s|%%|%|g")"
            case "$name" in /*) ;; *) name="$home/$name" ;; esac
            for other in $AUTH_FILE $MORE_KEY_FILES; do   # one file can have two names
                if [ "$name" = "$other" ] || [ "$name" -ef "$other" ]; then continue 2; fi
            done
            if [ "$shared" = 1 ]; then
                SHARED_KEY_FILES="$SHARED_KEY_FILES $name"
            elif [ -z "$AUTH_FILE" ]; then
                AUTH_FILE="$name"
            else
                MORE_KEY_FILES="$MORE_KEY_FILES $name"
            fi
        done
    fi
    if [ -z "$AUTH_FILE" ]; then AUTH_FILE="$(echo "$SHARED_KEY_FILES" | awk '{ print $1 }')"; fi
    AUTH_FILE="${AUTH_FILE:-$home/.ssh/authorized_keys}"
    if [ -L "$AUTH_FILE" ] && [ ! -e "$AUTH_FILE" ]; then
        KEY_ERROR="$(t "$AUTH_FILE is a link to a file that does not exist." "$AUTH_FILE のリンク先のファイルが存在しません。" "$AUTH_FILE 是链接，但目标文件不存在。")"
        return 1
    fi
}

# The usual place is private to the user. Another one, such as /etc/ssh/keys, may be shared: leave its mode alone.
key_file_private() {
    case "${AUTH_FILE%/*}" in "$(user_home "$DODO_USER")"/*|/etc/dropbear) return 0 ;; esac
    return 1
}

# Creates the key file and its directory if they are missing
make_key_file() {
    local directory="${AUTH_FILE%/*}" owner
    owner="$(id -u "$DODO_USER"):$(id -g "$DODO_USER")"
    if [ ! -d "$directory" ]; then
        mkdir -p "$directory"
        if key_file_private; then chown "$owner" "$directory"; chmod 700 "$directory"; fi
    fi
    if [ ! -e "$AUTH_FILE" ]; then
        save_file "$AUTH_FILE"
        : >"$AUTH_FILE"
        if key_file_private; then chown "$owner" "$AUTH_FILE"; chmod 600 "$AUTH_FILE"; fi
    fi
    if have_cmd restorecon; then restorecon "$directory" "$AUTH_FILE" 2>/dev/null || true; fi
}

# How many of the DODO keys are in the file?
count_dodo_keys() {
    if [ ! -s "$1" ]; then echo 0; return 0; fi
    awk "$AWK_KEY"'
        { k = key($0) }
        NR == FNR { dodo[k] = 1; next }
        (k in dodo) && !seen[k]++ { found++ }
        END { print found + 0 }' "$WORK/dodo_keys" "$1"
}

# Is there a key that opens a shell? Cloud images put keys with a fixed command into the file of root.
has_usable_key() {
    cat "$@" 2>/dev/null | awk "$AWK_KEY"'
        { k = key($0) }
        k != "" && substr($0, 1, index($0, k)) !~ /command=/ { found = 1 }
        END { exit found ? 0 : 1 }'
}

# Replaces the keys in AUTH_FILE, or adds to them
install_keys() {
    local file="$AUTH_FILE" directory="${AUTH_FILE%/*}" keep="$DODO_KEEP_OTHER_KEYS"
    local more="" name others count result=0
    for name in $MORE_KEY_FILES; do
        if [ -s "$name" ]; then more="$more $name"; fi
    done

    # On Proxmox VE the file belongs to the whole cluster and holds the keys of the nodes.
    if [ "$PLATFORM" = proxmox ] || [ -L "$file" ]; then keep=1; fi
    case "$SHARED_KEY_FILES " in *" $file "*) keep=1 ;; esac   # keys of other accounts
    # shellcheck disable=SC2086
    others="$(other_keys "$file" $more)"
    count="$(printf '%s' "$others" | awk 'END { print NR }')"
    if [ "$count" != 0 ] && [ "$keep" != 1 ] && [ "$CAN_PROMPT" = 1 ]; then
        ui_yesno "$(t "$DODO_USER also has other SSH keys ($count):

$(printf '%s\n' "$others" | cut -c 1-66 | head -n 8)

Remove them? A backup is kept." "$DODO_USER には他の SSH 鍵が $count 個あります:

$(printf '%s\n' "$others" | cut -c 1-66 | head -n 8)

削除しますか？バックアップは残ります。" "$DODO_USER 还有 $count 个其他 SSH key:

$(printf '%s\n' "$others" | cut -c 1-66 | head -n 8)

是否删除？会保留备份。")" 1 || result=$?
        case "$result" in
            0) ;;
            1) keep=1 ;;
            *) cancel ;;
        esac
    fi

    UNDO=1
    make_key_file
    if key_file_private; then
        chmod 700 "$directory"
        if [ ! -L "$file" ]; then chmod 600 "$file"; fi
    fi
    new_key_file "$file" "$keep" >"$WORK/authorized_keys"
    write_file "$file" <"$WORK/authorized_keys"
    for name in $more; do
        if [ "$keep" = 1 ]; then kept_lines "$name"; fi >"$WORK/authorized_keys"
        write_file "$name" <"$WORK/authorized_keys"
    done
    KEY_RESULT="$(count_dodo_keys "$WORK/dodo_keys")"
    if [ "$(count_dodo_keys "$file")" != "$KEY_RESULT" ]; then
        die "$(t "The DODO keys did not arrive in $file." "$file に DODO の鍵を書き込めませんでした。" "DODO key 未能写入 $file。")"
    fi
    KEY_RESULT="$(t "$KEY_RESULT DODO keys for $DODO_USER" "$DODO_USER に DODO の鍵 $KEY_RESULT 個" "$DODO_USER 现有 DODO key $KEY_RESULT 个")"
    if [ "$count" != 0 ] && [ "$keep" = 1 ]; then
        KEY_RESULT="$KEY_RESULT$(t ", other keys kept: $count" "、他の鍵 $count 個は維持" "，保留其他 key $count 个")"
    elif [ "$count" != 0 ]; then
        KEY_RESULT="$KEY_RESULT$(t ", other keys removed: $count" "、他の鍵 $count 個を削除" "，已删除其他 key $count 个")"
    fi
    ok "$KEY_RESULT"
    for name in $SHARED_KEY_FILES; do
        if [ "$name" != "$file" ] && [ -n "$(other_keys "$name")" ]; then
            note "$(t "The keys in $name open every account. They were not changed." "$name の鍵はすべてのアカウントで有効です。変更していません。" "$name 中的 key 对所有账号有效，未做修改。")"
        fi
    done
    others="$(retired_accounts)"
    if [ -n "$others" ]; then
        note "$(t "The old DODO key is still in use for: $others. Run the script with DODO_USER set to that user to replace it." "次のアカウントには旧 DODO の鍵が残っています: $others。DODO_USER にそのユーザーを指定して実行すると更新できます。" "以下账号仍保留旧的 DODO key: $others。用 DODO_USER 指定该用户再运行一次即可更新。")"
    fi
}

# The programs of the login test. Some systems have them in a package of its own.
login_test_programs() {
    if [ "$SSH_IMPL" = dropbear ]; then
        have_cmd dbclient && have_cmd dropbearkey
    else
        have_cmd ssh && have_cmd ssh-keygen
    fi
}

# Logs in to this server with a temporary RSA 2048 key.
# login_test PORT: 0 = works, 1 = failed, 2 = cannot be tested here
login_test() {
    local key="$WORK/login-test" directory="${AUTH_FILE%/*}" public address code missing="" result=1
    if [ "$DODO_LOGIN_TEST" != 1 ] || [ "$SSH_RUNNING" != 1 ] || ! login_test_programs; then return 2; fi
    if [ "$SSH_IMPL" = dropbear ]; then
        dropbearkey -t rsa -s 2048 -f "$key" >/dev/null 2>&1 || return 2
        public="$(dropbearkey -y -f "$key" 2>/dev/null | awk '$1 == "ssh-rsa" { print $1 " " $2; exit }')"
    else
        ssh-keygen -q -t rsa -b 2048 -N '' -f "$key" >/dev/null 2>&1 || return 2
        public="$(awk '{ print $1 " " $2; exit }' "$key.pub")"
    fi

    if [ ! -d "$directory" ]; then missing="directory"; elif [ ! -e "$AUTH_FILE" ]; then missing="file"; fi
    cp "$BACKUP_DIR/changes" "$WORK/changes"
    save_file "$AUTH_FILE"
    make_key_file
    cp "$AUTH_FILE" "$WORK/keys-before-test"
    printf '\ncommand="true",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding %s dodo-sshkey-login-test\n' "$public" >>"$AUTH_FILE"
    for address in $(login_addresses "$1"); do
        code=0
        if [ "$SSH_IMPL" = dropbear ]; then
            HOME="$WORK" DROPBEAR_PASSWORD=none dbclient -y -y -i "$key" -p "$1" "$DODO_USER@$address" true >/dev/null 2>"$WORK/login.err" || code=$?
        else
            ssh -n -F /dev/null -i "$key" -p "$1" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=10 \
                -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                "$DODO_USER@$address" true >/dev/null 2>"$WORK/login.err" || code=$?
            # 255 = no connection or no login; anything else comes from the shell of the user
            if [ "$code" != 255 ]; then code=0; fi
        fi
        if [ "$code" = 0 ]; then result=0; break; fi
    done
    if [ -z "$missing" ]; then cat "$WORK/keys-before-test" >"$AUTH_FILE"; else rm -f "$AUTH_FILE"; fi
    if [ "$missing" = directory ]; then rmdir "$directory"; fi
    cat "$WORK/changes" >"$BACKUP_DIR/changes"   # the file is as it was: a later undo leaves it alone
    return "$result"
}

# The addresses SSH listens on, as seen from the server itself
login_addresses() {
    if [ "$SSH_IMPL" = openssh ]; then
        sshd_effective listenaddress | awk -v port="$1" '
            {
                address = $1
                if (!sub(":" port "$", "", address)) next
                gsub(/[][]/, "", address)
                if (address == "0.0.0.0") address = "127.0.0.1"
                if (address == "::") address = "::1"
                print address
            }'
    fi
    echo 127.0.0.1
}

# ---------------------------------------------------------------------------------------- firewall

# Will the firewall of this server let logins in on the new port? SSH works on the old one, so the question is
# whether both ports meet the same rules. iptables_rules and nft_rules print the rules in one format, separated by tabs:
#   start CHAIN POLICY                           the chain new connections come through, and what happens at its end
#   rule  CHAIN NOT PORTS CONDITIONS VERDICT     NOT=1: all ports but these; PORTS empty: all, "?": in the conditions
AWK_RULES='
    function words(text) {
        gsub(/[ \t]+/, " ", text); sub(/^ /, "", text); sub(/ $/, "", text)
        return text
    }
    # Is the port in a list such as "22,80,1000-2000"?
    function covers(list, port,    part, limit, i, n) {
        n = split(list, part, ",")
        for (i = 1; i <= n; i++) {
            if (split(part[i], limit, "-") < 2) limit[2] = limit[1]
            if (port + 0 >= limit[1] + 0 && port + 0 <= limit[2] + 0) return 1
        }
        return 0
    }'

# iptables_rules NAME: reads the output of "iptables -S" or a file for iptables-restore
iptables_rules() {
    awk -v name="$1" "$AWK_RULES"'
        BEGIN { OFS = "\t" }
        /^\*/ { other = ($1 != "*filter") }
        other { next }
        /^(-P |:)INPUT / { print "start", name " INPUT", ($(NF) ~ /^\[/ ? $2 : $3) }
        !/^-A / { next }
        {
            text = $0 " "; verdict = ""; not = 0; ports = ""
            sub(/^-A [^ ]+/, "", text)
            gsub(/ --comment ("[^"]*"|[^ ]+)/, "", text)
            if (match(text, / -[jg] [^ ]+/)) {
                verdict = substr(text, RSTART + 4, RLENGTH - 4)
                text = substr(text, 1, RSTART - 1) " "
            }
            if (verdict == "" || verdict ~ /^(f2b-|fail2ban-|(LOG|NFLOG|ULOG|MARK|CONNMARK)$)/) next
            if (text ~ / -p / && (text ~ / ! -p / || text !~ / -p (tcp|6|all) /)) next
            if (match(text, /(! )?--(dports?|ports) [0-9:,]+ /)) {
                ports = substr(text, RSTART, RLENGTH)
                text = substr(text, 1, RSTART - 1) substr(text, RSTART + RLENGTH)
                not = (ports ~ /^!/)
                sub(/^.*--[a-z]+ /, "", ports); gsub(/:/, "-", ports)
            }
            if (ports == "" && text ~ / --match-set [^ ]+ ([a-z,]*,)?dst /) ports = "?"
            gsub(/ -m (state --state|conntrack --ctstate) [A-Z,]*NEW[A-Z,]* /, " ", text)
            gsub(/ --(syn|tcp-flags FIN,SYN,RST,ACK SYN) /, " ", text)
            while (sub(/ (-p (tcp|6|all)|-m (tcp|multiport|comment)) /, " ", text)) { }
            if (verdict == "ACCEPT") verdict = "accept"
            else if (verdict == "DROP" || verdict == "REJECT") verdict = "drop"
            else if (verdict != "RETURN") verdict = "jump " name " " verdict
            print "rule", name " " $2, not, words(ports), words(text), verdict
        }'
}

# nft_rules FAMILY...: reads the output of "nft -nn list ruleset". For these families the tables of iptables are left
# out, because "iptables -S" shows them.
nft_rules() {
    awk -v skip=" $* " "$AWK_RULES"'
        BEGIN { OFS = "\t" }
        { $0 = words($0) }
        /^table / { table = $2 " " $3; other = ($2 !~ /^(ip|ip6|inet)$/ || $3 == "f2b-table"); next }
        /^(set|map) / { set = table " @" $2; next }
        /^chain / { here = table " " $2; next }
        $0 == "}" { if (set != "") set = ""; else here = ""; next }
        set != "" {     # the elements can take several lines
            if (sub(/^elements = \{/, "")) reading = 1
            if (reading) items[set] = items[set] " " $0
            if (/\}/) reading = 0
            next
        }
        here == "" || other { next }
        /^type .* hook / {
            if (/^type filter hook (input|prerouting) / && !(/ hook input / && here ~ / filter INPUT$/ && index(skip, " " substr(table, 1, index(table, " ") - 1) " ")))
                print "start", here, (/policy drop/ ? "DROP" : "ACCEPT")
            next
        }
        { rule[++n] = " " $0 " "; where[n] = here; from[n] = table }
        END {
            for (r = 1; r <= n; r++) {
                text = rule[r]; here = where[r]; not = 0; ports = ""; verdict = ""
                if (text ~ /@(f2b-|addr6?-set-)/) continue      # fail2ban
                gsub(/ comment "[^"]*"/, "", text)
                gsub(/ log prefix "[^"]*"/, " log", text)
                gsub(/ log( (level [a-z]+|flags [a-z ,]+|group [0-9]+|snaplen [0-9]+|queue-threshold [0-9]+))* /, " ", text)
                gsub(/ counter( packets [0-9]+ bytes [0-9]+)? /, " ", text)
                gsub(/ ct state (\{[^}]*new[^}]*\}|[a-z,]*new[a-z,]*) /, " ", text)
                gsub(/ (meta l4proto|ip protocol|ip6 nexthdr) (tcp|\{ tcp \}) /, " ", text)
                if (text ~ / dport / && text !~ / (tcp|th) dport /) continue
                if (text ~ / \. (tcp|th) dport | (tcp|th) dport \. /) { print "rule", here, 0, "?", words(text), ""; continue }
                if (match(text, / (tcp|th) dport (!= |== )?(vmap )?(\{[^}]*\}|@[^ ]+|[0-9]+(-[0-9]+)?) /)) {
                    ports = words(substr(text, RSTART, RLENGTH))
                    text = substr(text, 1, RSTART) substr(text, RSTART + RLENGTH)
                    not = (ports ~ / dport != /); map = (ports ~ / vmap /)
                    sub(/^(tcp|th) dport (!= |== )?(vmap )?/, "", ports)
                    if (ports ~ /^@/) ports = items[from[r] " " ports]
                    gsub(/[{}]/, "", ports)
                    parts = split(ports, item, ","); ports = ""
                    for (i = 1; i <= parts; i++) {
                        split(words(item[i]), part, " ")
                        if (map) print "rule", here, 0, part[1], words(text), action(item[i])
                        else ports = ports (i > 1 ? "," : "") part[1]
                    }
                    if (map) continue
                    if (ports == "") ports = "0"        # an empty set
                } else if (text ~ / dport /) ports = "?"
                else if (text ~ / vmap /) {             # for example: iifname vmap { "lo" : accept, "eth0" : jump wan }
                    if (text ~ / ct state vmap /) continue
                    parts = split(text, item, ",")
                    for (i = 1; i <= parts; i++) if (item[i] ~ / : /) print "rule", here, 0, "", "vmap", action(item[i])
                    continue
                }
                verdict = ""
                if (match(text, / (accept|drop|reject|return|queue|jump|goto)( .*)?$/)) {
                    verdict = action(" : " substr(text, RSTART + 1)); text = substr(text, 1, RSTART)
                }
                if (verdict != "" || ports == "?") print "rule", here, not, ports, words(text), verdict
            }
        }
        # "22 : jump ssh" becomes "jump inet filter ssh"
        function action(text) {
            sub(/^.* : /, "", text); text = words(text)
            if (text ~ /^(jump|goto) /) { sub(/^[a-z]+ /, "", text); sub(/[ }].*$/, "", text); return "jump " from[r] " " text }
            sub(/[ }].*$/, "", text)
            return (text == "reject") ? "drop" : text
        }'
}

# same_rules OLD NEW: reads the rules in that format. Fails if they may keep out logins on the port NEW that the port
# OLD gets through.
same_rules() {
    awk -F '\t' -v old="$1" -v new="$2" "$AWK_RULES"'
        function named(i, port) { return (" " text[i] " ") ~ ("[^0-9.]" port "[^0-9.]") }
        function matches(i, port) {
            if (ports[i] == "") return 1
            if (ports[i] != "?") return covers(ports[i], port) != not[i] + 0
            # A set in the conditions can hold the old port without the new one
            return named(i, port) || (text[i] ~ /@|--match-set/ && (port == old || verdict[i] == "drop"))
        }
        # Follows a new connection through the rules of a chain and collects what it meets. The result is the verdict
        # if a rule without further conditions decides; nothing after it matters.
        function walk(here, port, met, depth,    i, result) {
            for (i = 1; i <= count && depth < 30; i++) {
                if (chain[i] != here || !matches(i, port)) continue
                met[here "\t" text[i] "\t" verdict[i]] = 1
                result = verdict[i]
                if (result ~ /^jump /) result = walk(substr(result, 6), port, met, depth + 1)
                if (text[i] != "" || result == "") continue
                if (tolower(result) == "return") return ""
                return result
            }
            return ""
        }
        $1 == "start" { first[++starts] = $2; policy[starts] = tolower($3); next }
        { chain[++count] = $2; not[count] = $3; ports[count] = $4; text[count] = $5; verdict[count] = $6 }
        END {
            for (s = 1; s <= starts; s++) {
                split("", at_old); split("", at_new)
                if (walk(first[s], old, at_old, 0) == "" && policy[s] == "drop") at_old["policy\tdrop"] = 1
                end = walk(first[s], new, at_new, 0)
                if (end == "" && policy[s] == "drop") at_new["policy\tdrop"] = 1
                drops = 0
                for (id in at_new) if (id ~ /\tdrop$/) { drops = 1; if (!(id in at_old)) exit 1 }
                if (end == "accept" || !drops) continue
                for (id in at_old) if (id !~ /\tdrop$/ && !(id in at_new)) exit 1
            }
            exit 0
        }'
}

# firewall_blocks OLD NEW: may a firewall of this server keep out logins on the port NEW, although OLD works?
firewall_blocks() {
    local tool families=""
    : >"$WORK/firewall"
    for tool in iptables ip6tables; do
        if have_cmd "$tool" && "$tool" -S >"$WORK/rules" 2>/dev/null; then
            iptables_rules "$tool" <"$WORK/rules" >>"$WORK/firewall"
            if [ "$tool" = iptables ]; then families="ip"; else families="$families ip6"; fi
        fi
    done
    # -nn: port numbers instead of names such as "ssh", also with old versions
    if have_cmd nft; then nft -nn list ruleset 2>/dev/null | nft_rules "$families" >>"$WORK/firewall"; fi
    ! same_rules "$1" "$2" <"$WORK/firewall"
}

# has_rule PORT: do "iptables -S" style rules (stdin) name the port?
has_rule() {
    iptables_rules x | awk -F '\t' -v port="$1" '
        $3 == 0 && index("," $4 ",", "," port ",") { found = 1 }
        END { exit found ? 0 : 1 }'
}

# Prints the "iptables -S" style rules (stdin) for the port OLD again for the port NEW.
# MODE insert: input for iptables-restore, every copy right before its original. MODE file: the whole file.
copy_iptables_rules() {
    awk -v old="$1" -v new="$2" -v mode="$3" "$AWK_RULES"'
        # path[]: the chains a packet to this server can get to
        function follow(start,    i, more) {
            path[start] = 1
            do {
                more = 0
                for (i = 1; i <= count; i++)
                    if ((chain[i] in path) && target[i] != "" && !(target[i] in path)) { path[target[i]] = 1; more = 1 }
            } while (more)
        }
        function twin(text,    ports) {
            if (text !~ / -p (tcp|6) / || text ~ /! --dport/ || text ~ / -[jg] (f2b|fail2ban)-/) return ""
            if (!match(text, / --dports? [0-9,:]+/)) return ""
            ports = substr(text, RSTART, RLENGTH)
            sub(/^ --dports? /, "", ports); gsub(/:/, "-", ports)
            if (!covers(ports, old) || covers(ports, new)) return ""
            return substr(text, 1, RSTART) "--dport" (text ~ / --dports / ? "s " : " ") new substr(text, RSTART + RLENGTH)
        }
        { all[++count] = $0 }
        /^\*/ { other = ($1 != "*filter") }
        /^-A / && !other {
            chain[count] = $2
            if (match($0, / -[jg] [^ ]+/)) target[count] = substr($0, RSTART + 4, RLENGTH - 4)
        }
        END {
            follow("INPUT")
            for (i = 1; i <= count; i++) {
                if (chain[i] != "") place[chain[i]]++
                copy = (chain[i] in path) ? twin(all[i]) : ""
                if (copy != "" && mode == "insert") {
                    sub(/^-A [^ ]+/, "", copy)
                    print "-I " chain[i] " " place[chain[i]]++ copy
                } else if (copy != "") print copy
                if (mode == "file") print all[i]
            }
        }'
}

# Is there a rule for the port now, but in no file the rules may come from at boot? Not only the usual files count,
# also those of other programs such as CSF and scripts of the administrator.
rule_lost() {
    local tool found=0
    if [ "$PLATFORM" != linux ] || { have_cmd firewall-cmd && firewall-cmd --state >/dev/null 2>&1; }; then return 1; fi
    for tool in iptables ip6tables; do
        if have_cmd "$tool" && "$tool" -S 2>/dev/null | has_rule "$1"; then found=1; fi
    done
    [ "$found" = 1 ] &&
        ! grep -rsqE "(dport|ACCEPT|TCP|PORT).*[^0-9]$1([^0-9]|\$)" /etc /usr/local/etc /usr/local/sbin /usr/local/bin
}

# Does the SSH session of the user come through this port, from another machine? Then the firewall lets logins in.
session_uses() {
    ssh_connection | awk -v port="$1" '$4 == port && $1 != $3 { found = 1 } END { exit found ? 0 : 1 }'
}

# The rules of UFW for the port OLD, as arguments of ufw for the port NEW. Limits to addresses and network cards stay.
ufw_copies() {
    LC_ALL=C ufw show added 2>/dev/null | awk -v old="$1" -v new="$2" "$AWK_RULES"'
        $1 != "ufw" || $2 == "route" || $3 == "out" { next }
        { sub(/^ufw /, ""); sub(/ comment .*$/, "") }
        old == 22 { sub(/ app (OpenSSH|SSH)/, " port 22 proto tcp"); sub(/ (OpenSSH|SSH)$/, " 22/tcp") }
        / proto / && !/ proto tcp/ { next }
        match($0, / to [^ ]+ port [0-9,:]+/) {
            ports = substr($0, RSTART, RLENGTH); sub(/^.* /, "", ports); gsub(/:/, "-", ports)
            if (covers(ports, old)) {
                line = substr($0, 1, RSTART + RLENGTH - 1)
                sub(/[^ ]+$/, new, line)
                line = line substr($0, RSTART + RLENGTH)
                if (line !~ / proto /) line = line " proto tcp"
                print line
            }
            next
        }
        $NF ~ /^[0-9,:]+(\/tcp)?$/ && $(NF - 1) !~ /^(port|from|to|on)$/ {
            ports = $NF; sub(/\/tcp$/, "", ports); gsub(/:/, "-", ports)
            if (covers(ports, old)) { $NF = new "/tcp"; print }
        }'
}

# The same for the "rich rules" of a zone of firewalld (stdin)
rich_copies() {
    sed -n "$(if [ "$1" = 22 ]; then echo 's/ service name="ssh"/ port port="22" protocol="tcp"/;'; fi)
        s/ port port=\"$1\" protocol=\"tcp\"/ port port=\"$2\" protocol=\"tcp\"/p"
}

firewall_opened() {
    ok "$(t "Firewall: TCP $2 follows the rules for TCP $1 ($3)" "ファイアウォール: TCP $2 に TCP $1 と同じルールを設定しました（$3）" "防火墙：TCP $2 已采用与 TCP $1 相同的规则（$3）")"
}

# Opens the new SSH port the way the current one is open. What it cannot open ends up in FIREWALL_NOTE.
open_firewall() {
    local old="$1" new="$2" rule mode opened zone tool file files managed=0
    if [ "$PLATFORM" = openwrt ]; then
        if have_cmd uci && uci show firewall 2>/dev/null | grep -q "dest_port='$old'"; then
            FIREWALL_NOTE="$(t "A firewall rule opens port $old; add the same rule for port $new." "ポート $old を開放するルールがあります。ポート $new にも同じルールを追加してください。" "防火墙中有放行端口 $old 的规则，请为端口 $new 添加同样的规则。")"
        fi
        return 0
    fi

    # Table of an early version of this script: it accepted the port before fail2ban could block it.
    if have_cmd nft; then nft delete table inet dodo-sshkey 2>/dev/null || true; fi

    if have_cmd ufw && LC_ALL=C ufw status 2>/dev/null | grep -q '^Status: active'; then
        managed=1
        opened=0
        ufw_copies "$old" "$new" >"$WORK/rules"
        while read -r rule; do
            # shellcheck disable=SC2086
            if quiet ufw $rule </dev/null; then opened=1; fi
        done <"$WORK/rules"
        if [ "$opened" = 1 ]; then firewall_opened "$old" "$new" ufw; fi
    fi
    if have_cmd firewall-cmd && firewall-cmd --state >/dev/null 2>&1; then
        managed=1
        # The default zone also counts for network cards that are in no zone
        for zone in $({ firewall-cmd --get-active-zones; firewall-cmd --get-default-zone; } | sed -n 's/^\([^ ][^ ]*\).*/\1/p' | sort -u); do
            opened=0
            if firewall-cmd --zone="$zone" --query-port="$old/tcp" >/dev/null 2>&1 ||
                { [ "$old" = 22 ] && firewall-cmd --zone="$zone" --query-service=ssh >/dev/null 2>&1; }; then
                if quiet firewall-cmd --permanent --zone="$zone" --add-port="$new/tcp" && quiet firewall-cmd --zone="$zone" --add-port="$new/tcp"; then opened=1; fi
            fi
            for mode in --permanent ""; do   # the saved rules, then the ones in effect
                # shellcheck disable=SC2086
                firewall-cmd $mode --zone="$zone" --list-rich-rules 2>/dev/null | rich_copies "$old" "$new" >"$WORK/rules"
                while read -r rule; do
                    # shellcheck disable=SC2086
                    if quiet firewall-cmd $mode --zone="$zone" --add-rich-rule="$rule" </dev/null; then opened=1; fi
                done <"$WORK/rules"
            done
            if [ "$opened" = 1 ]; then firewall_opened "$old" "$new" "firewalld, $zone"; fi
        done
    fi
    if [ "$managed" = 0 ] && [ "$PLATFORM" != proxmox ]; then
        for tool in iptables ip6tables; do
            if ! have_cmd "$tool"; then continue; fi
            if ! "$tool" -S 2>/dev/null | has_rule "$new"; then
                {
                    echo "*filter"
                    "$tool" -S 2>/dev/null | copy_iptables_rules "$old" "$new" insert
                    echo "COMMIT"
                } >"$WORK/rules"
                if ! grep -q '^-I ' "$WORK/rules" || ! quiet "$tool-restore" --noflush <"$WORK/rules"; then continue; fi
                firewall_opened "$old" "$new" "$tool"
            fi
            # The same for the file the rules are loaded from at boot: Red Hat, Debian, Alpine, Arch
            case "$tool" in
                iptables) files="/etc/sysconfig/iptables /etc/iptables/rules.v4 /etc/iptables/rules-save /etc/iptables/iptables.rules" ;;
                *) files="/etc/sysconfig/ip6tables /etc/iptables/rules.v6 /etc/iptables/rules6-save /etc/iptables/ip6tables.rules" ;;
            esac
            for file in $files; do
                if [ ! -f "$file" ] || has_rule "$new" <"$file"; then continue; fi
                copy_iptables_rules "$old" "$new" file <"$file" >"$WORK/rules"
                if has_rule "$new" <"$WORK/rules"; then write_file "$file" <"$WORK/rules"; fi
            done
        done
        if rule_lost "$new"; then FIREWALL_UNSAVED=1; fi
    fi

    if [ "$FIREWALL_UNSAVED" = 1 ]; then
        FIREWALL_NOTE="$(t "The firewall rule for TCP $new is lost at the next restart. Add it to the file or program that loads the rules at boot." "TCP $new を許可するルールは、次回の再起動で失われます。 起動時にルールを読み込むファイルまたはプログラムに追加してください。" "放行 TCP $new 的防火墙规则在下次重启后会失效。 请将其加入开机时载入规则的文件或程序。")"
    elif session_uses "$new"; then
        :
    elif have_cmd pve-firewall && pve-firewall status 2>/dev/null | grep -q enabled/; then
        if ! grep -hEq -- "-dport ([0-9:,]*,)?$new( |,|\$)" /etc/pve/firewall/cluster.fw /etc/pve/local/host.fw 2>/dev/null; then
            FIREWALL_NOTE="$(t "The Proxmox VE firewall is on: allow TCP $new under Datacenter > Firewall." "Proxmox VE のファイアウォールが有効です。Datacenter > Firewall で TCP $new を許可してください。" "Proxmox VE 防火墙已启用：请在 数据中心 > 防火墙 中放行 TCP $new。")"
        fi
    elif firewall_blocks "$old" "$new"; then
        FIREWALL_NOTE="$(t "The firewall of this server may block TCP $new: give it the same rules as TCP $old." "このサーバーのファイアウォールが TCP $new を遮断する可能性があります。 TCP $old と同じルールを設定してください。" "本机防火墙可能会拦截 TCP $new。 请为其设置与 TCP $old 相同的规则。")"
    fi
    if [ -n "$FIREWALL_NOTE" ]; then warn "$FIREWALL_NOTE"; fi
}

# SELinux only lets sshd listen on ports that have the label ssh_port_t.
selinux_allow_port() {
    local mode
    if [ "$1" = 22 ] || ! have_cmd getenforce; then return 0; fi
    mode="$(getenforce 2>/dev/null)" || return 0
    if [ "$mode" = Disabled ]; then return 0; fi
    if ! have_cmd semanage; then
        pkg_install policycoreutils-python-utils || pkg_install policycoreutils-python || true
    fi
    if have_cmd semanage; then
        if semanage port -l | awk -v port="$1" '
            $1 == "ssh_port_t" { gsub(",", " "); for (i = 3; i <= NF; i++) if ($i == port) found = 1 }
            END { exit found ? 0 : 1 }'; then return 0; fi
        if quiet semanage port -a -t ssh_port_t -p tcp "$1" || quiet semanage port -m -t ssh_port_t -p tcp "$1"; then
            ok "$(t "SELinux: TCP $1 allowed for SSH" "SELinux: SSH に TCP $1 を許可しました" "SELinux：已允许 SSH 使用 TCP $1")"
            return 0
        fi
    fi
    [ "$mode" != Enforcing ]
}

# ----------------------------------------------------------------------------------------- OpenSSH

# Is the configuration valid? sshd also wants its run directory, which can be missing while systemd opens the port.
sshd_test() {
    local directory
    if "$SSHD" -t 2>"$WORK/sshd.err"; then return 0; fi
    directory="$(sed -n 's/^Missing privilege separation directory: *//p' "$WORK/sshd.err" | tr -d '\r')"
    if [ -z "$directory" ]; then return 1; fi
    mkdir -p "$directory"
    chmod 755 "$directory"
    "$SSHD" -t 2>"$WORK/sshd.err"
}

# sshd_effective KEYWORD: the value sshd really uses, after all files and defaults
sshd_effective() {
    local spec
    : >"$WORK/effective"
    if sshd_test; then
        for spec in "user=$DODO_USER,host=localhost,addr=127.0.0.1,laddr=127.0.0.1,lport=22" "user=$DODO_USER,host=localhost,addr=127.0.0.1" ""; do
            if "$SSHD" -T ${spec:+-C "$spec"} >"$WORK/effective" 2>/dev/null; then break; fi
        done
    fi
    # OpenSSH 10 prints "PasswordAuthentication", older versions "passwordauthentication"
    awk -v keyword="$1" 'tolower($1) == keyword { $1 = ""; sub(/^ /, ""); print }' "$WORK/effective"
}

# The ports in the configuration of sshd. "ListenAddress 1.2.3.4:2222" counts, whatever "Port" says.
sshd_ports() {
    local ports
    ports="$(sshd_effective listenaddress | sed -n 's/.*:\([0-9][0-9]*\)$/\1/p' | sort -un)"
    if [ -z "$ports" ]; then ports="$(sshd_effective port | sort -un)"; fi
    printf '%s\n' "$ports"
}

# What systemd listens on, "address:port". Versions before 238 print it in another form.
socket_addresses() {
    systemctl show -p Listen "$SSH_SOCKET" | sed -n 's/^ListenStream=//p; s/^Listen=\(.*\) (Stream)$/\1/p'
}

socket_ports() {
    socket_addresses | sed -n 's/.*:\([0-9][0-9]*\)$/\1/p' | sort -un
}

# The ports SSH uses now
ssh_ports() {
    local ports=""
    if [ -n "$SSH_SOCKET" ]; then ports="$(socket_ports)"; fi
    if [ -n "$ports" ]; then printf '%s\n' "$ports"; else sshd_ports; fi
}

sshd_prepare() {
    if [ -z "$SSHD" ]; then die "$(t "No OpenSSH server found." "OpenSSH サーバーが見つかりません。" "没有找到 OpenSSH 服务端。")"; fi
    if sshd_test; then return 0; fi
    # Normal on a server where sshd has not run yet
    if grep -qi 'no hostkeys available' "$WORK/sshd.err"; then quiet ssh-keygen -A || true; fi
    sshd_test ||
        die "$(t "The current SSH configuration has an error. Nothing was changed:" "現在の SSH 設定にエラーがあります。変更はありません:" "当前的 SSH 配置有错误，未做任何修改:") $(last_message "$WORK/sshd.err")"
}

# The block an earlier run has written
earlier_block() {
    cat "$SSHD_CONFIG" "$SSHD_DROPIN" 2>/dev/null | sed -n '/^# BEGIN DODO-SSHKEY hardening/,/^# END DODO-SSHKEY hardening/p'
}

# sshd_block PORT...: the settings. sshd uses the first value it finds, so the block goes to the top.
sshd_block() {
    local port
    echo "# BEGIN DODO-SSHKEY hardening"
    echo "# Keep this block at the top: sshd uses the first value it finds."
    for port in "$@"; do echo "Port $port"; done
    echo "PubkeyAuthentication yes"
    echo "PermitEmptyPasswords no"
    if [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ]; then
        echo "PasswordAuthentication no"
        echo "KbdInteractiveAuthentication no"
        echo "ChallengeResponseAuthentication no"
        if [ "$DODO_USER" = root ] || [ "$ROOT_LOGIN" != no ]; then echo "PermitRootLogin prohibit-password"; fi
        # A client may offer several keys before the right one
        echo "MaxAuthTries 6"
    else
        echo "MaxAuthTries 3"
    fi
    echo "MaxSessions 4"
    echo "MaxStartups 10:30:60"
    echo "LoginGraceTime 30"
    echo "ClientAliveInterval 300"
    echo "ClientAliveCountMax 2"
    echo "X11Forwarding no"
    echo "AllowAgentForwarding no"
    if [ "$DODO_DISABLE_TCP_FORWARDING" = 1 ]; then
        echo "AllowTcpForwarding no"
        echo "AllowStreamLocalForwarding no"
        echo "PermitTunnel no"
    fi
    echo "LogLevel VERBOSE"
    echo "# END DODO-SSHKEY hardening"
}

# Prints a sshd configuration file without the block of this script. With PORTS=1 the port settings
# outside the block are turned off, because sshd would listen on them too.
sshd_strip() {
    awk -v ports="$2" '
        /^[ \t]*# BEGIN DODO-SSHKEY hardening/ { block = 1; next }
        /^[ \t]*# END DODO-SSHKEY hardening/ { block = 0; next }
        block { next }
        {
            keyword = $0
            sub(/^[ \t]+/, "", keyword); sub(/[ \t=].*$/, "", keyword); keyword = tolower(keyword)
        }
        keyword == "match" { match_section = 1 }
        ports == 1 && !match_section && keyword == "port" {
            print "# DODO-SSHKEY disabled old SSH port: " $0
            next
        }
        ports == 1 && !match_section && keyword == "listenaddress" {
            address = $0
            sub(/^[ \t]*[A-Za-z]+[ \t=]+/, "", address); sub(/[ \t].*$/, "", address)
            # "1.2.3.4:22" and "[2001:db8::1]:22" name a port, "2001:db8::1" does not
            if (address ~ /^\[.*\]:[0-9]+$/ || address ~ /^[^:]+:[0-9]+$/) {
                print "# DODO-SSHKEY disabled old SSH port: " $0
                sub(/:[0-9]+$/, "", address)
                print "ListenAddress " address
                next
            }
        }
        { print }' "$1"
}

# sshd_write PORT...: writes the configuration, always starting from the original files
sshd_write() {
    local file original managed=0 try=0 word
    if [ $# -gt 0 ]; then managed=1; fi
    sshd_block "$@" >"$WORK/block"

    if [ "$managed" = 1 ]; then
        for file in /etc/ssh/sshd_config.d/*.conf; do
            if [ ! -f "$file" ] || [ "$file" = "$SSHD_DROPIN" ] || ! grep -Eiq '^[[:space:]]*(Port|ListenAddress)[[:space:]=]' "$file"; then continue; fi
            save_file "$file"
            sshd_strip "$BACKUP_DIR$file" 1 >"$WORK/config"
            write_file "$file" <"$WORK/config"
        done
    fi

    while :; do
        if [ -f "$SSHD_CONFIG" ]; then
            save_file "$SSHD_CONFIG"
            original="$BACKUP_DIR$SSHD_CONFIG"
            if [ "$(grep -c '^# BEGIN DODO-SSHKEY hardening' "$original")" != "$(grep -c '^# END DODO-SSHKEY hardening' "$original")" ]; then
                die "$(t "The DODO-SSHKEY block in $SSHD_CONFIG is damaged. Remove it by hand and run the script again." "$SSHD_CONFIG の DODO-SSHKEY ブロックが壊れています。手動で削除してから、もう一度実行してください。" "$SSHD_CONFIG 中的 DODO-SSHKEY 部分已损坏，请手动删除后重新运行。")"
            fi
            { cat "$WORK/block"; sshd_strip "$original" "$managed"; } >"$WORK/config"
            write_file "$SSHD_CONFIG" <"$WORK/config"
        else   # openSUSE: the main file belongs to the package in /usr/etc
            mkdir -p "${SSHD_DROPIN%/*}"
            write_file "$SSHD_DROPIN" <"$WORK/block"
        fi
        if sshd_test; then return 0; fi

        # Old versions do not know every keyword: leave out what they do not know, then check what is in effect.
        try=$((try + 1))
        word="$(sed -n 's/.*[Bb]ad configuration option: *\([A-Za-z]*\).*/\1/p' "$WORK/sshd.err" | head -n 1)"
        if [ "$try" -gt 12 ]; then
            sshd_rejects
        elif [ -n "$word" ] && grep -qi "^$word " "$WORK/block"; then
            grep -vi "^$word " "$WORK/block" >"$WORK/block.new"
            mv "$WORK/block.new" "$WORK/block"
        elif grep -q 'prohibit-password' "$WORK/block" && grep -q 'prohibit-password' "$WORK/sshd.err"; then
            sed 's/prohibit-password/without-password/' "$WORK/block" >"$WORK/block.new"
            mv "$WORK/block.new" "$WORK/block"
        else
            sshd_rejects
        fi
    done
}

sshd_rejects() {
    die "$(t "sshd does not accept these settings:" "sshd がこの設定を受け付けません:" "sshd 不接受这些设置:") $(last_message "$WORK/sshd.err")"
}

# set_socket_ports PORT...: systemd opens the port instead of sshd. Ubuntu 24.04 and later take it from sshd_config,
# other systems need it in the socket unit. The addresses stay: the socket may be limited to one network.
set_socket_ports() {
    local file="/etc/systemd/system/$SSH_SOCKET.d/zz-dodo-sshkey.conf"
    systemctl daemon-reload
    if [ "$(socket_ports)" = "$(printf '%s\n' "$@" | sort -un)" ]; then return 0; fi
    socket_addresses >"$WORK/socket"
    mkdir -p "${file%/*}"
    awk -v ports="$*" '
        function listen(address,  i) { for (i = 1; i <= n; i++) print "ListenStream=" address port[i] }
        BEGIN { n = split(ports, port, " "); print "# Written by DODO-SSHKEY\n[Socket]\nListenStream=" }
        !sub(/[0-9]+$/, "") { print "ListenStream=" $0; next }
        !seen[$0]++ { listen($0 == "[::]:" ? "" : $0); found = 1 }
        END { if (!found) listen("") }' "$WORK/socket" | write_file "$file"
    chmod 644 "$file"
    systemctl daemon-reload
}

# restart_ssh [PORT...]: open sessions stay connected
# shellcheck disable=SC2120
restart_ssh() {
    local name file try
    if [ "$SSH_IMPL" = dropbear ]; then
        /etc/init.d/dropbear restart || return 1
        sleep 1   # OpenWrt delays a second restart that follows at once
        return 0
    fi
    if systemd_running; then
        if [ -n "$SSH_SOCKET" ]; then
            if [ $# -gt 0 ]; then set_socket_ports "$@"; fi
            systemctl daemon-reload
            # A socket starts only while its service is stopped, and a new connection starts the service again
            for try in 1 2 3 failed; do
                if [ "$try" = failed ]; then return 1; fi
                systemctl stop "${SSH_SOCKET%.socket}.service" || true
                if systemctl restart "$SSH_SOCKET"; then break; fi
            done
            # Accept=yes: systemd starts one sshd for every connection, there is no service to restart
            if systemctl show -p Accept "$SSH_SOCKET" | grep -q yes; then return 0; fi
        fi
        for name in ssh.service sshd.service; do
            if systemctl show -p LoadState "$name" | grep -q '=loaded'; then
                systemctl restart "$name"
                return
            fi
        done
    fi
    for name in sshd ssh; do
        if [ -x "/etc/init.d/$name" ]; then
            if have_cmd service && service "$name" restart; then return 0; fi
            if "/etc/init.d/$name" restart; then return 0; fi
        fi
    done
    # No service manager: sshd reads its configuration again on SIGHUP
    for file in /run/sshd.pid /var/run/sshd.pid; do
        if [ -s "$file" ] && kill -HUP "$(cat "$file")" 2>/dev/null; then return 0; fi
    done
    return 1
}

# If the administrator has turned SSH off, it stays off.
ssh_starts_at_boot() {
    local name
    if systemd_running; then
        for name in ssh.service sshd.service ssh.socket sshd.socket; do
            if systemctl is-enabled --quiet "$name" 2>/dev/null; then return 0; fi
        done
    fi
    for name in /etc/runlevels/default/sshd /etc/rc[235].d/S*ssh* /etc/rc.d/S*dropbear; do
        if [ -e "$name" ]; then return 0; fi
    done
    return 1
}

# sshd_check PORT...: is everything in effect that the block asks for?
sshd_check() {
    local port
    if [ $# -gt 0 ] && [ "$(sshd_ports)" != "$(printf '%s\n' "$@" | sort -un)" ]; then
        die "$(t "Another file sets an SSH port as well:" "別のファイルでも SSH ポートが設定されています:" "另有文件也设置了 SSH 端口:") $(sshd_ports | tr '\n' ' ')"
    fi
    if [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ] && password_login_on; then
        die "$(t "Password login could not be turned off." "パスワードログインを無効にできませんでした。" "无法关闭密码登录。")"
    fi
    if [ "$SSH_RUNNING" = 1 ]; then
        quiet restart_ssh "$@" || die "$(t "The SSH service could not be restarted." "SSH サービスを再起動できませんでした。" "SSH 服务重启失败。") $(last_message)"
        # shellcheck disable=SC2086
        if [ $# = 0 ]; then set -- $CURRENT_PORTS; fi
        for port in "$@"; do
            wait_for_port "$port" || die "$(t "SSH does not listen on port $port." "SSH がポート $port で待ち受けていません。" "SSH 没有监听端口 $port。")"
        done
    fi
}

# Off only counts when sshd says so. OpenSSH before 5.1 cannot tell; there the configuration test has to do.
password_login_on() {
    if [ "$(sshd_effective passwordauthentication)" != no ] && [ -s "$WORK/effective" ]; then return 0; fi
    { sshd_effective kbdinteractiveauthentication; sshd_effective challengeresponseauthentication; } | grep -q yes
}

# Asks the user to log in from a second window. PORTS are the old ports that are still open.
# 0 = the login works, 1 = not tested, 2 = restore the previous settings
confirm_login() {
    local new="$1" old="$2" works later restore answer text
    works="$(t "works" "成功" "成功")"
    later="$(t "later" "未確認" "未测试")"
    restore="$(t "restore" "元に戻す" "恢复")"
    text="$(t "The changed SSH settings are active.

Open a second window and log in:

    $(login_command "$new")

Use the same server address as for this session.
Do not close this window before you have chosen." "変更後の SSH 設定が有効になりました。

別のウィンドウを開いてログインしてください:

    $(login_command "$new")

サーバーのアドレスは現在のセッションと同じです。
選択するまでこのウィンドウを閉じないでください。" "修改后的 SSH 设置已生效。

请打开第二个窗口登录：

    $(login_command "$new")

服务器地址与当前会话相同。
做出选择之前，请不要关闭本窗口。")"
    if [ -n "$FIREWALL_NOTE" ] && [ "$FIREWALL_UNSAVED" = 0 ]; then
        text="$text

$FIREWALL_NOTE"
    fi
    UI_FLAGS=--nocancel
    if [ -n "$old" ]; then
        UI_DEFAULT="$later"
        answer="$(ui_menu "$text" \
            "$works" "$(t "the login works: close port $old" "ログインできた: ポート $old を閉じる" "登录成功：关闭端口 $old")" \
            "$later" "$(t "not tested: keep port $old open as well" "未確認: ポート $old も開いたままにする" "尚未测试：端口 $old 也保持开启")" \
            "$restore" "$(t "the login fails: restore the previous settings" "ログインできない: 以前の設定に戻す" "登录失败：恢复原来的设置")")" || answer="$restore"
    else
        answer="$(ui_menu "$text" \
            "$works" "$(t "the login works: keep the settings" "ログインできた: 設定を維持する" "登录成功：保留设置")" \
            "$restore" "$(t "the login fails: restore the previous settings" "ログインできない: 以前の設定に戻す" "登录失败：恢复原来的设置")")" || answer="$restore"
    fi
    UI_DEFAULT=""
    UI_FLAGS=""
    case "$answer" in
        "$works") return 0 ;;
        "$later") return 1 ;;
        *) return 2 ;;
    esac
}

# test_login PORT: runs the login test; stops here if the key login does not work
test_login() {
    local result=0 reason
    login_test "$1" || result=$?
    case "$result" in
        0)
            LOGIN_RESULT="$(t "passed (RSA 2048 key, port $1)" "成功（RSA 2048 鍵、ポート $1）" "通过（RSA 2048 key，端口 $1）")"
            ok "$(t "Login test" "ログインテスト" "登录测试"): $LOGIN_RESULT"
            ;;
        1)
            reason="$(grep -v '^Warning: Permanently added' "$WORK/login.err" | tail -n 1)"
            LOGIN_RESULT="$(t "failed" "失敗" "失败"): $reason"
            warn "$(t "Login test" "ログインテスト" "登录测试"): $LOGIN_RESULT"
            if [ "$CAN_PROMPT" = 1 ] && ui_yesno "$(t "The login test with a temporary key failed:

$reason

Continue anyway? Choose Yes only if you can test a login yourself." "一時的な鍵によるログインテストに失敗しました:

$reason

このまま続行しますか？自分でログインを確認できる場合のみ「はい」を選択してください。" "使用临时 key 的登录测试失败：

$reason

是否仍然继续？只有在您可以自行测试登录时才选择是。")" 0; then
                return 0
            fi
            die "$(t "Key login does not work on this server. DODO_LOGIN_TEST=0 skips this test." "このサーバーでは鍵によるログインができません。DODO_LOGIN_TEST=0 でテストを省略できます。" "本机无法使用 key 登录。设置 DODO_LOGIN_TEST=0 可跳过此测试。")"
            ;;
        *)
            LOGIN_RESULT="$(t "not run" "未実施" "未执行")"
            if [ "$DODO_LOGIN_TEST" = 1 ] && [ "$CAN_PROMPT" = 0 ]; then
                die "$(t "The login test cannot run: this server has no SSH client. DODO_LOGIN_TEST=0 skips this test." "SSH クライアントがないため、ログインテストを実行できません。DODO_LOGIN_TEST=0 でテストを省略できます。" "本机没有 SSH 客户端，无法进行登录测试。设置 DODO_LOGIN_TEST=0 可跳过此测试。")"
            fi
            ;;
    esac
}

setup_openssh() {
    local ports="" first="" others="" port result=0 passwords_before=0 login_works=0 ask=0
    sshd_prepare
    CURRENT_PORTS="$(ssh_ports | tr '\n' ' ')"
    CURRENT_PORTS="${CURRENT_PORTS:-22 }"
    ROOT_LOGIN="$(sshd_effective permitrootlogin)"
    for port in $CURRENT_PORTS; do
        if port_listening "$port"; then SSH_RUNNING=1; fi
        if [ "$port" != "$DODO_SSH_PORT" ]; then others="$others $port"; fi
    done
    if password_login_on; then passwords_before=1; fi
    port="$(ssh_connection | awk '{ print $4 }')"
    if [ "$SSH_RUNNING" = 0 ] && [ -n "$port" ] && port_listening "$port"; then
        die "$(t "SSH uses port $port, but its configuration says ${CURRENT_PORTS% }: sshd was started with options of its own. Nothing was changed." "SSH はポート $port を使用していますが、設定ファイルでは ${CURRENT_PORTS% } です。sshd が独自のオプションで起動されています。変更はありません。" "SSH 正在使用端口 $port，但配置文件中是 ${CURRENT_PORTS% }：sshd 以自定义参数启动。未做任何修改。")"
    fi

    find_key_file || die "$KEY_ERROR"
    if [ "$SSH_RUNNING$DODO_LOGIN_TEST" = 11 ] && ! login_test_programs; then
        case "$PKG_MANAGER" in
            apt-get|apk) pkg_install openssh-client ;;
            pacman) pkg_install openssh ;;
            *) pkg_install openssh-clients ;;
        esac || true
    fi
    # shellcheck disable=SC2086
    if [ "$DODO_INSTALL_KEYS" = 1 ]; then
        if [ "$(sshd_effective authorizedkeysfile)" = none ]; then
            die "$(t "sshd does not read key files on this server (AuthorizedKeysFile none)." "このサーバーの sshd は鍵ファイルを参照しません（AuthorizedKeysFile none）。" "本机的 sshd 不读取 key 文件（AuthorizedKeysFile none）。")"
        fi
        install_keys
    elif [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ] && [ "$passwords_before" = 1 ] && ! has_usable_key "$AUTH_FILE" $MORE_KEY_FILES $SHARED_KEY_FILES; then
        die "$(t "$DODO_USER has no SSH key; password login stays on." "$DODO_USER に SSH 鍵がないため、パスワードログインを無効にしません。" "$DODO_USER 没有 SSH key，因此不关闭密码登录。")"
    fi

    if [ "$DODO_DISABLE_PASSWORD_LOGIN$DODO_CHANGE_SSH_PORT$DODO_DISABLE_TCP_FORWARDING" = 000 ]; then
        UNDO=0
        return 0
    fi
    UNDO=1

    # What an earlier run has set stays as it is, unless it is part of this run
    if earlier_block | grep -qx 'PasswordAuthentication no'; then DODO_DISABLE_PASSWORD_LOGIN=1; fi
    if earlier_block | grep -qx 'AllowTcpForwarding no'; then DODO_DISABLE_TCP_FORWARDING=1; fi

    # Which ports? "first" = while the user tests the login, "ports" = at the end
    if earlier_block | grep -q '^Port '; then ports="$CURRENT_PORTS"; first="$ports"; fi
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ]; then
        case " $CURRENT_PORTS" in
            *" $DODO_SSH_PORT "*)
                # The label can be missing if SELinux was permissive when the port was changed.
                selinux_allow_port "$DODO_SSH_PORT" || true
                ;;
            *)
                if port_listening "$DODO_SSH_PORT"; then
                    die "$(t "TCP port $DODO_SSH_PORT is used by another program." "TCP ポート $DODO_SSH_PORT は別のプログラムが使用しています。" "TCP 端口 $DODO_SSH_PORT 已被其他程序占用。")"
                fi
                if ! selinux_allow_port "$DODO_SSH_PORT"; then
                    DODO_CHANGE_SSH_PORT=0
                    note "$(t "SSH port not changed: SELinux does not allow it and semanage could not be installed." "SSH ポートは変更していません。SELinux で許可されておらず、semanage をインストールできませんでした。" "SSH 端口未修改：SELinux 不允许，且无法安装 semanage。")"
                fi
                ;;
        esac
    fi
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ] && [ -n "$others" ]; then
        # Also when an earlier run left both ports open: the old one stays while the firewall blocks the new one.
        port="${others# }"
        open_firewall "${port%% *}" "$DODO_SSH_PORT"
    fi
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ]; then
        first="$DODO_SSH_PORT$others"
        ports="$DODO_SSH_PORT"
        if [ "$DODO_KEEP_OLD_SSH_PORT" = 1 ]; then ports="$first"; fi
    fi

    info "$(t "Applying the SSH settings" "SSH の設定を適用しています" "正在应用 SSH 设置")"
    # shellcheck disable=SC2086
    sshd_write $first
    # shellcheck disable=SC2086
    sshd_check $first

    if [ "$SSH_RUNNING" = 1 ]; then
        port="${first:-$CURRENT_PORTS}"
        port="${port%% *}"
        test_login "$port"
        if [ "${LOGIN_RESULT#*RSA}" != "$LOGIN_RESULT" ]; then login_works=1; fi
        # The test uses a key of its own. Whether the user has a key that works only they can tell.
        if [ "$passwords_before$DODO_DISABLE_PASSWORD_LOGIN" = 11 ] && [ "$DODO_INSTALL_KEYS$login_works" != 11 ]; then ask=1; fi
        if [ "$first" = "$ports" ]; then others=""; else ask=1; fi
        if [ "$ask$CAN_PROMPT" = 11 ]; then
            confirm_login "$port" "${others# }" || result=$?
            if [ "$result$FIREWALL_UNSAVED" = 00 ]; then
                FIREWALL_NOTE=""   # the login has shown that the firewall lets it in
            elif [ "$result" = 0 ] && [ -n "$others" ]; then
                ui_yesno "$FIREWALL_NOTE

$(t "Close port${others} anyway?" "それでもポート${others} を閉じますか？" "仍要关闭端口${others} 吗？")" 0 || result=1
            fi
        elif [ -n "$FIREWALL_NOTE" ] && [ -n "$others" ]; then
            result=1
        fi
        case "$result" in
            0|1) ;;
            *) die "$(t "The new settings were not kept." "新しい設定は適用していません。" "未保留新设置。")" ;;
        esac
    fi
    if [ -n "$FIREWALL_NOTE" ]; then note "$FIREWALL_NOTE"; fi
    if [ "$result" = 1 ]; then
        ports="$first"
        note "$(t "Port${others} is still open. To close it, log in on port $port and run the script again." "ポート${others} は開いたままです。閉じるには、ポート $port でログインしてからもう一度実行してください。" "端口${others} 仍然开启。如需关闭，请通过端口 $port 登录后再运行一次脚本。")"
    fi
    if [ "$first" != "$ports" ]; then
        # shellcheck disable=SC2086
        sshd_write $ports
        # shellcheck disable=SC2086
        sshd_check $ports
    fi
    UNDO=0
    ok "$(t "SSH settings applied" "SSH の設定を適用しました" "SSH 设置已应用")"

    if [ "$SSH_RUNNING" = 0 ]; then
        note "$(t "The SSH service is not running. The settings apply when it starts." "SSH サービスは動作していません。設定は起動時に適用されます。" "SSH 服务未运行，设置将在启动时生效。")"
    fi
    if [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ] && [ -n "$(password_sections)" ]; then
        note "$(t "Passwords are still allowed in this section of the SSH configuration:" "SSH 設定の次のセクションでは、パスワードが引き続き許可されています:" "SSH 配置的以下部分仍允许密码登录:") $(password_sections)"
    fi
    if [ "$PLATFORM" = proxmox ] && [ -f /etc/pve/corosync.conf ] && [ "$ports" != "$CURRENT_PORTS" ] && [ "$DODO_CHANGE_SSH_PORT" = 1 ]; then
        note "$(t "Proxmox VE cluster: migration and replication use SSH port 22. Set port $DODO_SSH_PORT for this node in /etc/ssh/ssh_config on the other nodes." "Proxmox VE クラスタ: マイグレーションとレプリケーションは SSH ポート 22 を使用します。他のノードの /etc/ssh/ssh_config で、このノードのポートを $DODO_SSH_PORT に設定してください。" "Proxmox VE 集群：迁移和复制使用 SSH 端口 22。请在其他节点的 /etc/ssh/ssh_config 中将本节点的端口设为 $DODO_SSH_PORT。")"
    fi
}

# A Match section can still allow passwords for some users: that is the choice of the administrator, but worth a line.
password_sections() {
    local file
    for file in "$SSHD_CONFIG" /etc/ssh/sshd_config.d/*.conf; do
        if [ ! -f "$file" ]; then continue; fi
        awk '
            tolower($1) == "match" { section = $0 }
            section != "" && tolower($1) == "passwordauthentication" && tolower($2) == "yes" { print section }' "$file"
    done | sort -u | tr '\n' ';' | sed 's/;$//'
}

# ---------------------------------------------------------------------------------------- Dropbear

setup_dropbear() {
    local index=0 old result=0
    find_key_file || die "$KEY_ERROR"
    if [ "$DODO_INSTALL_KEYS" = 1 ]; then
        install_keys
        # A copy for OpenSSH, if it is installed later. Both names can also mean the same file.
        if [ "$AUTH_FILE" = /etc/dropbear/authorized_keys ] && ! [ /root/.ssh/authorized_keys -ef "$AUTH_FILE" ]; then
            mkdir -p /root/.ssh
            write_file /root/.ssh/authorized_keys <"$AUTH_FILE"
            chmod 700 /root/.ssh
            chmod 600 /root/.ssh/authorized_keys
        fi
    fi
    if [ "$DODO_DISABLE_PASSWORD_LOGIN$DODO_CHANGE_SSH_PORT$DODO_DISABLE_TCP_FORWARDING" = 000 ]; then
        UNDO=0
        return 0
    fi
    if [ "$PLATFORM" != openwrt ] || ! have_cmd uci || [ ! -f /etc/config/dropbear ]; then
        UNDO=0
        note "$(t "Only the keys were imported: this script changes the settings of Dropbear on OpenWrt only." "鍵の導入のみ行いました。Dropbear の設定変更は OpenWrt でのみ対応しています。" "只导入了 key：本脚本仅支持在 OpenWrt 上修改 Dropbear 的设置。")"
        return 0
    fi
    if ! has_usable_key "$AUTH_FILE"; then
        die "$(t "$DODO_USER has no SSH key. The settings stay as they are." "$DODO_USER に SSH 鍵がありません。設定は変更していません。" "$DODO_USER 没有 SSH key，设置保持原样。")"
    fi

    old="$(uci -q get dropbear.@dropbear[0].Port || echo 22)"
    CURRENT_PORTS="$old"
    if port_listening "$old"; then SSH_RUNNING=1; fi
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ] && [ "$old" != "$DODO_SSH_PORT" ]; then
        if port_listening "$DODO_SSH_PORT"; then die "$(t "TCP port $DODO_SSH_PORT is used by another program." "TCP ポート $DODO_SSH_PORT は別のプログラムが使用しています。" "TCP 端口 $DODO_SSH_PORT 已被其他程序占用。")"; fi
        open_firewall "$old" "$DODO_SSH_PORT"
        if [ -n "$FIREWALL_NOTE" ] && [ "$CAN_PROMPT" = 0 ]; then
            DODO_CHANGE_SSH_PORT=0
            note "$(t "SSH port not changed: the firewall does not allow the new port yet." "SSH ポートは変更していません。新しいポートがファイアウォールで許可されていません。" "SSH 端口未修改：防火墙尚未放行新端口。")"
        fi
    fi

    save_file /etc/config/dropbear
    UNDO=1
    while uci -q get "dropbear.@dropbear[$index]" >/dev/null; do
        if [ "$DODO_DISABLE_PASSWORD_LOGIN" = 1 ]; then
            uci set "dropbear.@dropbear[$index].PasswordAuth=off"
            uci set "dropbear.@dropbear[$index].RootPasswordAuth=off"
        fi
        uci set "dropbear.@dropbear[$index].GatewayPorts=off"
        index=$((index + 1))
    done
    if [ "$DODO_CHANGE_SSH_PORT" = 1 ]; then
        uci set "dropbear.@dropbear[0].Port=$DODO_SSH_PORT"
        CURRENT_PORTS="$DODO_SSH_PORT"
    fi
    uci commit dropbear

    if [ "$SSH_RUNNING" = 1 ]; then
        quiet restart_ssh || die "$(t "The SSH service could not be restarted." "SSH サービスを再起動できませんでした。" "SSH 服务重启失败。") $(last_message)"
        wait_for_port "$CURRENT_PORTS" || die "$(t "SSH does not listen on port $CURRENT_PORTS." "SSH がポート $CURRENT_PORTS で待ち受けていません。" "SSH 没有监听端口 $CURRENT_PORTS。")"
        test_login "$CURRENT_PORTS"
        if [ "$CAN_PROMPT" = 1 ]; then
            confirm_login "$CURRENT_PORTS" "" || result=$?
            if [ "$result" != 0 ]; then die "$(t "The new settings were not kept." "新しい設定は適用していません。" "未保留新设置。")"; fi
        fi
    fi
    UNDO=0
    ok "$(t "SSH settings applied" "SSH の設定を適用しました" "SSH 设置已应用")"
    if [ "$DODO_DISABLE_TCP_FORWARDING" = 1 ]; then
        note "$(t "Dropbear on OpenWrt has no option to turn off tunnels." "OpenWrt の Dropbear にはトンネルを無効にする設定がありません。" "OpenWrt 的 Dropbear 没有关闭隧道的选项。")"
    fi
    if [ -n "$FIREWALL_NOTE" ]; then note "$FIREWALL_NOTE"; fi
}

# ------------------------------------------------------------------------------ Proxmox VE firewall

# pve_section FILE SECTION LINES-FILE PATTERN: puts the lines at the start of [SECTION] and removes the
# older lines of that section that match PATTERN, as well as the rules this script wrote earlier.
pve_section() {
    if [ ! -e "$1" ]; then save_file "$1"; : >"$1"; fi
    awk -v section="[$2]" -v pattern="$4" -v lines="$3" '
        function add(    line) { while ((getline line < lines) > 0) print line; added = 1 }
        /^# BEGIN DODO-SSHKEY PVE DATACENTER RULES/ { if (section == "[RULES]") { block = 1; next } }
        /^# END DODO-SSHKEY PVE DATACENTER RULES/ { if (section == "[RULES]") { block = 0; next } }
        block { next }
        /^\[/ { inside = (toupper($1) == section) }
        inside && /^\[/ { print; if (!added) add(); next }
        inside && pattern != "" && $0 ~ pattern { next }
        { print }
        END { if (!added) { print ""; print section; add() } }' "$1" >"$WORK/pve"
    write_file "$1" <"$WORK/pve"
}

configure_pve_firewall() {
    local cluster=/etc/pve/firewall/cluster.fw node=/etc/pve/local/host.fw port ports version tries=0
    if [ "$PLATFORM" != proxmox ] || [ "$DODO_CONFIGURE_PVE_FIREWALL" != 1 ]; then return 0; fi
    if [ ! -d /etc/pve/local ] || ! have_cmd pve-firewall; then
        die "$(t "The Proxmox VE configuration in /etc/pve is not available." "/etc/pve の Proxmox VE 設定を利用できません。" "无法访问 /etc/pve 中的 Proxmox VE 配置。")"
    fi
    mkdir -p /etc/pve/firewall
    # Also the port SSH uses now: with the input policy DROP it would be closed otherwise.
    if [ -z "$SSHD" ]; then die "$(t "No OpenSSH server found." "OpenSSH サーバーが見つかりません。" "没有找到 OpenSSH 服务端。")"; fi
    ports="$({ echo "$DODO_SSH_PORT"; ssh_ports; } | sort -un)"
    version="$(pveversion | sed -n 's|^pve-manager/\([0-9]*\)\.\([0-9]*\).*|\1 \2|p' | awk '{ print $1 * 100 + $2 }')"

    {
        echo "enable: 1"
        echo "ebtables: 1"
        echo "log_ratelimit: enable=1,rate=1/second,burst=5"
        echo "policy_in: DROP"
        echo "policy_out: ACCEPT"
        if [ "${version:-0}" -ge 803 ]; then echo "policy_forward: ACCEPT"; fi
    } >"$WORK/cluster_options"
    {
        echo "# BEGIN DODO-SSHKEY PVE DATACENTER RULES"
        for port in $ports; do
            echo "IN ACCEPT -p tcp -dport $port -log nolog"
        done
        echo "IN Web(ACCEPT) -log nolog"
        echo "IN ACCEPT -p tcp -dport 8006 -log nolog"
        echo "# END DODO-SSHKEY PVE DATACENTER RULES"
    } >"$WORK/cluster_rules"
    {
        echo "enable: 1"
        echo "nosmurfs: 1"
        echo "tcpflags: 0"
        echo "ndp: 1"
        if [ "${version:-0}" -ge 803 ]; then echo "nftables: 0"; fi
        echo "log_level_in: nolog"
        echo "log_level_out: nolog"
        if [ "${version:-0}" -ge 803 ]; then echo "log_level_forward: nolog"; fi
        echo "tcp_flags_log_level: nolog"
        echo "smurf_log_level: nolog"
    } >"$WORK/node_options"

    UNDO=1
    pve_section "$cluster" OPTIONS "$WORK/cluster_options" '^(enable|ebtables|log_ratelimit|policy_in|policy_out|policy_forward):'
    pve_section "$cluster" RULES "$WORK/cluster_rules" ''
    pve_section "$node" OPTIONS "$WORK/node_options" '^(enable|nosmurfs|tcpflags|ndp|nftables|log_level_in|log_level_out|log_level_forward|tcp_flags_log_level|smurf_log_level):'
    pve-firewall compile >/dev/null 2>"$WORK/pve.err" ||
        die "$(t "The Proxmox VE firewall does not accept the rules:" "Proxmox VE ファイアウォールがルールを受け付けません:" "Proxmox VE 防火墙不接受这些规则:") $(last_message "$WORK/pve.err")"
    quiet pve-firewall restart ||
        die "$(t "The Proxmox VE firewall could not be restarted." "Proxmox VE ファイアウォールを再起動できませんでした。" "Proxmox VE 防火墙重启失败。") $(last_message)"
    UNDO=0
    # "enabled/running (pending changes)" means that the rules are not in the kernel yet
    while [ "$tries" -lt 10 ]; do
        if pve-firewall status 2>/dev/null | grep -q 'enabled/running$'; then
            PVE_RESULT="$(t "active" "有効" "已启用")"
            ok "$(t "Proxmox VE firewall" "Proxmox VE ファイアウォール" "Proxmox VE 防火墙"): $PVE_RESULT"
            return 0
        fi
        sleep 2
        tries=$((tries + 1))
    done
    PVE_RESULT="$(t "configured, but not active yet; see: journalctl -u pve-firewall" "設定済みですが、まだ有効になっていません。journalctl -u pve-firewall を確認してください" "已配置，但尚未生效，请查看: journalctl -u pve-firewall")"
    warn "$(t "Proxmox VE firewall" "Proxmox VE ファイアウォール" "Proxmox VE 防火墙"): $PVE_RESULT"
}

# ---------------------------------------------------------------------------------------- fail2ban

write_abuse_reporter() {
    mkdir -p /usr/local/sbin /etc/fail2ban/action.d
    write_file /etc/dodo-sshkey-abuse.conf <<EOF
# Settings of /usr/local/sbin/dodo-fail2ban-abuse-report
ABUSE_REPORT_FROM="root@$({ hostname -f 2>/dev/null || hostname; } | tr -cd 'A-Za-z0-9.-')"
ABUSE_REPORT_CC=""
SPAMHAUS_REPORT_TO="$DODO_SPAMHAUS_REPORT_TO"
ABUSE_REPORT_DRY_RUN="0"
EOF
    write_file /usr/local/sbin/dodo-fail2ban-abuse-report <<'EOF'
#!/bin/sh
# Written by DODO-SSHKEY. fail2ban runs it for every ban: dodo-fail2ban-abuse-report --ip ADDRESS --jail NAME
set -eu

ABUSE_REPORT_FROM="root@$(hostname -f 2>/dev/null || hostname)"
ABUSE_REPORT_CC=""
SPAMHAUS_REPORT_TO=""
ABUSE_REPORT_DRY_RUN=0
if [ -r /etc/dodo-sshkey-abuse.conf ]; then . /etc/dodo-sshkey-abuse.conf; fi

ip=""
jail=sshd
while [ $# -gt 1 ]; do
    case "$1" in
        --ip) ip="$2" ;;
        --jail) jail="$2" ;;
    esac
    shift 2
done
# Only real addresses; 192.0.2.0/24 is for documentation, the installer tests the block with it.
case "$ip" in ''|*[!0-9a-fA-F:.]*|192.0.2.*) exit 0 ;; esac

have_cmd() { command -v "$1" >/dev/null 2>&1; }
note() { if have_cmd logger; then logger -t dodo-fail2ban-abuse-report "$*"; fi; }

# The abuse contact of the network, never the one of a registry such as RIPE or APNIC
abuse_contact() {
    if ! have_cmd whois; then return 0; fi
    if have_cmd timeout; then timeout 20 whois "$ip"; else whois "$ip"; fi 2>/dev/null | awk '
        {
            line = tolower($0)
            if (line !~ /abuse/ || !match(line, /[a-z0-9._%+-]+@[a-z0-9.-]+[.][a-z][a-z]+/)) next
            address = substr(line, RSTART, RLENGTH)
            if (address ~ /@(.*[.])?(ripe|apnic|arin|lacnic|afrinic|iana)[.](net|org)$/) next
            print address
            exit
        }' || true
}

send() {
    if [ -z "$1" ]; then return 0; fi
    if [ "$ABUSE_REPORT_DRY_RUN" = 1 ]; then
        note "dry run: to=$1 ip=$ip jail=$jail"
    elif have_cmd sendmail; then
        {
            printf 'From: %s\nTo: %s\n' "$ABUSE_REPORT_FROM" "$1"
            if [ -n "$ABUSE_REPORT_CC" ]; then printf 'Cc: %s\n' "$ABUSE_REPORT_CC"; fi
            printf 'Subject: %s\nContent-Type: text/plain; charset=UTF-8\n\n%s\n' "$subject" "$body"
        } | sendmail -t
    elif have_cmd mail; then
        printf '%s\n' "$body" | mail -s "$subject" "$1"
    else
        note "no mail program: report about $ip to $1 not sent"
    fi
}

subject="[abuse] SSH brute-force attack from $ip"
body="Hello,

this is an automated report. The address below was banned by fail2ban after
repeated failed SSH logins.

Source IP: $ip
Jail: $jail
Reporting host: $(hostname -f 2>/dev/null || hostname)
Time (UTC): $(date -u '+%Y-%m-%d %H:%M:%S')

Please check this host for brute-force attacks, scanning or a compromise.

Regards,
DODO-SSHKEY fail2ban reporter"

send "$(abuse_contact)"
send "$SPAMHAUS_REPORT_TO"
EOF
    chmod 600 /etc/dodo-sshkey-abuse.conf
    chmod 755 /usr/local/sbin/dodo-fail2ban-abuse-report
    write_file /etc/fail2ban/action.d/dodo-abuse-report.conf <<'EOF'
[Definition]
actionban = /usr/local/sbin/dodo-fail2ban-abuse-report --ip "<ip>" --jail "<name>"
EOF
    chmod 644 /etc/fail2ban/action.d/dodo-abuse-report.conf
}

install_fail2ban() {
    if ! have_cmd fail2ban-client; then
        case "$PKG_MANAGER" in
            dnf|yum)
                # Not the package "fail2ban": it brings firewalld, which starts at the next boot and then
                # only lets port 22 in.
                pkg_install fail2ban-server || { pkg_install epel-release && pkg_install fail2ban-server; } || true
                ;;
            pacman) pkg_install fail2ban python-systemd || true ;;
            *) pkg_install fail2ban || true ;;
        esac
    fi
    if ! have_cmd nft && ! have_cmd iptables; then pkg_install nftables || true; fi
    if [ "$DODO_ENABLE_ABUSE_REPORTS" = 1 ] && ! have_cmd whois; then pkg_install whois || true; fi
    have_cmd fail2ban-client
}

# new_jail ACTION BACKEND LOGFILE PORTS: times are in seconds, versions before 0.10 know no "10m"
new_jail() {
    local filter=sshd
    if [ -f /etc/fail2ban/filter.d/alpine-sshd.conf ]; then filter=alpine-sshd; fi
    {
        echo "# Written by DODO-SSHKEY"
        echo "[sshd]"
        echo "enabled = true"
        echo "port = $4"
        echo "filter = $filter"
        echo "backend = $2"
        if [ -n "$3" ]; then
            echo "logpath = $3"
        else
            echo "journalmatch = _SYSTEMD_UNIT=ssh.service + _SYSTEMD_UNIT=sshd.service + _COMM=sshd + _COMM=sshd-session"
        fi
        echo "# A client offers its keys one after the other: a key that does not fit is no attack"
        echo "ignoreregex = Failed publickey for "
        echo "maxretry = 3"
        echo "findtime = 600"
        echo "bantime = 43200"
        echo "banaction = $1-multiport"
        echo "banaction_allports = $1-allports"
        echo "action = %(action_)s"
        if [ "$DODO_ENABLE_ABUSE_REPORTS" = 1 ]; then echo "         dodo-abuse-report"; fi
        echo
        echo "[recidive]"
        echo "enabled = true"
        echo "backend = auto"
        echo "logpath = /var/log/fail2ban.log"
        echo "maxretry = 5"
        echo "findtime = 86400"
        echo "bantime = 604800"
        echo "banaction = $1-allports"
    } >"$WORK/jail"
}

# Puts the new jail in place and starts fail2ban. Fails if it does not watch SSH afterwards.
start_jail() {
    local address now before=""
    mkdir -p "${JAIL%/*}"
    write_file "$JAIL" <"$WORK/jail"
    chmod 644 "$JAIL"
    if [ -e "$OLD_JAIL" ]; then
        save_file "$OLD_JAIL"
        rm -f "$OLD_JAIL"
    fi
    quiet restart_fail2ban || return 1
    fail2ban_watches_ssh || return 1
    # It also reads the log of the last minutes. Passwords the user mistyped before this run do not count.
    address="$(ssh_connection | awk '{ sub(/^::ffff:/, "", $1); print $1 }')"
    if [ -n "$address" ] && ! fail2ban-client get sshd ignoreip 2>/dev/null | grep -qwF "$address"; then
        quiet fail2ban-client set sshd addignoreip "$address" || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do   # until it has caught up: the number stays the same
            sleep 1
            now="$(fail2ban-client status sshd 2>/dev/null | sed -n 's/.*Total failed://p')"
            if [ "$now" = "$before" ]; then break; fi
            before="$now"
        done
        quiet fail2ban-client set sshd unbanip "$address" || true
        quiet fail2ban-client set sshd delignoreip "$address" || true
    fi
}

restart_fail2ban() {
    if systemd_running; then
        systemctl enable fail2ban || true
        systemctl restart fail2ban
    elif [ -x /etc/init.d/fail2ban ]; then
        if have_cmd rc-update; then rc-update add fail2ban default || true; fi
        if have_cmd chkconfig; then chkconfig fail2ban on || true; fi
        /etc/init.d/fail2ban restart
    else
        fail2ban-client -x start
    fi
}

# Does fail2ban have jails that are not about SSH?
other_jails() {
    fail2ban-client status 2>/dev/null | sed -n 's/.*Jail list://p' | tr -d ' \t' | tr ',' '\n' |
        grep -v '^$' | grep -qvxE 'sshd|sshd-ddos|recidive'
}

stop_fail2ban() {
    if systemd_running; then
        systemctl disable --now fail2ban
    elif [ -x /etc/init.d/fail2ban ]; then
        /etc/init.d/fail2ban stop
        if have_cmd rc-update; then rc-update del fail2ban default || true; fi
        if have_cmd chkconfig; then chkconfig fail2ban off || true; fi
    else
        fail2ban-client stop
    fi
}

fail2ban_watches_ssh() {
    local tries=0
    while [ "$tries" -lt 15 ]; do
        if fail2ban-client status sshd >/dev/null 2>&1; then return 0; fi
        sleep 1
        tries=$((tries + 1))
    done
    return 1
}

# fail2ban_blocks PORT...: bans a documentation address for a moment. Does it really arrive in the firewall,
# and do the rules of the jail cover these ports?
fail2ban_blocks() {
    local address=192.0.2.1 tries=0 result=1 port
    fail2ban-client set sshd banip "$address" >/dev/null 2>&1 || return 1
    while [ "$tries" -lt 5 ] && [ "$result" = 1 ]; do
        sleep 1
        { nft -nn list ruleset; iptables -S; iptables -L -n; } >"$WORK/rules" 2>/dev/null || true
        if grep -qF "$address" "$WORK/rules"; then
            result=0
            for port in "$@"; do
                if ! grep 'dport.*sshd' "$WORK/rules" | grep -qw "$port"; then result=1; fi
            done
        fi
        tries=$((tries + 1))
    done
    fail2ban-client set sshd unbanip "$address" >/dev/null 2>&1 || true
    return "$result"
}

# move_jail "PORT...": fail2ban is not part of this run, but it already watches SSH, so its rules follow the port
move_jail() {
    local ports
    ports="$(echo "$1" | tr ' ' ',')"
    { cat "$JAIL" 2>/dev/null || cat "$OLD_JAIL" 2>/dev/null || printf '# Written by DODO-SSHKEY\n[sshd]\n'; } |
        awk -v ports="$ports" '/^port = / { next } { print } /^\[sshd\]/ { print "port = " ports }' >"$WORK/jail"
    if start_jail; then
        FAIL2BAN_RESULT="$(t "changed to port $ports" "ポート $ports に変更" "已改为端口 $ports")"
        ok "fail2ban: $FAIL2BAN_RESULT"
    else
        FAIL2BAN_RESULT="$(t "does not start; see /var/log/fail2ban.log" "起動しません。/var/log/fail2ban.log を確認してください" "无法启动，请查看 /var/log/fail2ban.log")"
        warn "fail2ban: $FAIL2BAN_RESULT"
    fi
}

setup_fail2ban() {
    local ports="" backend=auto logfile="" file action actions running=0
    if [ "$SSH_IMPL" = openssh ] && [ -n "$SSHD" ]; then
        ports="$(ssh_ports | tr '\n' ' ')"
        ports="${ports% }"
    fi
    if [ "$DODO_ENABLE_FAIL2BAN" != 1 ]; then
        # shellcheck disable=SC2086
        if [ -n "$(unwatched_ports $ports)" ]; then move_jail "$ports"; fi
        return 0
    elif [ "$PLATFORM" = openwrt ]; then
        FAIL2BAN_RESULT="$(t "not available on OpenWrt" "OpenWrt では利用できません" "OpenWrt 不支持")"
        return 0
    elif [ "$SSH_IMPL" = dropbear ]; then
        FAIL2BAN_RESULT="$(t "not set up: this script supports it for OpenSSH only" "未設定: OpenSSH でのみ対応しています" "未配置：仅支持 OpenSSH")"
        return 0
    fi
    if ! install_fail2ban; then
        FAIL2BAN_RESULT="$(t "not installed: the package is not available here" "未導入: パッケージを入手できません" "未安装：无法获取软件包")"
        warn "fail2ban: $FAIL2BAN_RESULT ($(last_message))"
        return 0
    fi

    ports="$(echo "${ports:-22}" | tr ' ' ',')"
    if systemd_running && have_cmd journalctl; then
        backend=systemd
    else
        for file in /var/log/auth.log /var/log/secure /var/log/messages; do
            if [ -f "$file" ]; then logfile="$file"; break; fi
        done
        if [ -z "$logfile" ]; then
            FAIL2BAN_RESULT="$(t "not started: this system writes no SSH log" "未起動: このシステムは SSH のログを記録していません" "未启动：本系统没有 SSH 日志")"
            warn "fail2ban: $FAIL2BAN_RESULT"
            return 0
        fi
    fi
    if [ ! -f /var/log/fail2ban.log ]; then : >/var/log/fail2ban.log; fi
    if [ "$DODO_ENABLE_ABUSE_REPORTS" = 1 ]; then write_abuse_reporter; fi

    # The nftables action of versions before 0.11 needs a table that does not exist by default.
    actions=iptables
    if have_cmd nft && [ -f /etc/fail2ban/action.d/nftables.conf ]; then actions="nftables iptables"; fi
    for action in $actions; do
        if [ "$action" = iptables ] && ! have_cmd iptables; then continue; fi
        new_jail "$action" "$backend" "$logfile" "$ports"
        if ! start_jail; then continue; fi
        running=1
        # shellcheck disable=SC2046
        if fail2ban_blocks $(echo "$ports" | tr ',' ' '); then
            FAIL2BAN_RESULT="$(t "active on port $ports ($action)" "ポート $ports で有効（$action）" "已启用，端口 $ports（$action）")"
            ok "fail2ban: $FAIL2BAN_RESULT"
            return 0
        fi
    done
    if [ "$running" = 1 ]; then
        FAIL2BAN_RESULT="$(t "running, but it does not block addresses on port $ports" "動作していますが、ポート $ports へのアクセスを遮断できません" "正在运行，但无法在端口 $ports 上封禁地址")"
    else
        FAIL2BAN_RESULT="$(t "installed, but it does not start; see /var/log/fail2ban.log" "導入済みですが起動しません。/var/log/fail2ban.log を確認してください" "已安装，但无法启动，请查看 /var/log/fail2ban.log")"
    fi
    warn "fail2ban: $FAIL2BAN_RESULT"
}

# --------------------------------------------------------------------------------- Debian upgrade

debian_sources() {
    local uri=https://deb.debian.org/debian security=https://security.debian.org/debian-security
    if [ "$DODO_DEBIAN13_MIRROR" = cn ]; then
        uri=https://mirrors.aliyun.com/debian
        security=https://mirrors.aliyun.com/debian-security
    fi
    cat <<EOF
# Written by DODO-SSHKEY
Types: deb
URIs: $uri
Suites: $1 $1-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: $security
Suites: $1-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
}

apt_quiet() {
    DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none NEEDRESTART_MODE=l apt-get -y \
        -o DPkg::Lock::Timeout=300 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

# The upgrade itself. It runs in the background with its output in a file, so it survives a lost connection.
run_debian_upgrade() {
    local codename="$1" file
    apt-get update || true
    if [ "$codename" != current ]; then
        apt_quiet install debian-archive-keyring ca-certificates || true
        for file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
            if [ -f "$file" ]; then
                save_file "$file"
                rm -f "$file"
            fi
        done
        file=/etc/apt/sources.list.d/dodo-debian.sources
        debian_sources "$codename" | write_file "$file"
        chmod 644 "$file"
        if ! apt-get -o APT::Update::Error-Mode=any update; then
            echo "The new package sources do not work; restoring the old ones."
            SSH_RUNNING=0
            undo_changes
            apt-get update || true
            return 1
        fi
    fi
    apt_quiet --without-new-pkgs upgrade && apt_quiet dist-upgrade
}

upgrade_debian() {
    local target logfile="/var/log/dodo-debian-upgrade-$STAMP.log" job viewer free result=0 third
    if [ -n "$(check_debian_upgrade)" ]; then die "$(check_debian_upgrade)"; fi
    target="$(debian_target)"
    free="$(df -Pk /var / | awk 'NR > 1 && (min == "" || $4 < min) { min = $4 } END { print int(min / 1024) }')"
    if [ "${target#* }" != current ] && [ "$free" -lt 2500 ]; then
        die "$(t "Not enough disk space: $free MB free, 2500 MB needed." "ディスクの空き容量が不足しています: 空き $free MB、必要 2500 MB。" "磁盘空间不足：剩余 $free MB，需要 2500 MB。")"
    fi
    if [ -n "$(dpkg --audit)" ]; then
        die "$(t "Some packages are only half installed. Run \"dpkg --configure -a\" first." "インストールが完了していないパッケージがあります。先に「dpkg --configure -a」を実行してください。" "有软件包尚未安装完成，请先运行 \"dpkg --configure -a\"。")"
    fi
    third="$(cat /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2>/dev/null |
        sed -n 's|^[^#]*\(https\{0,1\}://[^ ]*\).*|\1|p' | grep -v 'debian\.org\|aliyun\.com/debian' | sort -u | tr '\n' ' ')"

    info "$(t "Log file:" "ログファイル:" "日志文件:") $logfile"
    : >"$logfile"
    (
        trap '' HUP INT
        trap - EXIT
        run_debian_upgrade "${target#* }"
    ) >"$logfile" 2>&1 </dev/null &
    job=$!
    tail -n +1 -f "$logfile" &
    viewer=$!
    wait "$job" || result=$?
    sleep 1
    kill "$viewer" 2>/dev/null || true
    if [ "$result" != 0 ]; then
        die "$(t "The upgrade did not finish. See $logfile" "更新が完了しませんでした。$logfile を確認してください。" "升级未完成，请查看 $logfile")"
    fi

    detect_platform
    ok "$(t "Finished: $OS_NAME. Reboot the server now." "完了しました: $OS_NAME。サーバーを再起動してください。" "已完成：$OS_NAME。请重启服务器。")"
    if [ -n "$third" ] && [ "${target#* }" != current ]; then
        info "$(t "Third-party package sources turned off:" "無効にしたサードパーティのパッケージソース:" "已停用的第三方软件源:") $third"
        info "$(t "Their files:" "元のファイル:" "原文件:") $BACKUP_DIR/etc/apt/sources.list.d"
    fi
    if [ "${target% *}" = 12 ]; then
        info "$(t "For Debian 13, run this script again after the reboot." "Debian 13 へは、再起動後にもう一度実行してください。" "要升到 Debian 13，请在重启后再运行一次本脚本。")"
    fi
}

# ------------------------------------------------------------------------------------------ report

report() {
    local old_ports="$STATE_PORTS" old_passwords="$STATE_PASSWORDS" port tunnels=""
    read_state
    if [ "$SSH_IMPL" = openssh ] && [ -n "$SSHD" ] && [ "$(sshd_effective allowtcpforwarding)" = no ]; then tunnels=0; fi
    echo
    echo "${BOLD}$(t "Result" "結果" "结果")${PLAIN}"
    echo "------------------------------------------------------------"
    if [ -n "$KEY_RESULT" ]; then row "$(t "SSH keys" "SSH 鍵" "SSH key")" "$KEY_RESULT"; fi
    if [ -n "$STATE_PORTS" ]; then row "$(t "SSH port" "SSH ポート" "SSH 端口")" "$(before_after "$old_ports" "$STATE_PORTS")"; fi
    if [ -n "$STATE_PASSWORDS" ]; then
        row "$(t "Password login" "パスワード" "密码登录")" "$(before_after "$(on_off "$old_passwords")" "$(on_off "$STATE_PASSWORDS")")"
    fi
    if [ -n "$tunnels" ]; then row "$(t "Tunnels" "トンネル" "隧道")" "$(on_off 0)"; fi
    if [ -n "$LOGIN_RESULT" ]; then row "$(t "Login test" "ログインテスト" "登录测试")" "$LOGIN_RESULT"; fi
    if [ -n "$PVE_RESULT" ]; then row "$(t "PVE firewall" "PVE-FW" "PVE 防火墙")" "$PVE_RESULT"; fi
    if [ -n "$FAIL2BAN_RESULT" ]; then row fail2ban "$FAIL2BAN_RESULT"; fi
    if [ -d "$BACKUP_DIR" ]; then row "$(t "Backup" "バックアップ" "备份")" "$BACKUP_DIR"; fi
    if [ -n "$STATE_PORTS" ] && [ "$SSH_RUNNING" = 1 ]; then
        port="${STATE_PORTS%% *}"
        case " $STATE_PORTS " in *" $DODO_SSH_PORT "*) port="$DODO_SSH_PORT" ;; esac
        row "$(t "Log in with" "ログイン方法" "登录命令")" "${BOLD}$(login_command "$port")${PLAIN}"
    fi
    if [ -n "$NOTES" ]; then
        echo
        printf '%s' "$NOTES"
    fi
}

main() {
    if [ "$(id -u)" != 0 ]; then
        die "This script must be run as root. / root で実行してください。 / 请用 root 运行。"
    fi
    setup_colors
    start_work
    check_switches
    detect_platform
    setup_ui
    select_language
    if [ "$CAN_PROMPT$DODO_NONINTERACTIVE$DODO_CHECK" = 000 ] && [ -z "$DODO_RESTORE" ]; then
        die "$(t "There is no terminal for the menu. Use ssh -t, or set DODO_NONINTERACTIVE=1 to apply the settings without questions." "メニューを表示する端末がありません。ssh -t を使用するか、DODO_NONINTERACTIVE=1 を指定して確認なしで適用してください。" "没有可以显示菜单的终端。请使用 ssh -t，或设置 DODO_NONINTERACTIVE=1 以不询问的方式应用设置。")"
    fi
    read_state

    if [ "$DODO_CHECK" = 1 ]; then
        check_state
        return
    fi
    if [ "$USE_MENU" = 1 ]; then main_menu; fi
    check_options
    prepare_changes
    echo "${BOLD}$(system_name)${PLAIN}"
    state_line
    echo

    if [ -n "$DODO_RESTORE" ]; then
        restore_run
        report
        return
    fi
    if [ "$DODO_UPGRADE_DEBIAN13" = 1 ]; then
        upgrade_debian
        return
    fi
    if [ "$DODO_INSTALL_KEYS" = 1 ]; then download_keys; fi
    if [ "$DODO_INSTALL_KEYS$DODO_DISABLE_PASSWORD_LOGIN$DODO_CHANGE_SSH_PORT$DODO_DISABLE_TCP_FORWARDING" != 0000 ]; then
        if [ "$SSH_IMPL" = dropbear ]; then setup_dropbear; else setup_openssh; fi
    fi
    configure_pve_firewall
    setup_fail2ban
    report
}

# The keyboard is read from /dev/tty. stdin can be this very script ("curl ... | sh"): keep other programs off it.
main "$@" </dev/null
