# 无线射频深查模块（按需加载）

仅当分诊门判定瓶颈在「设备↔网关」无线段时加载。所有命令只读。

## 1. 射频状态精读

从 `netsh wlan show interfaces` 提取：
- 频段（2.4/5GHz）、信道、信道宽度（20/40/80/160MHz）；
- 信号强度、接收/发送速率（协商速率）；
- 无线电类型（802.11ax/ac/n）。

从 `netsh wlan show networks mode=bssid` 提取所有邻居的：信道、频宽、信号强度。

## 2. 高频长尾采样（抓周期性尖峰）

无线卡顿常表现为 ~0.5s 周期的跳频/退避尖峰，1s 间隔平均值会抹平它。
用 ~100ms 间隔 ping 网关 40 次，统计 avg / max / stddev：

```powershell
$gw = "<网关IP>"
$r = 1..40 | ForEach-Object {
  (Test-Connection $gw -Count 1).ResponseTime
  Start-Sleep -Milliseconds 100
}
$avg = ($r | Measure-Object -Average).Average
$max = ($r | Measure-Object -Maximum).Maximum
$std = [math]::Sqrt((($r | ForEach-Object { ($_-$avg)*($_-$avg) }) | Measure-Object -Average).Average)
"avg=$avg max=$max stddev=$std"
```

判读：max 远大于 avg、stddev 高 → 存在周期性尖峰，进入第 3 步找机制原因。

## 3. 频谱拥堵与信道匹配

- **信道撞车**：当前信道是否与强信号邻居重叠。
- **160MHz 陷阱**：邻居开 160MHz 会吃掉 5GHz 低频段 36–64 全部信道；若本机网卡上限仅 80MHz，开 160MHz 零提速反增底噪与同频干扰。
- **DFS 雷达信道**：52–64 等 DFS 信道遇雷达会强制跳频，造成尖峰。
- **自动信道陷阱**：很多路由"自动模式"为凑 160MHz 只选 36–64，排除干净的 149–165 高频段。

## 4. 系统级射频/总线机制（Windows）

- **网卡省电**：设备管理器 → 网卡 → 电源管理，"允许计算机关闭此设备以节约电源"勾选会造成唤醒延迟；PCIe ASPM 深睡眠同理。
- **Wi-Fi Direct 虚拟网卡**：`Get-NetAdapter` 里 Microsoft Wi-Fi Direct Virtual Adapter 活跃会占用射频。
- **蓝牙共存**：2.4GHz 与蓝牙同频干扰。

## 5. 本模块结论输出

列出：必改项（如换到干净的 149–165 信道、关网卡省电）/ 可选项 / 不动项（稳定的 2.4GHz IoT）。
交回核心层收尾流程，经用户确认后最小修改。
