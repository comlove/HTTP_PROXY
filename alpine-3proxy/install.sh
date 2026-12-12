#!/bin/sh
set -eu
umask 077
PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"
export PATH

NEW=''
BUILD_DIR=''
APT_UPDATED=0
SERVICE_MODE='direct'

cleanup() {
    [ -n "$NEW" ] && rm -f "$NEW" || true
    [ -n "$BUILD_DIR" ] && rm -rf "$BUILD_DIR" || true
}
trap cleanup EXIT INT TERM

fail() { printf '错误：%s\n' "$*" >&2; exit 1; }

ip_ok() {
    [ -n "${1:-}" ] || return 1
    awk -v s="$1" 'BEGIN {
        n = split(s, a, ".")
        if (n != 4) exit 1
        for (i = 1; i <= 4; i++) {
            if (a[i] !~ /^[0-9]+$/ || length(a[i]) > 3 || (a[i] + 0) > 255) exit 1
        }
        exit 0
    }'
}

whitelist_ok() {
    [ -n "${1:-}" ] || return 1
    awk -v s="$1" 'BEGIN {
        if (s == "*") exit 0
        n = split(s, a, ",")
        if (n < 1) exit 1
        for (i = 1; i <= n; i++) {
            k = split(a[i], b, "/")
            if (k < 1 || k > 2) exit 1
            if (k == 2 && (b[2] !~ /^[0-9]+$/ || length(b[2]) > 2 || (b[2] + 0) > 32)) exit 1
            if (split(b[1], c, ".") != 4) exit 1
            for (j = 1; j <= 4; j++) {
                if (c[j] !~ /^[0-9]+$/ || length(c[j]) > 3 || (c[j] + 0) > 255) exit 1
            }
        }
        exit 0
    }'
}

port_ok() {
    [ -n "${1:-}" ] || return 1
    awk -v p="$1" 'BEGIN {
        if (p !~ /^[0-9]+$/ || length(p) > 5 || (p + 0) < 1 || (p + 0) > 65535) exit 1
        exit 0
    }'
}

random_text() {
    LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c "$1" || true
}

detect_os() {
    if [ -r /etc/os-release ]; then
        os_name=$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | head -n 1 | tr -d "\"'")
        if [ -n "$os_name" ]; then
            printf '%s\n' "$os_name"
            return 0
        fi
    fi
    if [ -r /etc/alpine-release ]; then
        printf 'Alpine Linux %s\n' "$(cat /etc/alpine-release)"
        return 0
    fi
    if [ -r /etc/redhat-release ]; then
        cat /etc/redhat-release
        return 0
    fi
    if [ -r /etc/debian_version ]; then
        printf 'Debian %s\n' "$(cat /etc/debian_version)"
        return 0
    fi
    uname -sr 2>/dev/null || printf 'Linux\n'
}

is_container() {
    if [ -f /.dockerenv ] || [ -f /run/.containerenv ] || [ -d /proc/vz ]; then
        return 0
    fi
    if [ -r /proc/1/cgroup ] && grep -Eq '(docker|kubepods|lxc|containerd|podman|libpod)' /proc/1/cgroup 2>/dev/null; then
        return 0
    fi
    if [ -r /proc/1/environ ] && tr '\0' '\n' < /proc/1/environ 2>/dev/null | grep -q '^container='; then
        return 0
    fi
    return 1
}

detect_pkg_mgr() {
    for pm in apk apt-get dnf yum pacman zypper xbps-install; do
        if command -v "$pm" >/dev/null 2>&1; then
            printf '%s\n' "$pm"
            return 0
        fi
    done
    printf 'none\n'
}

detect_init_sys() {
    if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && systemctl show-environment >/dev/null 2>&1; then
        printf 'systemd\n'
        return 0
    fi
    if command -v rc-service >/dev/null 2>&1 && [ -f /run/openrc/softlevel ]; then
        printf 'openrc\n'
        return 0
    fi
    printf 'direct\n'
}

