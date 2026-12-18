---
name: wifi-latency-triage
description: Windows 家庭网络慢/抖/跳 ping 的分层诊断优化技能。当网络已连接但卡顿、延迟高、周期性跳 ping、测速不达标、疑似代理/TUN/DNS/路由器瓶颈时使用。触发词：网好卡、跳ping、延迟高、Wi-Fi慢、网络优化、bufferbloat、代理拖慢、DNS慢；英文 laggy network, ping spikes, high latency, slow Wi-Fi, network optimization, proxy slowdown, slow DNS。流程：先只读采集和拓扑确认，再按无线射频或全链路分支诊断，最后经用户确认做最小修改并同口径复测。与断网急救类技能互补：能上网但体验差时用本技能。
agent_created: true
---

# Wi-Fi Latency Triage（Windows 网络慢/抖分层诊断）

## Overview

对「能上网但慢/抖」的 Windows 家庭网络做分层诊断：核心层始终加载，射频深查和全链路模块按需加载，避免全量清单臃肿。所有命令只读采集优先，修改必须经用户确认。

## 与断网急救类技能的边界

- 完全断网 / 连不上 / 无 Internet → 用断网急救类技能（如 windows-network-rescue）。
- 已连接但慢、卡、周期性跳 ping、测速不达标 → 用本技能。

## 核心原则（始终生效）

1. **先查后改**：诊断阶段只读采集，严禁擅自修改网卡、MTU、TCP 参数、DNS、代理或路由器配置。
2. **严格顺序执行**：所有延迟/吞吐测试一项一项跑，禁止并行，避免互相干扰导致数据失真。
3. **隔离无线最后一跳**：把「设备↔网关」无线质量与「宽带出口/VPN/代理 TUN/DNS」剥离；禁止用公网测速或公网 ping 代替无线质量判断。
4. **盯长尾不盯平均**：高频低间隔采样抓 max 和 stddev，不看信号格数和 1s 平均值。
5. **最小改动**：不动无关配置；2.4GHz 挂大量 IoT 且无严重问题时不改其信道。
6. **同口径复测**：改完用完全相同的命令和参数重测，出前后对比表。

## 第 0 步：先收集拓扑（必做，不可跳过）

向用户确认或从只读命令推断：
- 光猫 → 路由器 → 设备的连接方式（有线/无线、几级路由）；
- 路由器型号、宽带签约速率；
- 是否开代理/TUN（sing-box/Clash/Surge 等）、组网工具（Tailscale 等）；
- 是否方便动光猫。

缺拓扑时不要凭空假设，先问清再诊断。

## 第 1 步：最小公共采集（只读，顺序执行）

```powershell
# 无线状态：频段/信道/信号/协商速率
netsh wlan show interfaces
# 周边频谱：邻居信道/信号
netsh wlan show networks mode=bssid
# 接口 MTU 与错包
netsh interface ipv4 show subinterfaces
Get-NetAdapterStatistics
# 网关与路由
ipconfig
route print
# 代理/TUN 检测
netsh winhttp show proxy
Get-NetAdapter   # 找 TUN/虚拟网卡
# DNS 配置
Get-DnsClientServerAddress
```

高频小包压测：~100ms 间隔 ping 网关 40 次，统计 avg/max/stddev（完整脚本见 `references/wireless-rf.md` 第 2 节）。
满载大包（验证 1500 MTU 不分片）：`ping -f -l 1472 -n 10 <网关IP>`

`netsh wlan` 不报告信道宽度；需要宽度时看路由器后台，或由协商速率反推（详见 `references/wireless-rf.md` 第 1 节）。

TUN 型 VPN 会改变所有公网测试的含义。`Get-NetAdapter` 里出现隧道网卡且它持有默认路由时，做全链路测试前先读 `references/full-path.md` 第 0 节。

## 分诊门：判断瓶颈在哪一段

- 网关 ping 的 max/stddev 大、信号/协商速率差、信道撞车 → **无线段**，加载 `references/wireless-rf.md`。
- 网关 ping 干净但公网慢/DNS 慢/测速不达标/疑似代理 → **全链路**，加载 `references/full-path.md`。
- 不确定 → 先补全链路里的网关 vs 公网对比，再定分支。

只加载命中的模块，不要两个都读。

## 收尾层（共享，始终生效）

### 最小修改
- 先解释四要素：改什么 / 为什么 / 预期解决什么指标 / 哪些保持不动。
- 区分必改项 / 可选项 / 不动项（如稳定的 2.4GHz IoT 网络）。
- 需登录路由器后台或改本机配置时，**先让用户确认再动手**；改后等重连稳定。
- **断网预警**：改 IPv6/静态 IP/信道/代理前，提醒可能短暂断网、与 AI 失联；给出精确到菜单路径和参数值的手动步骤 + 回退方法，让用户可离线操作。
- 改 IPv6/静态 IP 前提醒对局域网 NAS/媒体服务的影响。
- **DNS 不列为优化项**：DNS 只做只读对比。装有 TUN 型 VPN 时，物理网卡的 DNS 指向隧道网关是 fake-IP 分流的必要配置，换成公共 DNS 会让走隧道的域名全部超时。要改 DNS，先确认没有这层依赖，并由用户拍板。

### 同口径复测与对比报告
- 用与第 1 步完全相同的命令和参数重跑全部测试。
- 输出「优化前 vs 优化后」对比表：信号/底噪(SNR)、信道频宽、小包 avg/max/stddev、大包 avg/max、错包增量、DNS 响应、公网延迟。
- 建议用网高峰期再抽测一次长稳表现。

## 参考模块（按需加载）

- `references/wireless-rf.md`：无线射频深查（0.1s 长尾、160MHz/DFS、信道匹配、网卡省电机制）。
- `references/full-path.md`：全链路（TUN 代答识别、路由跳数/双层 NAT、绑物理网卡绕 TUN、冷查询 DNS、Bufferbloat）。
