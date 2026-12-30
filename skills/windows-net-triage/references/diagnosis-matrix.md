# 判据矩阵

## 症状 → 先查哪层

| 用户描述 | 起手动作 | 大概率层 |
|---|---|---|
| 完全上不了网，右下角有叹号 | 诊断全跑，先看 findings 里的 adapter/dhcp | 链路 / DHCP |
| Wi-Fi 已连接/密码验证通过但"无 Internet"或拿到 169.254 | 看 APIPA + WLAN_DUP_PROFILE，并查 WLAN/DHCP 日志（是否卡在 DHCP 申请） | DHCP（先区分本机侧还是路由器侧） |
| 网页打不开但 QQ / 微信能上 | 看 dns + hosts + proxy，测 223.5.5.5:443 | DNS / hosts |
| 浏览器能上网，命令行 / pip / npm / git 不行 | 看 proxy.winhttp + proxy.env | 代理分层不一致 |
| 装了 VPN / 加速器 / 安全软件后网络坏了 | 看 winsock.layered + non_system_dll + tls | LSP / 中间人 |
| 时好时坏、间歇断网 | 看 dhcp lease + EGRESS_FLAKY + MULTI route | 链路 / 租约 |
| 只有某些域名打不开 | 看 hosts 条目 + DNS_RESOLVE_PARTIAL | hosts / DNS 污染 |
| 网速正常但打开网页要等很久 | 看 DNS_SLOW + PROXY_DEAD | DNS 慢 / 代理探测超时 |
| 应用报证书错误 / CERT_* | 看 TLS_INTERCEPTED | TLS 中间人 |

## 判定顺序（前一层坏，后面全是误报）

```
adapter(链路) → dhcp(IP/网关) → dns → proxy → tls → 应用
```

链路层不通时不要碰 DNS 和代理设置：那只会把事情搞得更难复原。

## findings code 全表