find_3proxy() {
    if command -v 3proxy >/dev/null 2>&1; then
        command -v 3proxy
        return 0
    fi
    for p in /usr/local/bin/3proxy /usr/bin/3proxy /bin/3proxy /usr/sbin/3proxy /sbin/3proxy; do
        if [ -x "$p" ]; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

apt_update_once() {
    if [ "$APT_UPDATED" = 0 ]; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq </dev/null || true
        APT_UPDATED=1
    fi
}

has_ca_certs() {
    for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem /etc/ssl/cert.pem; do
        if [ -s "$f" ]; then
            return 0
        fi
    done
    return 1
}

install_base_deps() {
    need_curl=0
    need_ca=0
    need_awk=0
    command -v curl >/dev/null 2>&1 || need_curl=1
    has_ca_certs || need_ca=1
    command -v awk >/dev/null 2>&1 || need_awk=1
    if [ "$need_curl" = 0 ] && [ "$need_ca" = 0 ] && [ "$need_awk" = 0 ]; then
        return 0
    fi
    case "$PKG_MGR" in
        apk)
            apk add --no-cache curl ca-certificates </dev/null
            ;;
        apt-get)
            apt_update_once
            pkgs=''
            [ "$need_curl" = 1 ] && pkgs="$pkgs curl"
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs mawk"
            # shellcheck disable=SC2086
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs </dev/null
            ;;
        dnf)
            pkgs=''
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs gawk"
            if [ "$need_curl" = 1 ]; then
                pkgs="$pkgs curl"
                # shellcheck disable=SC2086
                dnf install -y $pkgs </dev/null || dnf install -y --allowerasing $pkgs </dev/null
            elif [ -n "$pkgs" ]; then
                # shellcheck disable=SC2086
                dnf install -y $pkgs </dev/null
            fi
            ;;
        yum)
            pkgs=''
            [ "$need_curl" = 1 ] && pkgs="$pkgs curl"
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs gawk"
            # shellcheck disable=SC2086
            yum install -y $pkgs </dev/null
            ;;
        pacman)
            pkgs=''
            [ "$need_curl" = 1 ] && pkgs="$pkgs curl"
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs gawk"
            # shellcheck disable=SC2086
            pacman -Sy --noconfirm --needed $pkgs </dev/null
            ;;
        zypper)
            pkgs=''
            [ "$need_curl" = 1 ] && pkgs="$pkgs curl"
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs gawk"
            # shellcheck disable=SC2086
            zypper --non-interactive install $pkgs </dev/null
            ;;
        xbps-install)
            pkgs=''
            [ "$need_curl" = 1 ] && pkgs="$pkgs curl"
            [ "$need_ca" = 1 ] && pkgs="$pkgs ca-certificates"
            [ "$need_awk" = 1 ] && pkgs="$pkgs gawk"
            # shellcheck disable=SC2086
            xbps-install -Sy $pkgs </dev/null
            ;;
        none)
            ;;
    esac
}

http_get() {
    url=$1
    if command -v curl >/dev/null 2>&1; then
        curl -4 -fsSL --noproxy '*' --connect-timeout 5 --max-time 15 "$url" 2>/dev/null
        return $?
    fi
    if command -v wget >/dev/null 2>&1; then
        wget -4 -qO- --no-proxy -T 15 "$url" 2>/dev/null
        return $?
    fi
    return 1
}

http_download() {
    url=$1
    out=$2
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --noproxy '*' --connect-timeout 10 --max-time 120 "$url" -o "$out"
        return $?
    fi
    if command -v wget >/dev/null 2>&1; then
        wget -qO "$out" --no-proxy -T 120 "$url"
        return $?
    fi
    return 1
}

install_build_deps() {
    need_cc=0
    need_make=0
    need_tar=0
    need_gzip=0
    (command -v gcc >/dev/null 2>&1 || command -v cc >/dev/null 2>&1) || need_cc=1
    command -v make >/dev/null 2>&1 || need_make=1
    command -v tar >/dev/null 2>&1 || need_tar=1
    command -v gzip >/dev/null 2>&1 || need_gzip=1
    if [ "$need_cc" = 0 ] && [ "$need_make" = 0 ] && [ "$need_tar" = 0 ] && [ "$need_gzip" = 0 ]; then
        return 0
    fi
    case "$PKG_MGR" in
        apk)
            apk add --no-cache build-base tar gzip </dev/null
            ;;
        apt-get)
            apt_update_once
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends gcc libc6-dev make tar gzip </dev/null
            ;;
        dnf)
            dnf install -y gcc make tar gzip </dev/null
            ;;
        yum)
            yum install -y gcc make tar gzip </dev/null
            ;;
        pacman)
            pacman -Sy --noconfirm --needed gcc make tar gzip </dev/null
            ;;
        zypper)
            zypper --non-interactive install gcc make tar gzip </dev/null
            ;;
        xbps-install)
            xbps-install -Sy gcc make tar gzip </dev/null
            ;;
        none)
            ;;
    esac
}

