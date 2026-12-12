# linux-3proxy (alpine-3proxy) — V5.0 全 Linux 通用 HTTP 全自动版

适用于所有常见 Linux 发行版与容器环境（Alpine、Debian、Ubuntu、CentOS、RHEL、Rocky、AlmaLinux、Fedora、Amazon Linux、Arch、openSUSE、Void，以及 Docker / LXC / OpenVZ / NAT 容器与 WSL）。

默认 HTTP 代理、TCP `45955`（可通过环境变量自定义），纯 POSIX `#!/bin/sh` 编写，无交互、无需 Git、不强依赖 systemd / netstat / pidof / pkill。自动识别包管理器安装 3proxy，若软件源未提供则自动从官方 GitHub 源码编译安装；生成随机 20 位账号与 32 位密码，自动适配 systemd / OpenRC / 容器直接守护进程模式，启动并校验端口监听，输出 HTTP 链接、AdsPower 格式及 curl 测试命令。

## 一键安装

上传本项目到公开 GitHub 仓库后，替换 `YOUR_USERNAME`：

```sh
# 通用（已安装 curl 时）
curl -fsSL https://raw.githubusercontent.com/YOUR_USERNAME/alpine-3proxy/main/install.sh -o /tmp/install.sh && sh /tmp/install.sh

# 若系统只有 wget
wget -qO /tmp/install.sh https://raw.githubusercontent.com/YOUR_USERNAME/alpine-3proxy/main/install.sh && sh /tmp/install.sh

# Alpine 极简容器（尚未安装 curl 时）
apk add --no-cache curl && curl -fsSL https://raw.githubusercontent.com/YOUR_USERNAME/alpine-3proxy/main/install.sh -o /tmp/install.sh && sh /tmp/install.sh
```

推荐先检查下载的脚本。也可直接以 root 执行 `sh install.sh`，不需要交互终端，且支持 `curl ... | sh` 管道方式运行。

## 可选环境变量

全新安装默认监听 TCP `45955` 且不限制来源 IP，仅使用随机账号密码。可通过环境变量无交互地自定义：

| 变量 | 说明 | 默认值 |
| --- | --- | --- |
| `PROXY_WHITELIST` | 允许访问的来源 IP/CIDR（逗号分隔） | `*`（重装时默认保留旧配置白名单） |
| `PROXY_ENTRY_IP` | 公网入口 IPv4（NAT 容器/转发场景） | 自动探测出口 IP |
| `PROXY_PORT` | 内部监听端口（1-65535） | `45955` |
| `PROXY_EXTERNAL_PORT` | 外部映射端口（用于输出连接信息） | 同 `PROXY_PORT` |
| `PROXY_NO_SERVICE` | 设为 `1` 时跳过 systemd/OpenRC，强制直接守护进程运行 | `0` |
| `PROXY_3PROXY_VERSION` | 源码编译回退时指定的 3proxy 版本号 | 自动获取最新稳定版（回退 `0.9.5`） |

示例：

```sh
PROXY_WHITELIST='203.0.113.10,198.51.100.0/24' PROXY_ENTRY_IP='192.0.2.10' PROXY_PORT=45955 PROXY_EXTERNAL_PORT=45955 sh /tmp/install.sh
```

上述为示例 IP，请替换为真实地址。NAT 容器的公网入口与端口可能不同，须在服务商面板设置 TCP 映射并从外部测试。

## 兼容性与自动降级机制

- **发行版与包管理器**：自动检测 `apk`、`apt-get`、`dnf`、`yum`、`pacman`、`zypper`、`xbps-install` 及无包管理器环境；RHEL/Rocky/Alma/CentOS 自动尝试 EPEL；Alpine 常规源不可用时临时尝试 `edge/testing`（不永久修改源配置）。
- **通用源码编译回退**：若发行版仓库未提供 `3proxy`（如 Arch、openSUSE、老版本或精简镜像），自动安装编译依赖并从官方 GitHub 源码编译安装至 `/usr/local/bin/3proxy`（兼容 glibc/musl 与 x86_64/arm64 等架构）。
- **无外部工具依赖的进程与端口检测**：优先读取 Linux `/proc` 定位进程（不依赖 `pidof`/`pkill`）；端口检测依次兼容 `ss`、`netstat` 与内核 `/proc/net/tcp`。
- **服务与容器自适应**：
  - 完整 VPS（已运行 systemd / OpenRC）：自动配置服务并开启开机自启；
  - 容器 / 无 init 环境（Docker / LXC / NAT 容器 / WSL）：自动以 `3proxy` 守护进程模式直接启动，不强依赖 systemd。

## 重复安装

自动备份原配置并重启 3proxy，不询问确认。已由本工具（含旧版 `alpine-3proxy`）生成的有效凭证默认保留；其他自定义配置会生成新凭证。符合标准格式的单条来源 ACL 默认保留，可显式设置 `PROXY_WHITELIST` 覆盖。若新配置启动或端口检测失败，会自动回滚旧配置。脚本不会自动修改防火墙规则（如检测到 `ufw`/`firewalld` 启用会给出放行命令提示）。

## 管理

```sh
# systemd 主机（Debian/Ubuntu/CentOS/Rocky/Fedora/Arch/openSUSE 等）
systemctl status 3proxy
systemctl restart 3proxy
systemctl stop 3proxy

# OpenRC 主机（Alpine VPS）
rc-service 3proxy status
rc-service 3proxy restart
rc-service 3proxy stop

# 容器 / 直接运行模式
ss -lntp || netstat -lntp
cat /etc/3proxy/3proxy.cfg
ls -lh /root/3proxy-logs/
tail -n 30 /root/3proxy-logs/access.log*
killall 3proxy 2>/dev/null || pkill -x 3proxy
3proxy /etc/3proxy/3proxy.cfg
```

HTTP 代理的客户端到代理连接默认不加密，建议在可信网络中使用并限制来源 IP。ACL 默认拒绝常见 IPv4 内网目标，但不能替代网络层隔离。配置与备份包含明文密码，请妥善保管。

上游文档：https://3proxy.org/doc/man3/3proxy.cfg.3.html
