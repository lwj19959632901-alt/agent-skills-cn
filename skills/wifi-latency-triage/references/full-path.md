# 全链路诊断模块（按需加载）

仅当分诊门判定瓶颈在「宽带出口 / 路由 / DNS / 代理」时加载。所有测试严格顺序执行，禁止并行。

## 0. 有 TUN 型 VPN 时，默认路由的公网数据是假的

检测到隧道网卡持有默认路由时，经默认路由发出的公网 ping / tracert 会被代理**本地代答**，特征是 `<1ms`、1 跳直达、TTL 64。这不是真实链路数据，不能据此判断「公网延迟很好」。

实测（2026-12-19，TUN 型 VPN 在场）：

| 命令 | 结果 |
|---|---|
| `ping 1.1.1.1` | `<1ms`，TTL 64（代理代答） |
| `tracert 1.1.1.1` | 1 跳直达（代理代答） |
| `ping -S <物理网卡IPv4> 1.1.1.1` | 212ms，TTL 51（真实数据） |

两组相差两个数量级。TUN 在场时，下面的公网测试一律用「绑物理网卡」的写法。

## 1. 链路延迟与路由跳数（各 30 包）

```powershell
ping -n 30 <网关IP>
ping -n 30 1.1.1.1
tracert -h 5 1.1.1.1
```

**绕 TUN 复测**（检测到代理/TUN 时必做）。先拿到物理网卡的 IPv4 和接口索引：

```powershell
Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object ifIndex, Name, InterfaceDescription
Get-NetIPAddress -AddressFamily IPv4 -InterfaceAlias <物理网卡名>
```

- **ping 绑源地址**（真实数据）：`ping -n 30 -S <物理网卡IPv4> 1.1.1.1`。Windows 的 `ping -S` 对 IPv4/IPv6 都可用，已验证能绕过 TUN。
- **tracert 不能绑源地址**：`tracert -S` 仅 IPv6 可用（`tracert -?` 可见），IPv4 没有等价写法。两条路：
  - 只读核对出口路径（不发真包）：`Test-NetConnection 1.1.1.1 -DiagnoseRouting -ConstrainInterface <物理网卡ifIndex> -ConstrainSourceAddress <物理网卡IPv4>`。默认输出是属性列表：看 `OutgoingInterfaceIndex` 是不是物理网卡的索引、`SelectedNetRoute` 的下一跳是不是家庭网关。加 `-InformationLevel Detailed` 会多出 `RouteSelectionEvents`，把 TUN 那条默认路由标成 `is blocked ... Reason: Interface Constraint`。参数名是 `-DiagnoseRouting`；`Test-NetConnection` 没有 `-InterfaceAlias` 参数。
  - 要真实跳数：加一条临时主机路由旁路。`New-NetRoute -DestinationPrefix 1.1.1.1/32 -InterfaceAlias <物理网卡名> -NextHop <网关IP> -RouteMetric 1`，需要管理员权限。这是改路由表，按核心原则先经用户确认；测完用 `Remove-NetRoute -DestinationPrefix 1.1.1.1/32 -Confirm:$false` 删除，并确认路由已消失。

对比两组：若绕 TUN 后明显变快 → 代理节点是瓶颈，不是宽带/路由。

**双层/多层 NAT 排查**：tracert 前几跳若出现多个私网网段（光猫 192.168.1.x → 路由 192.168.0.x → …），说明多级 NAT，建议光猫改桥接。

## 2. DNS 解析速度对比（排除缓存）

`Resolve-DnsName` 要带 `-DnsOnly -QuickTimeout`，并且先预热再计时。两个坑都是实测（2026-12-19，PS 7.6）：

- **首次调用的模块加载**：会话里第一次调用 `Resolve-DnsName` 要自动加载 DnsClient 模块，同一条命令第一次实测 600ms 到 1.2 秒不等，第二次起 35–50ms。不预热，这段加载时间会被算成「DNS 慢」。
- **解析失败后的回退**：不带 `-DnsOnly` 时，查不到的名字会继续走 LLMNR / NetBIOS 回退。单标签名（不带点，如 `nas`、`router`）不带约 2.7 秒、带 66ms；带点的子域名（如 `rand123.baidu.com`）差别很小（50ms 对 43ms）。

对比路由器 DNS、223.5.5.5（阿里）、119.29.29.29（腾讯）。常见域名（热查询）+ 随机子域名（冷查询，排除缓存）：
```powershell
# 第一条同时用来预热：会话里第一次调用要加载模块，多出约 1 秒
Measure-Command { Resolve-DnsName "www.baidu.com" -Server <DNS> -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue }
Measure-Command { Resolve-DnsName ("rand" + (Get-Random) + ".baidu.com") -Server <DNS> -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue }
# <DNS> 逐个替换后重复
```
`1.1.1.1`、`8.8.8.8` 在国内链路上可能慢或被干扰，只作对照，不当候选。

- **TUN 在场时，「对比不同 DNS」测不出差异**：隧道劫持全部 UDP/53，指定哪台服务器都是它在答。判据：向 `1.1.1.1` 和 `8.8.8.8` 查同一域名，得到同一个 `198.18.x` 地址。要拿真实对比，须在 TUN 关闭时测；TUN 开着时只能评估隧道自带 DNS 的冷查询延迟。
- 检查 Fake-IP 劫持内网、手动写死失效 DNS、代理分流拖慢。
- `198.18.x` 是 fake-IP，不是投毒；`face:b00c` / `157.240.x` 才是污染。结论要写明是问哪台 DNS 得到的。
- **DNS 不列为优化项**：DNS 只做只读对比。装有 TUN 型 VPN 时，物理网卡的 DNS 指向隧道网关，这是 fake-IP 分流的必要配置；换成公共 DNS 会让走隧道的域名全部超时（A/B/A 实测）。要改 DNS，先确认没有这层依赖，并由用户拍板。

## 3. 吞吐量与 Bufferbloat 检测

Windows 无 networkQuality，用「空载 vs 满载」对比法：
1. 空载 ping 网关/公网，记 avg/max；
2. 跑满带宽（如 speedtest 或大文件下载）同时 ping，记 avg/max；
3. 满载时延迟膨胀数倍 → Bufferbloat（路由缓冲过大），需在路由开 SQM/QoS。

有代理/TUN 时，额外用物理网卡直连补测一次，区分代理节点瓶颈与宽带真实瓶颈。直连的做法：给测速主机加临时 /32 路由，并让 curl 用 `--resolve <域名>:443:<IP>` 钉住该 IP。

## 4. 本模块结论输出

按影响从大到小列真正瓶颈，**不要盲目怪 Wi-Fi**。
分别给出电脑端 / 路由器端要改什么；涉及 IPv6/静态 IP 提前提醒对 NAS/媒体服务影响。
交回核心层收尾流程，经用户确认后最小修改 + 同口径复测。