build_3proxy_from_source() {
    printf '软件源未提供 3proxy，尝试从官方源码编译安装...\n'
    install_build_deps || true
    (command -v gcc >/dev/null 2>&1 || command -v cc >/dev/null 2>&1) || fail '缺少 C 编译器 (gcc/cc)，无法编译 3proxy'
    command -v make >/dev/null 2>&1 || fail '缺少 make，无法编译 3proxy'
    command -v tar >/dev/null 2>&1 || fail '缺少 tar，无法解压 3proxy 源码'

    ver=${PROXY_3PROXY_VERSION:-}
    if [ -z "$ver" ]; then
        latest=$(http_get 'https://api.github.com/repos/3proxy/3proxy/releases/latest' | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1 || true)
        if printf '%s' "$latest" | grep -Eq '^[0-9]+(\.[0-9]+)+$'; then
            ver=$latest
        else
            ver='0.9.5'
        fi
    fi

    BUILD_DIR=$(mktemp -d /tmp/3proxy-build.XXXXXX)
    tarball="$BUILD_DIR/3proxy.tar.gz"
    url="https://github.com/3proxy/3proxy/archive/refs/tags/${ver}.tar.gz"
    printf '下载 3proxy %s 源码...\n' "$ver"
    if ! http_download "$url" "$tarball"; then
        if [ "$ver" != '0.9.5' ]; then
            ver='0.9.5'
            url="https://github.com/3proxy/3proxy/archive/refs/tags/${ver}.tar.gz"
            printf '回退下载 3proxy %s 源码...\n' "$ver"
            http_download "$url" "$tarball" || fail '3proxy 源码下载失败，请检查网络连接'
        else
            fail '3proxy 源码下载失败，请检查网络连接'
        fi
    fi

    tar -xzf "$tarball" -C "$BUILD_DIR" || fail '3proxy 源码解压失败'
    src_dir=''
    for d in "$BUILD_DIR"/3proxy-*; do
        if [ -f "$d/Makefile.Linux" ]; then
            src_dir=$d
            break
        fi
    done
    [ -n "$src_dir" ] || fail '未在源码包中找到 Makefile.Linux'

    cc_bin='gcc'
    command -v gcc >/dev/null 2>&1 || cc_bin='cc'
    printf '正在编译 3proxy...\n'
    (
        cd "$src_dir"
        ln -sf Makefile.Linux Makefile
        make -f Makefile.Linux CC="$cc_bin" </dev/null || true
    )

    built_bin=''
    for candidate in "$src_dir/bin/3proxy" "$src_dir/src/3proxy"; do
        if [ -x "$candidate" ]; then
            built_bin=$candidate
            break
        fi
    done
    [ -n "$built_bin" ] || fail '3proxy 源码编译失败'

    mkdir -p /usr/local/bin
    cp "$built_bin" /usr/local/bin/3proxy
    chmod 755 /usr/local/bin/3proxy
    rm -rf "$BUILD_DIR"
    BUILD_DIR=''
}

install_3proxy() {
    if find_3proxy >/dev/null 2>&1; then
        return 0
    fi
    case "$PKG_MGR" in
        apk)
            if ! apk add --no-cache 3proxy </dev/null; then
                printf '常规仓库无可用包，尝试 edge/testing（不永久修改仓库配置）。\n'
                apk add --no-cache --repository https://dl-cdn.alpinelinux.org/alpine/edge/testing 3proxy </dev/null || true
            fi
            ;;
        apt-get)
            apt_update_once
            DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends 3proxy </dev/null || true
            ;;
        dnf)
            if ! dnf install -y 3proxy </dev/null; then
                dnf install -y epel-release </dev/null || true
                dnf install -y 3proxy </dev/null || true
            fi
            ;;
        yum)
            if ! yum install -y 3proxy </dev/null; then
                yum install -y epel-release </dev/null || true
                yum install -y 3proxy </dev/null || true
            fi
            ;;
        pacman)
            pacman -Sy --noconfirm --needed 3proxy </dev/null || true
            ;;
        zypper)
            zypper --non-interactive install 3proxy </dev/null || true
            ;;
        xbps-install)
            xbps-install -Sy 3proxy </dev/null || true
            ;;
        none)
            ;;
    esac
    if ! find_3proxy >/dev/null 2>&1; then
        build_3proxy_from_source
    fi
}

