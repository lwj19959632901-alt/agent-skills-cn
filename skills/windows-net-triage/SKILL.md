---
name: windows-net-triage
display_name: Windows 网络排查
display_name_en: Windows Network Triage
description: Windows 网络故障分层排查与逐项修复。覆盖 DNS（解析失败/被劫持/过慢/无服务器）、DHCP（APIPA 169.254、租约过期、无网关）、hosts 文件、Winsock LSP 协议栈与第三方 provider、系统代理（WinINET/WinHTTP/PAC/环境变量/TUN 虚拟网卡）、链路与连通性、TLS 中间人。当用户反映"电脑上不了网""有些网站打不开""DNS 报错""代理没生效""装完 VPN/加速器/安全软件后网络坏了""间歇断网""应用报证书错误"时使用：先用只读诊断脚本一次性拿到五层证据与分级结论，再按破坏面从小到大逐项修复并复验。触发词：网络排查、上不了网、断网、DNS 解析失败、DHCP 获取不到 IP、169.254、hosts、LSP、Winsock、系统代理、代理没生效、证书错误、net triage。
description_zh: 面向 Windows 的网故障分层排查与定向修复技能。一次只读取证，按「网卡/链路 → DHCP → DNS → 代理 → TLS」的顺序采集证据，输出 FAIL/WARN/INFO/PASS 四级结论和机器可读的 JSON 报告；再用 11 个最小破坏面的修复动作（清缓存、改 DNS、续租、还原 hosts、重置 Winsock/IP、开关系统代理、重启网卡等）逐项处置，默认只演练不改动，写入前自动备份、非管理员直接拒绝执行，重置类动作明确提示需重启。适用于"电脑上不了网""某些网站打不开""DNS 报错""代理没生效""装完 VPN 或安全软件后网络异常""间歇性断网""应用报证书错误"等场景。
description_en: Layered network troubleshooting and targeted repair for Windows. Read-only evidence collection in strict order (adapter/link, DHCP, DNS, hosts, Winsock LSP, proxy, TLS), producing severity-ranked findings plus a machine-readable JSON report, followed by eleven minimal-blast-radius repair actions that are dry-run by default, always backed up, and refused without elevation. Use for no internet access, some sites failing to load, DNS errors, proxy not taking effect, broken networking after installing a VPN or security suite, intermittent drops, and certificate errors.
version: "1.1.0"
agent_created: true
---

# Windows 网络分层排查

## 核心原则

1. **先诊断，后动手**。诊断脚本是只读的，一次采集全部五层证据，避免"边猜边改"把现场搞乱。
2. **按破坏面从小到大修**：`flushdns < restartdns < setdns < renewdhcp < proxy-on/resetproxy < flusharp < restartadapter < resetwinsock ≈ resetip`。直接从重置开始是外行做法。
3. **一次只改一层，改完立刻复验**。连改三层就无法归因，也无法回滚。
4. **每步可回滚**。修复脚本默认 dry-run，写操作前先落备份；重置类动作必须提前告知"需要重启 + 会清掉什么"。

## 执行流程

### 1. 采集证据

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\Invoke-NetTriage.ps1"
```

无需管理员。输出两块：

- 控制台：`FAIL/WARN/INFO/PASS` 分级 findings，每条带 `code` 和 `fix`
- JSON：`%LOCALAPPDATA%\net-triage\triage-<时间戳>.json`（纯 ASCII，可直接 `ConvertFrom-Json` 或 Python `json.load`）

JSON 里除 findings 外还有 `layers.*` 原始证据（每个适配器的 DHCP 租约、每台 DNS 的实测耗时与应答、hosts 逐行内容、Winsock 目录条目与链路长度、代理三个层级的配置、TCP 探测与 TLS 证书链）以及 `top_actions`（按严重度去重后的建议动作序列）。

参数：`-TimeoutMs`（单次探测超时，默认 3000）、`-DnsTestDomains`（自定义解析探针）、`-SkipTls`、`-NoConnectivity`（只查配置不测联网）。

### 2. 定位到具体一层

严格按这个顺序读结论，**前一层坏了，后面全是误报**：

```
adapter(链路) → dhcp(IP/网关) → dns → proxy → tls → 应用层
```

用 findings 里的 `code` 查 `references/diagnosis-matrix.md`：那里有每个 code 的含义、常见真因、建议 fix、"别做什么"，以及组合信号的解读。

### 3. 向用户复述结论

中文、分层、带证据，四段式：

1. **现象**：确认用户报的问题在证据里怎么体现
2. **定位**：哪一层、哪条证据（IP / DNS 应答 / 端口 / 证书颁发者）
3. **结论**：是链路问题、软件配置问题，还是代理策略问题
4. **处置**：要跑哪些命令、是否需要管理员、是否需要重启、有没有副作用

不要罗列全部 INFO，只讲判断链。

### 4. 修复

先 dry-run，把要执行的操作给用户看，确认后再 `-Yes`：

```powershell
# 看计划（不改任何东西）
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\Repair-NetIssue.ps1" -Fix flushdns,renewdhcp -Adapter WLAN

