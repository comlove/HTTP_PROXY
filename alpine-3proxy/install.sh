#!/bin/sh
set -eu
umask 077
fail() { printf '错误：%s\n' "$*" >&2; exit 1; }
ip_ok() { awk -v s="$1" 'BEGIN { n=split(s,a,"."); if(n!=4) exit 1; for(i=1;i<=4;i++) if(a[i]!~/^[0-9]+$/ || length(a[i])>3 || a[i]>255) exit 1; exit 0 }'; }
whitelist_ok() { awk -v s="$1" 'BEGIN {if(s=="*") exit 0; n=split(s,a,","); for(i=1;i<=n;i++){k=split(a[i],b,"/"); if(k>2 || (k==2 && (b[2]!~/^[0-9]+$/ || b[2]>32))) exit 1; if(split(b[1],c,".")!=4) exit 1; for(j=1;j<=4;j++) if(c[j]!~/^[0-9]+$/ || length(c[j])>3 || c[j]>255) exit 1} exit 0}'; }
random_text() { tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }
[ "$(id -u)" = 0 ] || fail '请使用 root 运行'
[ -f /etc/alpine-release ] && command -v apk >/dev/null 2>&1 || fail '仅支持 Alpine Linux'
printf '\n=== 3proxy 一键安装配置工具 V4.0 HTTP 全自动 ===\n'
apk add --no-cache curl ca-certificates
if ! command -v 3proxy >/dev/null 2>&1; then
    if ! apk add --no-cache 3proxy; then
        printf '常规仓库无可用包，尝试 edge/testing（不永久修改仓库配置）。\n'
        apk add --no-cache --repository https://dl-cdn.alpinelinux.org/alpine/edge/testing 3proxy || fail '3proxy 安装失败，请检查 Alpine 版本和软件仓库'
    fi
fi
command -v 3proxy >/dev/null 2>&1 || fail '找不到 3proxy 命令'
printf '[OK] 依赖安装\n'
SERVICE=proxy
PROTOCOL=http
CURL_PROTOCOL=http
OPERATION=HTTP,HTTP_CONNECT
PORT=45955
EXTERNAL_PORT=45955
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
if [ -f "$CFG" ] && grep -qx '# Managed by alpine-3proxy' "$CFG"; then
    OLD_CREDENTIALS=$(awk '/^users [A-Za-z0-9]+:CL:[A-Za-z0-9]+$/ {n++; v=$2} END {if(n==1) print v}' "$CFG")
    if [ -n "$OLD_CREDENTIALS" ]; then
        USER_NAME=${OLD_CREDENTIALS%%:*}
        PASS=${OLD_CREDENTIALS##*:}
    fi
fi
if [ "${#USER_NAME}" != 20 ] || [ "${#PASS}" != 32 ]; then
    USER_NAME=$(random_text 20); PASS=$(random_text 32)
fi
[ "${#USER_NAME}" = 20 ] && [ "${#PASS}" = 32 ] || fail '随机凭证生成失败'
EXIT_IP=$(curl -4 -fsS --noproxy '*' --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)
ip_ok "$EXIT_IP" || EXIT_IP=''
printf '公网出口IP: %s\n' "${EXIT_IP:-未知}"
ENTRY_IP=${ENTRY_IP:-${EXIT_IP:-YOUR_SERVER_IP}}
NEW=$(mktemp /etc/3proxy/.3proxy.cfg.XXXXXX)
trap 'rm -f "$NEW"' EXIT
cat > "$NEW" <<CFGEOF
# Managed by alpine-3proxy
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
if [ -f "$CFG" ]; then BACKUP=$(mktemp /etc/3proxy/3proxy.cfg.bak.XXXXXX); cp "$CFG" "$BACKUP"; chmod 600 "$BACKUP"; printf '旧配置备份: %s\n' "$BACKUP"; fi
WAS_RUNNING=0
if pidof 3proxy >/dev/null 2>&1; then WAS_RUNNING=1; pkill -x 3proxy || true; sleep 1; fi
if pidof 3proxy >/dev/null 2>&1; then fail '旧进程未停止，请检查服务管理器'; fi
mv -f "$NEW" "$CFG"
started=0
if 3proxy "$CFG"; then
    sleep 2
    if pidof 3proxy >/dev/null 2>&1 && netstat -lntp 2>/dev/null | awk -v p=":$PORT" '$4 ~ (p "$") && $6 == "LISTEN" && $7 ~ /3proxy/ {ok=1} END {exit !ok}'; then started=1; fi
fi
if [ "$started" = 0 ]; then
    pkill -x 3proxy 2>/dev/null || true
    if [ -n "$BACKUP" ]; then cp "$BACKUP" "$CFG"; if [ "$WAS_RUNNING" = 1 ]; then sleep 1; 3proxy "$CFG" || true; fi; else rm -f "$CFG"; fi
    fail '新配置未通过进程/端口检测；已尝试恢复旧配置。请检查日志与端口占用'
fi
printf '\n[OK] 3proxy 进程与监听端口\n'
netstat -lntp 2>/dev/null | awk -v p=":$PORT" '$4 ~ (p "$") && $6 == "LISTEN"'
if [ "$IPS" = '*' ]; then
    if TEST_IP=$(curl -4 -fsS --noproxy '' --proxy "$CURL_PROTOCOL://127.0.0.1:$PORT" --proxy-user "$USER_NAME:$PASS" --connect-timeout 5 --max-time 15 https://api.ipify.org); then
        printf '[OK] 内部代理出口IP: %s\n' "$TEST_IP"
    else printf '警告：内部代理请求失败，请检查日志。\n'; fi
else printf '已启用白名单，跳过本地测试；请从授权来源测试。\n'; fi
printf '\n================================\n代理配置信息\n================================\n'
printf '协议: %s\n公网入口IP: %s\n公网出口IP: %s\n内部端口: %s\n外部端口: %s\n账号: %s\n密码: %s\n来源限制: %s\n' "$PROTOCOL" "$ENTRY_IP" "${EXIT_IP:-未知}" "$PORT" "$EXTERNAL_PORT" "$USER_NAME" "$PASS" "$IPS"
printf '\n代理链接:\n%s://%s:%s@%s:%s\n' "$PROTOCOL" "$USER_NAME" "$PASS" "$ENTRY_IP" "$EXTERNAL_PORT"
printf '\nAdsPower导入格式（需选择对应协议）:\n%s:%s:%s:%s\n' "$ENTRY_IP" "$EXTERNAL_PORT" "$USER_NAME" "$PASS"
printf '\n外部Curl测试命令:\n'
printf "curl --noproxy '' --proxy '%s://%s:%s' --proxy-user '%s:%s' --connect-timeout 10 --max-time 20 https://api.ipify.org\n" "$CURL_PROTOCOL" "$ENTRY_IP" "$EXTERNAL_PORT" "$USER_NAME" "$PASS"
if [ -f /sys/fs/cgroup/memory.current ]; then awk '{printf "容器当前内存使用: %.2f MiB\n",$1/1048576}' /sys/fs/cgroup/memory.current; fi
printf '\nNAT 容器请在服务商面板设置 TCP 映射：外部 %s -> 内部 %s\n' "$EXTERNAL_PORT" "$PORT"
printf '若公网入口与出口不同，请将上方入口IP替换成面板提供的实际入口IP。\n内部测试不代表公网可达；请从其他机器验证。\n本脚本未配置开机自启。配置和备份包含明文密码，请妥善保管。\n'