get_3proxy_pids() {
    if [ -d /proc ]; then
        for p in /proc/[0-9]*; do
            [ -r "$p/comm" ] || continue
            if [ "$(cat "$p/comm" 2>/dev/null || true)" = "3proxy" ]; then
                printf '%s\n' "${p#/proc/}"
            fi
        done
        return 0
    fi
    if command -v pidof >/dev/null 2>&1; then
        pidof 3proxy 2>/dev/null | tr ' ' '\n' | awk 'NF'
        return 0
    fi
    if command -v pgrep >/dev/null 2>&1; then
        pgrep -x 3proxy 2>/dev/null || true
        return 0
    fi
    return 0
}

is_3proxy_running() {
    [ -n "$(get_3proxy_pids)" ]
}

stop_3proxy() {
    if [ "$INIT_SYS" = systemd ]; then
        systemctl stop 3proxy 2>/dev/null || true
    elif [ "$INIT_SYS" = openrc ] && [ -x /etc/init.d/3proxy ]; then
        rc-service 3proxy stop 2>/dev/null || true
    elif [ -x /etc/init.d/3proxy ]; then
        /etc/init.d/3proxy stop 2>/dev/null || true
    fi

    pids=$(get_3proxy_pids)
    if [ -n "$pids" ]; then
        for pid in $pids; do
            kill -TERM "$pid" 2>/dev/null || true
        done
    fi

    i=0
    while [ "$i" -lt 5 ]; do
        if ! is_3proxy_running; then
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

is_port_listening() {
    port=$1
    if command -v ss >/dev/null 2>&1; then
        ss_out=$(ss -lntp 2>/dev/null || ss -lnt 2>/dev/null || true)
        if [ -n "$ss_out" ]; then
            if printf '%s\n' "$ss_out" | grep -q 'users:'; then
                printf '%s\n' "$ss_out" | awk -v p=":$port" '($4 ~ (p "$") || $5 ~ (p "$")) && /3proxy/ {ok=1} END {exit !ok}' && return 0
            else
                printf '%s\n' "$ss_out" | awk -v p=":$port" '($4 ~ (p "$") || $5 ~ (p "$")) {ok=1} END {exit !ok}' && return 0
            fi
        fi
    fi
    if command -v netstat >/dev/null 2>&1; then
        ns_out=$(netstat -lntp 2>/dev/null || netstat -lnt 2>/dev/null || true)
        if [ -n "$ns_out" ]; then
            if printf '%s\n' "$ns_out" | awk -v p=":$port" '$4 ~ (p "$") && $6 == "LISTEN" && $7 ~ /3proxy/ {ok=1} END {exit !ok}'; then
                return 0
            fi
            if printf '%s\n' "$ns_out" | awk -v p=":$port" '$4 ~ (p "$") && $6 == "LISTEN" && ($7 == "" || $7 == "-") {ok=1} END {exit !ok}'; then
                return 0
            fi
        fi
    fi
    if [ -r /proc/net/tcp ]; then
        hex_port=$(awk -v p="$port" 'BEGIN { printf "%04X", p + 0 }')
        awk -v hp="$hex_port" 'NR > 1 {
            n = split($2, a, ":")
            if (n == 2 && toupper(a[2]) == hp && $4 == "0A") { ok = 1 }
        } END { exit !ok }' /proc/net/tcp && return 0
    fi
    return 1
}

show_listen_info() {
    port=$1
    if command -v ss >/dev/null 2>&1; then
        ss_line=$(ss -lntp 2>/dev/null | awk -v p=":$port" '($4 ~ (p "$") || $5 ~ (p "$"))' || true)
        if [ -n "$ss_line" ]; then
            printf '%s\n' "$ss_line"
            return 0
        fi
    fi
    if command -v netstat >/dev/null 2>&1; then
        ns_line=$(netstat -lntp 2>/dev/null | awk -v p=":$port" '$4 ~ (p "$") && $6 == "LISTEN"' || true)
        if [ -n "$ns_line" ]; then
            printf '%s\n' "$ns_line"
            return 0
        fi
    fi
    pids=$(get_3proxy_pids | tr '\n' ' ')
    printf 'tcp LISTEN 0.0.0.0:%s (3proxy pid: %s)\n' "$port" "${pids:-unknown}"
}

