# 修复动作手册

每个动作都遵循：dry-run → 用户确认 → 备份 → 执行 → 复验。
`Repair-NetIssue.ps1` 已内置前四步；这里说明每步背后的机制、风险、手动等价操作和回滚。

破坏面排序（从小到大），实际修复时按这个顺序取用：

```
flushdns < restartdns < setdns < renewdhcp < proxy-on / resetproxy < flusharp
        < restartadapter < resetwinsock ≈ resetip
```

---

## flushdns

- **做什么**：`Clear-DnsClientCache` + `ipconfig /flushdns`，再解析一次探针域名验证。
- **为什么**：缓存了 NXDOMAIN / 旧 IP 时，网络其实已经好了但机器还记着错答案。
- **前提**：不需要管理员。
- **手动等价**：`ipconfig /flushdns`
- **验证**：探针域名能解析出 IP。
- **回滚**：不需要。

## restartdns

- **做什么**：重启 `Dnscache`，`NlaSvc` 若停着就启动，再清缓存。
- **为什么**：DNS Client 服务句柄卡死时，单个查询会超时但 ping IP 正常。
- **风险**：正在解析的请求会短暂失败（秒级）。
- **手动等价**：`Restart-Service Dnscache -Force`
- **注意**：`NlaSvc` 是触发器启动，空闲时 Stopped 属正常，别改成自动。

## setdns

- **做什么**：`Set-DnsClientServerAddress` 给指定适配器设显式 DNS（默认 223.5.5.5 + 119.29.29.29）。
- **适用**：`DNS_HIJACK_NXDOMAIN` / `DNS_SLOW` / `NO_DNS_SERVER` / 上游 DNS 明确坏掉。
- **前提**：管理员；虚拟 TUN 适配器会被自动跳过（给 TUN 设 DNS 没意义）。
- **风险**：内网域名（`*.corp`、AD、NAS 主机名）会解析失败——如果这台机器在内网环境，改用路由器 DNS 或加条件转发器。
- **备份**：改动前的 DNS 列表写在 `backups\<ts>\dns-<alias>-<ts>.txt`。
- **回滚**：`Set-DnsClientServerAddress -InterfaceIndex <idx> -ResetServerAddresses`（恢复 DHCP 下发）。
- **手动等价**：设置 → 网络和 Internet → 以太网/WLAN → DNS 服务器分配 → 编辑 → 手动。

## renewdhcp

- **做什么**：`ipconfig /renew <适配器>`；`-Full` 时先 `/release`。
- **适用**：`APIPA` / `LEASE_EXPIRED` / `NO_DHCP_SERVER`。
- **风险**：`/release` 会短暂断网（哪怕当前网络是好的）；只有确实拿到 169.254 时才用 `-Full`。
- **备份**：改前 `ipconfig /all` 全量存 `backups\<ts>\ipconfig-before-<ts>.txt`。
- **验证**：重新读到的 IP 不是 169.254，且有网关。
- **升级路径**：renew 多次仍 APIPA → ① 切到手机热点等另一 SSID 做对照（热点秒拿 IP 且能出网 = 本机 DHCP/协议栈正常，禁止 `resetwinsock`/`resetip`）；② 查 `netsh wlan show profiles` 是否有同 SSID 多 profile（经用户确认后删除多余 profile）；③ 查路由器 MAC 过滤/接入控制/DHCP 地址池并**重启路由器**清租约；④ 仍不行再排查网线/其他 SSID/rogue DHCP。

## clearhosts

- **做什么**：备份 hosts → 写回系统默认注释桩。
- **适用**：`HOSTS_SUSPICIOUS`（敏感域名被指向非环回）、`HOSTS_BOM`；`HOSTS_ENTRIES` 仅在用户确认后。
- **风险**：会清掉用户自己的开发 / 内网 / 破解条目。**必须先展示条目让用户点头**。
- **备份**：`backups\<ts>\hosts-<ts>.bak`。
- **回滚**：把 `.bak` 覆盖回 `C:\Windows\System32\drivers\etc\hosts`。
- **手动等价**：记事本以管理员身份打开 hosts。