# 真正执行
powershell -NoProfile -ExecutionPolicy Bypass -File "<skill_dir>\scripts\Repair-NetIssue.ps1" -Fix flushdns,renewdhcp -Adapter WLAN -Yes
```

- `-Fix` 用逗号分隔多个动作，按给定顺序执行
- `-Adapter`：`Get-NetAdapter` 里的别名（如 `WLAN`、`以太网`）；`restartadapter` 必填
- `-DnsServers`：`setdns` 用，默认 `223.5.5.5,119.29.29.29`
- `-ProxyServer`：`proxy-on` 用，默认 `127.0.0.1:7890`
- `-Full`：`renewdhcp` 先 release（只在确实拿到 169.254 时用）
- `-ClearEnv`：`resetproxy` 同时清 `*_PROXY` 环境变量

**管理员边界**：`setdns`、`renewdhcp`、`clearhosts`、`resetwinsock`、`resetip`、`resetproxy`、`proxy-on`、`restartadapter`、`restartdns`、`flusharp` 需要提升权限。当前会话非管理员时脚本会直接返回 `FAIL: elevation required`（退出码 2/3），此时告知用户"以管理员身份打开 PowerShell 再跑"，不要试图绕过 UAC。

各动作的机制、风险、手动等价操作和回滚方法见 `references/fixes.md`。

### 5. 复验

改完重跑诊断，对比：

- 目标 `FAIL` 是否消失
- `ACTIONS` 是否变短
- 有没有引入新的 `WARN`（比如设了公共 DNS 后内网域名解析不了）

`resetwinsock` / `resetip` **必须先重启再复验**，重启前的结果没有意义。

## 关键陷阱（最容易误判的几条）

| 现象 | 真相 |
|---|---|
| 所有域名解析成 `198.18.x.x` | TUN fake-ip 模式（mihomo/Clash/sing-box/FlClash），正常。诊断已标 `DNS_FAKEIP`，不要报成劫持 |
| `NlaSvc` 显示 Stopped | 触发器启动服务，空闲即停，只算 WARN，不要改成自动 |
| 两个默认路由（一个指向 TUN） | TUN 模式的正常形态，不要删路由 |
| 工具沙箱连不上 `127.0.0.1` 的代理端口 | 沙箱限制。代理死活以脚本的 `tcp_open` / `connect_ok` 为准，别用 curl 下结论 |
| 只有浏览器不行 / 只有命令行不行 | 代理分层不一致（WinINET vs WinHTTP vs 环境变量），查 `PROXY_ENV_ONLY` / `PROXY_WINHTTP_ON` |
| 应用报证书错误 | `TLS_INTERCEPTED`，是代理根证书没装或杀软 SSL 扫描，不是 DNS |
| hosts 里有一堆条目 | 可能是用户自己的开发/内网配置，删除前必须逐条确认 |
| 同一 Wi-Fi 有多个 profile（如 `xxx` 和 `xxx 2`），关联成功却拿不到 IP / `169.254` | 重复自动连接与 MAC 随机化不一致扰乱路由器 DHCP；看 `WLAN_DUP_PROFILE`，换热点做跨网络对照，确认后删多余 profile 并重启路由器。**勿因此重置本机 Winsock/IP 栈** |

## 边界

- 只读取证、只改网络配置。不碰用户文件，不动防火墙规则，不卸载软件。
- 需要改动 hosts、重置 Winsock/TCP 栈、关闭全局代理这类有副作用的动作，先说明后果再执行。
- 链路层故障（网线、AP、VLAN、路由器 DHCP 池、宽带欠费）软件层解决不了，直说结论并给出下一步，不要用重置动作拖延。

## 资源

- `scripts/Invoke-NetTriage.ps1` — 只读五层诊断，输出分级 findings + ASCII JSON
- `scripts/Repair-NetIssue.ps1` — 单层定向修复，默认 dry-run，强制备份
- `references/diagnosis-matrix.md` — 症状 → 层 的对照、全部 code 判据、组合信号
- `references/fixes.md` — 每个修复动作的机制/风险/手动等价/回滚 + 切网 A/B 测试纪律 + 常见环境专属坑
- `references/local-lessons.md` — 实战复盘沉淀台账（记录可复用经验及其固化位置，防市场更新覆盖后重放）