start_3proxy() {
    if [ "$INIT_SYS" = systemd ] && [ "${PROXY_NO_SERVICE:-0}" != 1 ]; then
        cat > /etc/systemd/system/3proxy.service <<SVCEOF
[Unit]
Description=3proxy HTTP Proxy Server (Managed by linux-3proxy)
After=network-online.target
Wants=network-online.target

[Service]
Type=forking
ExecStart=$BIN_3PROXY $CFG
Restart=on-failure
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
SVCEOF
        chmod 644 /etc/systemd/system/3proxy.service
        systemctl daemon-reload 2>/dev/null || true
        systemctl enable 3proxy >/dev/null 2>&1 || true
        if systemctl restart 3proxy 2>/dev/null; then
            SERVICE_MODE='systemd'
            return 0
        fi
        printf '警告：systemd 启动失败，自动回退为直接守护进程模式。\n'
    elif [ "$INIT_SYS" = openrc ] && [ "${PROXY_NO_SERVICE:-0}" != 1 ]; then
        cat > /etc/init.d/3proxy <<ORCEOF
#!/sbin/openrc-run
# Managed by linux-3proxy
name="3proxy"
description="3proxy HTTP Proxy Server"

depend() {
    need net
    after firewall
}

start() {
    ebegin "Starting 3proxy"
    "$BIN_3PROXY" "$CFG"
    eend \$?
}

stop() {
    ebegin "Stopping 3proxy"
    for p in /proc/[0-9]*; do
        [ -r "\$p/comm" ] || continue
        if [ "\$(cat "\$p/comm" 2>/dev/null || true)" = "3proxy" ]; then
            kill -TERM "\${p#/proc/}" 2>/dev/null || true
        fi
    done
    eend 0
}
ORCEOF
        chmod 755 /etc/init.d/3proxy
        if command -v rc-update >/dev/null 2>&1; then
            rc-update add 3proxy default >/dev/null 2>&1 || true
        fi
        if rc-service 3proxy restart 2>/dev/null; then
            SERVICE_MODE='openrc'
            return 0
        fi
        printf '警告：OpenRC 启动失败，自动回退为直接守护进程模式。\n'
    fi

    SERVICE_MODE='direct'
    "$BIN_3PROXY" "$CFG"
}