## resetproxy

- **做什么**：`ProxyEnable=0`、删 `ProxyServer`/`AutoConfigURL`、`netsh winhttp reset proxy`；`-ClearEnv` 额外删用户/机器级 `*_PROXY` 环境变量。
- **适用**：`PROXY_DEAD` / `PROXY_CONNECT_DENIED`（且用户决定不用代理）、`PROXY_WINHTTP_ON` 遗留。
- **风险**：用户本来靠代理上网，关掉后国内直连正常但境外站点全挂。**先问一句"现在还要用代理吗"**，要就用 `proxy-on` 指回正确端口，而不是关掉。
- **备份**：WinINET/WinHTTP 全部值 + 环境变量快照。
- **回滚**：按备份文本逐项写回；或用 `proxy-on -ProxyServer <原地址>`。
- **注意**：已运行的程序（浏览器、Electron 应用）会继续用旧代理直到重启。`WinHttpAutoProxySvc` 缓存也需重启该服务才刷新。

## proxy-on

- **做什么**：`ProxyEnable=1`，`ProxyServer=<host:port>`，写一套局域网 bypass，清 `AutoConfigURL`。
- **适用**：`PROXY_LISTENER_IDLE`，或用户刚换了代理端口。
- **前提**：目标端口必须已监听（脚本会先 TCP 探测，探不通直接 FAIL，不会写脏配置）。
- **风险**：端口是 SOCKS 却被当 HTTP 代理写进去 → 所有 HTTP 客户端都挂。确认端口类型（Clash 的 `mixed-port` 同时支持两者，`socks-port` 不行）。
- **回滚**：`resetproxy`。

## flusharp

- **做什么**：`netsh interface ip delete arpcache`。
- **适用**：同网段设备换 IP 后访问到旧 MAC、网关 MAC 变化。
- **风险**：几乎无，秒级重建。
- **手动等价**：`arp -d *`

## restartadapter

- **做什么**：`Disable-NetAdapter` → 3s → `Enable-NetAdapter`。
- **适用**：`GATEWAY_UNREACHABLE` 但网线/信号正常、驱动挂死、DHCP 反复失败。
- **风险**：断网 10s 左右；远程会话（RDP/SSH）会掉，**远程场景先确认拿到物理/带外手段**。
- **回滚**：再 Enable 一次即可。
- **手动等价**：网络连接面板 → 右键 → 禁用/启用。

## resetwinsock

- **做什么**：`netsh winsock reset catalog`，把 Winsock 目录恢复默认，清掉所有 LSP 与第三方 provider。
- **适用**：`LSP_PRESENT` / `WINSOCK_3RD_PARTY` 且已排除 DNS 与代理；或"装完某软件后所有 socket 都异常"。
- **必须**：重启才生效。
- **风险**：
  - 卸载所有挂进 Winsock 的组件（老式 VPN、家长控制、部分杀软网络防护、Npcap 抓包库）→ 这些软件需要重装。
  - 企业环境若有强制策略型 LSP，重置后会被策略重新写入，问题会复现——此时应找 IT，而不是反复重置。
- **备份**：`winsock-before-<ts>.txt`（`netsh winsock show catalog` 全量）+ 目录注册表值快照。
- **回滚**：无自动回滚；重装对应软件即可恢复其 provider。
- **判断依据**：`ProtocolChain` 链长 > 1 才是 LSP；非 System32 的 DLL 说明有第三方 provider。两者都没有就不要重置。

## resetip

