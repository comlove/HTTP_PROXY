# alpine-3proxy — V4.0 HTTP 全自动版

适用于 Alpine Linux VPS / NAT 容器。固定 HTTP 代理、TCP 45955，无交互、无需 Git、Docker 或 systemd。自动安装依赖、生成随机20位账号和32位密码、启动并检查代理，输出 HTTP 链接、AdsPower 格式及 curl 测试命令。

## 一键安装

上传本项目到公开 GitHub 仓库后，替换 YOUR_USERNAME：

```sh
apk add --no-cache curl && curl -fsSL https://raw.githubusercontent.com/YOUR_USERNAME/alpine-3proxy/main/install.sh -o /tmp/install.sh && sh /tmp/install.sh
```

推荐先检查下载的脚本。也可直接以 root 执行 `sh install.sh`，不需要交互终端。

全新安装默认不限制来源 IP，仅使用随机账号密码。建议在服务商防火墙限制来源，或通过环境变量无交互地指定白名单和实际公网入口：

```sh
PROXY_WHITELIST='203.0.113.10,198.51.100.0/24' PROXY_ENTRY_IP='192.0.2.10' sh /tmp/install.sh
```

上述为示例 IP，请替换为真实地址。未指定入口 IP 时，脚本以探测到的出口 IP 作为暂定入口。NAT 容器的公网入口可能不同，须在服务商面板设置 TCP 45955 -> 45955 映射并从外部测试。

## 重复安装

自动备份原配置并重启 3proxy，不询问确认。已由 V4.0 生成的有效凭证默认保留；较早版本或其他配置会生成新凭证。旧版或本版符合标准格式的单条来源 ACL 默认保留，可显式设置 PROXY_WHITELIST 覆盖。其他自定义 ACL/服务不保证保留，请先备份并核对。脚本不修改防火墙，也不配置开机自启。备份与配置含明文密码，请勿分享。

## 管理

```sh
pidof 3proxy
netstat -lntp
cat /etc/3proxy/3proxy.cfg
ls -lh /root/3proxy-logs/
tail -n 30 /root/3proxy-logs/access.log*
pkill -x 3proxy
3proxy /etc/3proxy/3proxy.cfg
```

最后两条分别停止和启动。HTTP 代理的客户端到代理连接默认不加密，建议在可信网络中使用并限制来源。ACL 拒绝常见 IPv4 内网目标，但不能替代网络层隔离。

优先使用 Alpine 系统仓库的 3proxy；失败时尝试 edge/testing，不永久修改仓库配置。stable 与 edge 可能不兼容，不要强制覆盖系统库。低内存容器需要实际测试负载。

上游文档：https://3proxy.org/doc/man3/3proxy.cfg.3.html

测试状态：已进行 shell 语法检查，未在真实 Alpine 容器执行安装或公网验证。