| code | 层 | 含义 | 常见真因 | 建议 fix | 别做什么 |
|---|---|---|---|---|---|
| `NO_ADAPTER` | adapter | 没有启用 IP 的适配器 | 网卡禁用 / 驱动丢失 / 飞行模式 | `restartadapter` | 别去改 DNS |
| `APIPA` | dhcp | 拿到 169.254.x.x | 路由器 DHCP 关了、同 SSID 重复 profile 扰乱租约、路由器 DHCP 租约卡死/接入控制拦截、VLAN 隔离 | 先查 `WLAN_DUP_PROFILE` 并做跨网络对照（见组合信号），再 `renewdhcp` | 别手动配静态 IP 掩盖问题；热点能拿 IP 时别 `resetwinsock` / `resetip` |
| `WLAN_DUP_PROFILE` | wlan | 同一 SSID 存了多个配置文件 | 重复添加 Wi-Fi、部分配置开了 MAC 随机化而主配置没开，多个自动连接互相抢线 | 经用户确认后 `netsh wlan delete profile name="<多余profile>"`（保留主配置），必要时重启路由器清租约 | 别未经确认自动删；别误删正在使用的主 profile |
| `NO_DHCP_SERVER` | dhcp | 开了 DHCP 但没有租约服务器 | 静态配置残留、DHCP 服务异常 | `renewdhcp` | — |
| `LEASE_EXPIRED` | dhcp | 租约已过期 | 长时间休眠、路由器重启 | `renewdhcp -Full` | — |
| `STATIC_NO_GATEWAY` | dhcp | 静态 IP 无网关 | 手动配置漏填 | 手动补网关 | 别 resetip，会清掉静态配置 |
| `NO_GATEWAY` | route | 有 IP 无默认网关 | DHCP 只发了 IP | 检查路由器配置 | — |
| `DANGLING_DEFAULT_ROUTE` | route | 默认路由指向 Down 的接口 | 代理/VPN 异常退出、虚拟网卡残留 | `resetip` 或禁用虚拟网卡 | 别直接删 WLAN 的路由 |
| `SVC_DNSCACHE` / `SVC_DHCP` / `SVC_BFE` | service | 核心服务没跑 | 优化软件"精简"、组策略 | `restartdns` / 手动启动 | 先查是谁停的 |
| `SVC_NLASVC` | service | NLA 未运行 | 触发器启动服务空闲即停 | 无需处理（仅 WARN） | 别把它设成自动启动 |
| `FIREWALL_OFF_ALL` | firewall | 三个配置文件全关 | 安全软件接管 / 被人为关闭 | 确认是否有第三方防火墙 | 别在没确认前打开，可能断共享 |
| `DNS_FAKEIP` | dns | 所有域名都回 198.18.x.x | TUN 模式的 fake-ip（mihomo/Clash/sing-box） | 无需处理 | **不要当 DNS 劫持处理** |
| `DNS_HIJACK_NXDOMAIN` | dns | 不存在的域名被解析出 IP | 运营商劫持、企业网关、广告 DNS | `setdns` | — |
| `DNS_RESOLVE_ALL_FAIL` | dns | 系统解析全失败 | DNS 服务器不可达、NRPT 策略、hosts 首个条目错误 | `flushdns` → `setdns` | 先别 resetwinsock |
| `DNS_RESOLVE_PARTIAL` | dns | 部分域名失败 | DNS 污染、分域解析、上游抖动 | `flushdns`，必要时 `setdns` | — |
| `DNS_SLOW` | dns | >1.5s | 上游远、DNS over 代理、单服务器 | `setdns`（223.5.5.5 / 119.29.29.29） | — |
| `NO_DNS_SERVER` | dns | Up 接口上没有 DNS | 手动清空了 DNS | `setdns` | — |
| `HOSTS_SUSPICIOUS` | hosts | 敏感域名被指到非环回地址 | 破解软件、去广告工具、恶意软件 | `clearhosts` 后按需重加 | 别直接清空用户自己的开发条目 |
| `HOSTS_ENTRIES` | hosts | 有 N 条生效条目 | 开发 / 内网 / 破解 | 逐条与用户确认 | 静默删除 |
| `HOSTS_BOM` | hosts | 文件带 BOM | 用记事本 UTF-8 存过 | `clearhosts` 或另存为 ANSI | — |
| `LSP_PRESENT` | winsock | 协议链 >1 层（LSP） | 老式防火墙/VPN、家长控制、adware | `resetwinsock`（需重启） | 别在用户还要用该 VPN 时静默重置 |
| `WINSOCK_3RD_PARTY` | winsock | 目录里有非 System32 的 DLL | 安全套件、Npcap、加速器 | `resetwinsock` | 同上 |
| `WINSOCK_CLEAN` | winsock | 目录干净 | — | 无需处理 | — |
| `PROXY_WININET_ON` | proxy | 系统代理开着 | Clash/FlClash 系统代理、公司 PAC | `resetproxy` 或改端口 | 别在代理其实正常时关掉它 |
| `PROXY_WINHTTP_ON` | proxy | WinHTTP 代理开着 | `netsh winhttp set proxy` 遗留 | `resetproxy` | — |
| `PROXY_DEAD` | proxy | 配了代理但端口没人监听 | 代理进程没起、端口改了 | `resetproxy` 或 `proxy-on -ProxyServer <正确端口>` | 别只删注册表了事，要告诉用户代理客户端状态 |
| `PROXY_CONNECT_DENIED` | proxy | 端口通但 CONNECT 被拒 | 订阅过期、规则 reject、需要认证 | 回代理客户端检查 | 别去改 DNS |
| `PROXY_ENV_ONLY` | proxy | 只有环境变量，系统代理关着 | 之前手工设过 `HTTPS_PROXY` | `resetproxy -ClearEnv` 或补齐系统代理 | 会造成"浏览器好用命令行不好用"的假象 |
| `PROXY_LISTENER_IDLE` | proxy | 代理在跑但没接进系统 | 客户端开着但系统代理/TUN 都关 | `proxy-on` | — |
| `TUN_PRESENT` | proxy | 存在 TUN 虚拟网卡 | Clash/FlClash TUN、WireGuard、Tailscale | 仅提示 | 别删虚拟网卡，除非确认不用 |
| `GATEWAY_UNREACHABLE` | link | ping 不到默认网关 | 网线/AP/VLAN/路由器 | `restartadapter`，仍不行就是物理层 | 别在这层折腾软件 |
| `NO_EGRESS` | connectivity | 三个 TCP 探测全失败 | 上游断、路由黑洞、防火墙全阻断 | `resetip`，再查上游 | — |
| `EGRESS_PARTIAL` | connectivity | 裸 IP 不通但域名通 | 透明代理、只允许域名分流 | 无（属正常策略） | 别重置网络 |
| `EGRESS_FLAKY` | connectivity | 部分目标不通 | 选择性封锁、DNS 污染、链路抖动 | 看具体目标 | — |
| `CAPTIVE_PORTAL` | connectivity | NCSI 返回 200 但内容不对 | 酒店/机场认证页、DNS 劫持 | 打开浏览器走认证页 | 别重置网络 |
| `TLS_INTERCEPTED` | tls | 证书链本地不可信 | 代理软件 MITM 但根证书没装、杀软 SSL 扫描 | 装根证书或关 SSL 扫描 | 别删证书，会连带影响企业环境 |

## 组合信号

| 组合 | 结论 |
|---|---|
| `APIPA` + `GATEWAY_UNREACHABLE` | 链路层：先解决 Wi-Fi/网线/路由器，软件层动什么都没用 |
| `PROXY_DEAD` + `DNS_RESOLVE_ALL_FAIL` | DNS 请求被送进一个死代理，代理修好后 DNS 自动恢复 |
| `LSP_PRESENT` + `NO_EGRESS` | LSP 劫持后链路全断，`resetwinsock` + 重启是不多数的正解 |
| `DNS_FAKEIP` + `TUN_PRESENT` | 一切正常，属 TUN 模式；只报现象不报故障 |
| `PROXY_ENV_ONLY` + 命令行超时 | 环境变量指到已停的代理，清环境变量即可 |
| `TLS_INTERCEPTED` + 只有部分应用报错 | 该应用用独立证书库（如 Java/Python），不吃系统根证书 |
| `APIPA` / Wi-Fi 关联成功无 IP + 切到手机热点秒拿 IP 且 HTTPS 200 | 本机网卡、DHCP 客户端与协议栈正常，问题在路由器不给该客户端发 IP：查重复 profile、路由器 MAC 过滤/接入控制/黑名单、DHCP 租约卡死（重启路由器清租约验证）。**不要重置本机网络设置 / Winsock / IP 栈** |
| `DNS_RESOLVE_ALL_FAIL` + 适配器 DNS 被指向 TUN 网关内网地址（如 `10.x.x.x`）且全部查询超时，但裸 IP `223.5.5.5:443` 通 | VPN 客户端 TUN 组件半启动（已改写 DNS 但上游 fake-ip 解析尚未就绪）：优先重连/重启 VPN 客户端让它完整重建，别直接 `setdns` 当成普通 DNS 劫持乱改 |
