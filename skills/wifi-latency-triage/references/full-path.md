# 全链路诊断模块（按需加载）

仅当分诊门判定瓶颈在「宽带出口 / 路由 / DNS / 代理」时加载。所有测试严格顺序执行，禁止并行。

## 1. 链路延迟与路由跳数（各 30 包）

```powershell
ping -n 30 <网关IP>
ping -n 30 1.1.1.1
tracert -h 5 1.1.1.1
```

**绕 TUN 复测**（检测到代理/TUN 时必做）：
- ping 支持绑源地址：`ping -n 30 -S <物理网卡的IPv4地址> 1.1.1.1`
- tracert **不支持**绑源地址，改用：临时禁用 TUN 虚拟网卡后再测，或用 `Test-NetConnection -InterfaceAlias <物理网卡名>` 验证真实出口路径。

对比两组：若绕 TUN 后明显变快 → 代理节点是瓶颈，不是宽带/路由。

**双层/多层 NAT 排查**：tracert 前几跳若出现多个私网网段（光猫 192.168.1.x → 路由 192.168.0.x → …），说明多级 NAT，建议光猫改桥接。

## 2. DNS 解析速度对比（排除缓存）

对比 1.1.1.1、8.8.8.8、路由器自带 DNS：
- 常见域名（热查询）+ 随机子域名（冷查询，排除缓存）：
```powershell
Measure-Command { Resolve-DnsName "www.baidu.com" -Server 1.1.1.1 }
Measure-Command { Resolve-DnsName ("rand" + (Get-Random) + ".baidu.com") -Server 1.1.1.1 }
# 对 8.8.8.8 和网关 DNS 重复
```
- 检查 Fake-IP 劫持内网、手动写死失效 DNS、代理分流拖慢。

## 3. 吞吐量与 Bufferbloat 检测

Windows 无 networkQuality，用「空载 vs 满载」对比法：
1. 空载 ping 网关/公网，记 avg/max；
2. 跑满带宽（如 speedtest 或大文件下载）同时 ping，记 avg/max；
3. 满载时延迟膨胀数倍 → Bufferbloat（路由缓冲过大），需在路由开 SQM/QoS。

有代理/TUN 时，额外用物理网卡直连补测一次，区分代理节点瓶颈与宽带真实瓶颈。

## 4. 本模块结论输出

按影响从大到小列真正瓶颈，**不要盲目怪 Wi-Fi**。
分别给出电脑端 / 路由器端要改什么；涉及 IPv6/静态 IP 提前提醒对 NAS/媒体服务影响。
交回核心层收尾流程，经用户确认后最小修改 + 同口径复测。