detect_public_ip() {
    for ep in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
        candidate=$(http_get "$ep" | tr -d ' \t\r\n' || true)
        if ip_ok "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

[ "$(uname -s 2>/dev/null || true)" = Linux ] || fail '仅支持 Linux 系统'
[ "$(id -u)" = 0 ] || fail '请使用 root 运行'

OS_NAME=$(detect_os)
PKG_MGR=$(detect_pkg_mgr)
INIT_SYS=$(detect_init_sys)
if is_container; then
    ENV_TYPE='容器'
else
    ENV_TYPE='主机/VPS'
fi

printf '\n=== 3proxy 一键安装配置工具 V5.0 全 Linux 通用 HTTP 全自动 ===\n'
printf '系统: %s | 环境: %s | 包管理器: %s | 服务管理: %s\n' "$OS_NAME" "$ENV_TYPE" "$PKG_MGR" "$INIT_SYS"

install_base_deps
command -v awk >/dev/null 2>&1 || fail '找不到 awk 命令'
install_3proxy
BIN_3PROXY=$(find_3proxy) || fail '找不到 3proxy 命令'
printf '[OK] 依赖安装 (%s)\n' "$BIN_3PROXY"

SERVICE=proxy
PROTOCOL=http
CURL_PROTOCOL=http
OPERATION=HTTP,HTTP_CONNECT
PORT=${PROXY_PORT:-45955}
port_ok "$PORT" || fail 'PROXY_PORT 必须为 1-65535 的整数'
EXTERNAL_PORT=${PROXY_EXTERNAL_PORT:-$PORT}
port_ok "$EXTERNAL_PORT" || fail 'PROXY_EXTERNAL_PORT 必须为 1-65535 的整数'

IPS=${PROXY_WHITELIST:-*}
if [ -z "${PROXY_WHITELIST+x}" ] && [ -f /etc/3proxy/3proxy.cfg ]; then
    OLD_IPS=$(awk '/^allow [^ ]+ [^ ]+ \* \* (HTTP,HTTP_CONNECT|CONNECT)$/ {n++; v=$3} END {if(n==1) print v}' /etc/3proxy/3proxy.cfg)
    if [ -n "$OLD_IPS" ]; then IPS=$OLD_IPS; fi
fi
whitelist_ok "$IPS" || fail 'PROXY_WHITELIST 格式错误'

ENTRY_IP=${PROXY_ENTRY_IP:-}
if [ -n "$ENTRY_IP" ]; then ip_ok "$ENTRY_IP" || fail 'PROXY_ENTRY_IP 必须为有效IPv4'; fi
if [ "$IPS" = '*' ]; then
    printf '警告：不限制来源IP，仅使用账号密码；建议通过 PROXY_WHITELIST 或服务商防火墙限制来源。\n'
fi

CFG=/etc/3proxy/3proxy.cfg
mkdir -p /etc/3proxy /root/3proxy-logs
chmod 700 /etc/3proxy /root/3proxy-logs

# 重复执行时，优先沿用本工具生成的凭证，避免已有客户端失效。
USER_NAME=''
PASS=''
if [ -f "$CFG" ] && (grep -qx '# Managed by linux-3proxy' "$CFG" || grep -qx '# Managed by alpine-3proxy' "$CFG"); then
    OLD_CREDENTIALS=$(awk '/^users [A-Za-z0-9]+:CL:[A-Za-z0-9]+$/ {n++; v=$2} END {if(n==1) print v}' "$CFG")
    if [ -n "$OLD_CREDENTIALS" ]; then
        USER_NAME=${OLD_CREDENTIALS%%:*}
        PASS=${OLD_CREDENTIALS##*:}
    fi
fi
if [ "${#USER_NAME}" != 20 ] || [ "${#PASS}" != 32 ]; then
    USER_NAME=$(random_text 20)
    PASS=$(random_text 32)
fi
[ "${#USER_NAME}" = 20 ] && [ "${#PASS}" = 32 ] || fail '随机凭证生成失败'

EXIT_IP=$(detect_public_ip || true)
printf '公网出口IP: %s\n' "${EXIT_IP:-未知}"
ENTRY_IP=${ENTRY_IP:-${EXIT_IP:-YOUR_SERVER_IP}}

NEW=$(mktemp /etc/3proxy/.3proxy.cfg.XXXXXX)
cat > "$NEW" <<CFGEOF
# Managed by linux-3proxy
daemon
maxconn 64
nscache 4096
timeouts 1 5 30 60 180 1800 15 60
log /root/3proxy-logs/access.log D
rotate 3
auth strong
users $USER_NAME:CL:$PASS
deny * * 0.0.0.0/8,10.0.0.0/8,100.64.0.0/10,127.0.0.0/8,169.254.0.0/16,172.16.0.0/12,192.168.0.0/16,198.18.0.0/15,224.0.0.0/4,240.0.0.0/4
allow $USER_NAME $IPS * * $OPERATION
deny *
$SERVICE -4 -p$PORT -i0.0.0.0
CFGEOF
chmod 600 "$NEW"

BACKUP=''
if [ -f "$CFG" ]; then
    BACKUP=$(mktemp /etc/3proxy/3proxy.cfg.bak.XXXXXX)
    cp "$CFG" "$BACKUP"
    chmod 600 "$BACKUP"
    printf '旧配置备份: %s\n' "$BACKUP"
fi

WAS_RUNNING=0
if is_3proxy_running; then
    WAS_RUNNING=1
    stop_3proxy || fail '旧进程未停止，请检查服务管理器'
fi

mv -f "$NEW" "$CFG"
NEW=''

started=0
if start_3proxy; then
    sleep 2
    if is_3proxy_running && is_port_listening "$PORT"; then
        started=1
    fi
fi

if [ "$started" = 0 ]; then
    stop_3proxy || true
    if [ -n "$BACKUP" ]; then
        cp "$BACKUP" "$CFG"
        if [ "$WAS_RUNNING" = 1 ]; then
            sleep 1
            start_3proxy || true
        fi
    else
        rm -f "$CFG"
    fi
    fail '新配置未通过进程/端口检测；已尝试恢复旧配置。请检查日志与端口占用'
fi

printf '\n[OK] 3proxy 进程与监听端口\n'
show_listen_info "$PORT"

if [ "$IPS" = '*' ]; then
    if command -v curl >/dev/null 2>&1; then
        TEST_IP=''
        for ep in https://api.ipify.org https://ifconfig.me/ip; do
            TEST_IP=$(curl -4 -fsS --noproxy '' --proxy "$CURL_PROTOCOL://127.0.0.1:$PORT" --proxy-user "$USER_NAME:$PASS" --connect-timeout 5 --max-time 15 "$ep" 2>/dev/null | tr -d ' \t\r\n' || true)
            if ip_ok "$TEST_IP"; then
                break
            fi
            TEST_IP=''
        done
        if [ -n "$TEST_IP" ]; then
            printf '[OK] 内部代理出口IP: %s\n' "$TEST_IP"
        else
            printf '警告：内部代理请求失败，请检查日志。\n'
        fi
    else
        printf '提示：未安装 curl，跳过内部代理自测。\n'
    fi
else
    printf '已启用白名单，跳过本地测试；请从授权来源测试。\n'
fi

printf '\n================================\n代理配置信息\n================================\n'
printf '系统: %s (%s)\n启动方式: %s\n协议: %s\n公网入口IP: %s\n公网出口IP: %s\n内部端口: %s\n外部端口: %s\n账号: %s\n密码: %s\n来源限制: %s\n' \
    "$OS_NAME" "$ENV_TYPE" "$SERVICE_MODE" "$PROTOCOL" "$ENTRY_IP" "${EXIT_IP:-未知}" "$PORT" "$EXTERNAL_PORT" "$USER_NAME" "$PASS" "$IPS"
printf '\n代理链接:\n%s://%s:%s@%s:%s\n' "$PROTOCOL" "$USER_NAME" "$PASS" "$ENTRY_IP" "$EXTERNAL_PORT"
printf '\nAdsPower导入格式（需选择对应协议）:\n%s:%s:%s:%s\n' "$ENTRY_IP" "$EXTERNAL_PORT" "$USER_NAME" "$PASS"
printf '\n外部Curl测试命令:\n'
printf "curl --noproxy '' --proxy '%s://%s:%s' --proxy-user '%s:%s' --connect-timeout 10 --max-time 20 https://api.ipify.org\n" "$CURL_PROTOCOL" "$ENTRY_IP" "$EXTERNAL_PORT" "$USER_NAME" "$PASS"

if [ -r /sys/fs/cgroup/memory.current ]; then
    awk '{printf "容器当前内存使用: %.2f MiB\n", $1/1048576}' /sys/fs/cgroup/memory.current
elif [ -r /sys/fs/cgroup/memory/memory.usage_in_bytes ]; then
    awk '{printf "容器当前内存使用: %.2f MiB\n", $1/1048576}' /sys/fs/cgroup/memory/memory.usage_in_bytes
fi
MAIN_PID=$(get_3proxy_pids | head -n 1 || true)
if [ -n "$MAIN_PID" ] && [ -r "/proc/$MAIN_PID/status" ]; then
    awk '/^VmRSS:/ {printf "3proxy 进程内存占用: %.2f MiB\n", $2/1024}' "/proc/$MAIN_PID/status"
fi

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'; then
    printf '\n提示：检测到 UFW 防火墙已启用，如需放行端口请执行：ufw allow %s/tcp\n' "$PORT"
elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    printf '\n提示：检测到 firewalld 防火墙已启用，如需放行端口请执行：firewall-cmd --permanent --add-port=%s/tcp && firewall-cmd --reload\n' "$PORT"
fi

printf '\nNAT 容器请在服务商面板设置 TCP 映射：外部 %s -> 内部 %s\n' "$EXTERNAL_PORT" "$PORT"
printf '若公网入口与出口不同，请将上方入口IP替换成面板提供的实际入口IP。\n内部测试不代表公网可达；请从其他机器验证。\n'
case "$SERVICE_MODE" in
    systemd)
        printf '已配置 systemd 开机自启（管理命令：systemctl status|restart|stop 3proxy）。\n'
        ;;
    openrc)
        printf '已配置 OpenRC 开机自启（管理命令：rc-service 3proxy status|restart|stop）。\n'
        ;;
    *)
        printf '当前为容器/无服务管理器模式，未配置开机自启（手动启动：%s %s）。\n' "$BIN_3PROXY" "$CFG"
        ;;
esac
printf '配置和备份包含明文密码，请妥善保管。\n'