- **做什么**：`netsh int ip reset <log>`，把 TCP/IP 栈恢复出厂，再清 DNS 缓存。
- **适用**：`NO_EGRESS` + 路由黑洞 + resetwinsock 无效；或"怎么改都不对、怀疑栈被改坏"。
- **必须**：重启。
- **风险**：**静态 IP、自定义路由、绑定的网关配置会被清掉**，重启后可能变成 DHCP。虚拟网卡（TUN）可能需重装驱动。这是最后的选项，不要放在第二步。
- **备份**：`ipconfig-before-<ts>.txt` + `route-before-<ts>.txt`。
- **回滚**：无；靠备份手工重建静态配置。

---

## 切网 / 改网卡 A/B 测试纪律

用"临时切换 SSID / 临时改网卡高级属性（如关闭 802.11ax）后测直连"做验证实验时，会造成短暂断网。必须遵守以下规则，避免假阳性和会话失联：

1. **验收三条件缺一不可**（任一不满足即判失败）：
   - `netsh wlan show interfaces` 的当前 SSID **已等于目标 SSID**；
   - WLAN 拿到非 `169.254.*` 且**不属于原网络网段**的新 IPv4（切网完成前旧 IP 仍挂在网卡上，只查"有非 169.254 IP"会把旧热点 IP 误报成"新网络成功"）；
   - 实测 DNS 解析成功且 `curl.exe --noproxy '*' -o NUL -w "%{http_code}" https://www.baidu.com/` 返回 200。
2. **不吞 `netsh` 输出**：`netsh wlan connect name="..."` 必须原样记录 stdout/stderr（如 `& netsh.exe wlan connect name="$ssid" 2>&1 | Out-String`）。命令报错或接口忙时立即记录，不要用 `| Out-Null` 吞掉报错后空等超时。
3. **必须内置自动回退**：脚本开头先保存原设置值和原 SSID；超时或测试未通过时，自动恢复原设置、切回原 SSID 并等待原网段 IP 恢复，全过程写入本地日志文件供回读。提前告知用户：测试期间当前 AI 会话可能短暂断线，由本地脚本自动恢复，无需手动切回。
4. **如实报告被证伪的假设**：若测试排除了某个假设（例如关闭 ax 后依旧拿不到 IP），如实说明并排除该方向，不把未验证的猜测当成结论。

---

## 常见环境专属坑

| 现象 | 真因 | 处置 |
|---|---|---|
| 所有域名解析成 `198.18.x.x` | TUN fake-ip 模式（mihomo/Clash/sing-box/FlClash） | 正常，别修 |
| `ping 127.0.0.1` 通、curl 本地代理端口不通 | 工具沙箱禁止访问本地回环端口 | 以脚本的 TCP 探测结果为准，别下"代理挂了"的结论 |
| Docker 容器内 DNS 解析失败、宿主机正常 | Docker daemon 的 DNS 配置（如写死 114.114.114.114） | 改 `daemon.json` 的 `dns`，重启 Docker |
| 代理开着但 `git`/`npm`/`pip` 不通 | 这些工具只认 `*_PROXY` 环境变量，不认 WinINET | 设环境变量或 `git config --global http.proxy` |
| `winget` / Windows Update 不走代理 | 它们走 WinHTTP 而不是 WinINET | `netsh winhttp set proxy <host:port>`，或 `resetproxy` 后改走 TUN |
| 关掉代理后浏览器仍走代理 | 程序在代理开着时启动，缓存了设置 | 重启该程序 |
| 系统时间偏差大导致全部 HTTPS 失败 | 证书有效期校验 | 先校时（`w32tm /resync`），别改网络设置 |
| 手机能上同一 Wi-Fi，电脑关联成功但拿不到 IP（169.254） | 同 SSID 重复 profile（MAC 随机化不一致）扰乱租约、或路由器对该 MAC 的 DHCP 分配卡死/被接入控制拦截 | 对照热点确认本机无恙后：确认并删除多余 profile（`netsh wlan delete profile name="..."`）、重启路由器清 DHCP 租约、查路由器 MAC 过滤/接入控制 |
