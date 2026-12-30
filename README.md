# agent-skills-cn

自用的中文 Agent Skill 集合，从 WorkBuddy 环境整理导出。五个技能各自独立、互不相干，按需取用。

## 技能清单

| 技能 | 用途 | 结构 | 环境依赖 |
|---|---|---|---|
| `coding-orchestration` | 编码任务分档编排：tiny 自做自验 / medium 计划→预审→实现→复审 / large 加规划员与独立验证员 | 单文件 | 无 |
| `persona-prompt-craft` | 角色人设提示词构建规范：人设是可执行约束而非形容词 | 单文件 | 无 |
| `windows-net-triage` | Windows 断网/连不上网的分层排查与定向修复：链路/DHCP/DNS/hosts/LSP/代理/TLS 五层只读诊断 + 11 项最小破坏面修复，含 Wi-Fi 重复配置检测与切网 A/B 测试规范 | 主文件 + 3 个 references + 2 个 PowerShell 脚本 | Windows、PowerShell（部分修复动作需管理员） |
| `wifi-latency-triage` | Windows 家庭网络慢/抖/跳 ping 的分层诊断 | 主文件 + 2 个 references | Windows 命令 |
| `x-article-translate` | 抓取 X/Twitter 长文并译为简体中文，产出「纯译文 md + 解读报告 html」 | 主文件 + 2 个 references + 2 个 Python 脚本 | Python、可访问镜像 API |

## 安装

把整个 `skills/` 目录下的技能文件夹复制到你的技能目录即可。每个技能都是独立目录，可以只挑需要的。

以 WorkBuddy 为例：

```bash
# Windows (Git Bash)
cp -r skills/coding-orchestration "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/persona-prompt-craft "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/windows-net-triage "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/wifi-latency-triage "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/x-article-translate "C:/Users/<你的用户名>/.workbuddy/skills/"
```

其他 Harness（Claude Code、Codex 等）按各自的技能目录约定放置。`SKILL.md` 顶部的 YAML frontmatter 里，`name` 和 `description` 按 Agent Skills 规范书写（`description` 不超过 1024 字符）；`agent_created` 是 WorkBuddy 用的标记，该规范没有定义这个字段。

## 各技能详情

### coding-orchestration — 编码任务编排

让模型接编码任务时按规模决定工作方式，而不是一律自己闷头写。

- **tiny**（单处小改）：自做自验
- **medium**（多文件修改）：内联计划 → 用户预审 → 子代理实现 → 主会话复审
- **large**（新功能/重构）：加规划员子代理与独立验证员子代理

核心硬规则：**验证 = 实际运行通过**。审查通过不算验证，跑不通就标「未验证」，不凭空声称成功。

共七条硬规则，其中两条值得单独记住：**风险升一档**（涉及权限、支付、数据迁移、安全、并发、公共 API、破坏性写入、合规的改动，tiny 升 medium、medium 升 large）；**子代理自报的数字不作数**（PASS 计数、哈希一致这类结论，以主会话亲自复跑的结果为准）。

触发场景：多文件修改、新功能开发、重构，或用户要求委派子代理、按计划执行。

### persona-prompt-craft — 人设提示词构建

写「让 AI 扮演某个角色」的提示词时，把人格拆成可执行、可检查的规则。

核心原则：

- 人设是可执行约束，不是形容词清单
- 用频率数字代替「偶尔」（「大约十条里最多一条」而非「偶尔用颜文字」）
- 禁用句式必须同时给替代方案，否则模型会换一种同样模板化的说法
- 具体胜过抽象（「甜咸豆腐脑非要选的话选咸的」比「她喜欢美食」有用）
- 给见识设上限，避免百科腔
- 关键规则在离生成最近的位置重复
- 信息获取失败须显式告知模型，静默丢弃会诱导编造

### windows-net-triage — 断网/连不上网分层排查

管"连不上网"：Wi-Fi 已连接但打不开网页、拿到 `169.254.x.x`、DNS 解析失败、代理/VPN 残留导致断网。与 `wifi-latency-triage` 互补：这里管断网和拿不到地址，能上网但慢/抖/跳 ping 去那边。

- 先跑只读脚本 `Invoke-NetTriage.ps1` 一次拿五层证据（链路 → DHCP → DNS/hosts → Winsock LSP → 代理/TUN → TLS），输出 `FAIL/WARN/INFO/PASS` 与 JSON 报告
- 按破坏面从小到大修：`Repair-NetIssue.ps1` 默认 dry-run、写入前自动备份、非管理员拒绝执行、重置类明确提示需重启
- 防误判内置在判据里：`198.18.x.x` 与 TUN 网关 DNS（如 `10.0.0.1`）正常应答属 fake-ip 模式不当劫持；TUN 半启动 DNS 全超时时优先重连 VPN 而非乱改 DNS；同 SSID 重复 profile（`WLAN_DUP_PROFILE`）+ 换热点能拿 IP 时指向路由器 DHCP 与接入控制，不重置本机网络栈
- 切网/改网卡 A/B 测试规范：核对 SSID 已切换 + 拿到非原网段新 IP + HTTPS 200 才算成功，不吞 `netsh` 报错，失败自动回滚
- `references/local-lessons.md` 记录实战复盘沉淀台账，便于版本更新后追溯经验来源

**环境依赖**：脚本为 Windows 专属 PowerShell（使用 `Get-NetAdapter`、`Resolve-DnsName`、`netsh wlan` 等）；修复脚本涉及写操作时需管理员权限。

### wifi-latency-triage — 网络慢/抖诊断

能上网但卡的时候，分层定位瓶颈在哪一段。核心思路是**先隔离无线最后一跳**：把「设备 ↔ 网关」的本地无线质量，与「宽带出口 / VPN / 代理 TUN / DNS」彻底分开，不要用公网测速或公网 ping 代替无线质量判断。

- 用约 100ms 高频采样抓 max / stddev，盯长尾抖动而非平均值
- 先只读采集和拓扑确认，再按分诊门走无线射频或全链路分支
- 修改需用户确认，改完用完全相同的命令和口径复测

**与断网急救互补**：断网用 `windows-net-triage` 类断网急救技能，能上网但体验差才用本技能。

⚠️ **命令是 Windows 专属**：`netsh wlan show interfaces`、`netsh wlan show networks mode=bssid`、`Test-Connection`、`Get-NetAdapterStatistics`、`Resolve-DnsName`、`ping -S`。非 Windows 环境需替换 references 中的命令（macOS 用 `system_profiler SPAirPortDataType`、`networkQuality` 等）。另外 `tracert -S` 仅 IPv6 可用：绕 TUN 时 ping 用 `ping -S <物理网卡IPv4>` 绑源地址，出口路径用 `Test-NetConnection -DiagnoseRouting -ConstrainInterface <ifIndex> -ConstrainSourceAddress <IPv4>` 核对（`Test-NetConnection` 没有 `-InterfaceAlias` 参数），要真实跳数再加一条临时 /32 路由。

### x-article-translate — X 长文翻译

给一个 X/Twitter 长文链接，抓取并翻译为简体中文，交付两份文件：

- `YYYY-MM-DD 标题（译文）.md`：只放译文，不含解读
- `YYYY-MM-DD 标题（解读报告）.html`：结构梳理、核心观点、关键结论与数据、作者自述、阅读提示、术语对照、存疑说明

内置两个脚本（**必须实际运行，不要跳过**）：

- `scripts/fetch_x_article.py <推文URL> <输出前缀> [--replies]` — 抓取并导出结构化 Markdown；加 `--replies` 同时抓取评论区
- `scripts/verify_delivery.py <md文件>... [--html <html文件>...]` — 交付前机械校验

**环境依赖**：Python 可运行、能访问 `api.fxtwitter.com`。脚本不写死任何路径，产物落在你给的输出前缀上（相对当前目录）。脚本只访问 `api.fxtwitter.com` 这一个主机，并校验证书。

**抓取要点**：X 长文和评论区不要用普通网页抓取（会超时且截断）。一律走 `api.fxtwitter.com` 镜像 API + 落盘 + python 解析：长文用自带 fetch 脚本，评论区加 `--replies`（调 v2 的 `/2/conversation/<推文ID>`，按赞数排序导出；只取第一页，翻页方法见技能文档）。镜像站上游已更名为 FxEmbed，旧版 v1 路径被标为遗留接口，脚本用的是现行的 v2。

## 已修复的缺陷（重要）

**`x-article-translate` 的表格导出问题已在本仓库修复。**

早期版本在导出 Markdown 时，**所有 `atomic` 块一律写成 `<!-- ATOMIC -->` 占位符，导致表格内容整体丢失**（曾因此丢掉人设八模块表、三种接入方式对比表等关键内容）。

根因不是简单的漏判，而是 **`entityMap` 的 key 是字符串（`"0"`），而 `entityRanges` 里的 key 是整数（`0`）**，类型不匹配导致实体永远查不到，全部落入占位分支。

修复方式：查询前先统一 key 类型；实体含 `data.markdown` 时直接输出真实表格内容，仅对真正的媒体实体保留占位注释。

已实测验证：同一篇含 5 张表格的长文，修复前表格 0 行、占位符 5 个，修复后表格 43 行、占位符 0 个，且与手工还原版本逐行一致。

### 2026-12-19 追加的修复

- **原子块自检**：fetch 脚本结尾打印 `原子块自检: 表格/代码块 N | 媒体占位 M | 嵌入推文 K | 未解析 U`。`U` 不为 0 时脚本以退出码 3 结束，表格丢了不会被带着往下翻译。
- **嵌入推文**：`type=TWEET` 的实体以前也会变成占位符，现在导出为指向该推文的引用行。
- **接口与安全**：改用上游现行的 v2 接口（返回的文章内容与 v1 逐字段相同）；恢复证书校验；请求前校验主机，拒绝环回、私网和保留地址。
- **校验脚本**：类名改为按完整名称匹配（此前 `.n` 会被当成已定义的 `.num`）；表格容器按数量逐张核对（此前出现过一次就算过）；新增抓取占位注释残留检查。
- **wifi-latency-triage**：`Test-NetConnection` 没有 `-InterfaceAlias` 参数，已换成 `-DiagnoseRouting -ConstrainInterface`；采样脚本在 PowerShell 7 下取不到 `ResponseTime`，已改用 .NET 的 `Ping`；DNS 计时补上预热和 `-DnsOnly -QuickTimeout`（会话里第一次调用要加载模块，多出零点几秒到一秒多；不带 `-DnsOnly` 时，查不到的单标签名会走 LLMNR / NetBIOS 回退，实测约 2.7 秒）；`netsh wlan` 不报告信道宽度，文档已更正；新增「TUN 在场时默认路由的公网 ping / tracert 是代理代答」的识别方法。

## 测试

`x-article-translate` 的两个脚本带离线测试，不需要联网，在仓库根目录运行：

```bash
python -B -m unittest discover -s tests -v
```

测试用按镜像 API 响应结构构造的小样本覆盖：表格与代码块原样导出、嵌入推文、未解析的原子块被报告、评论区的排序与游标、请求目标校验、交付校验的每条规则。每条规则都同时有「必须拦住」和「必须放行」的用例。

## 语言说明

这些技能以中文为主。`description` 现在同时写有中文和英文触发词，并且放在开头 250 个字符内：有的宿主给模型看的技能清单只截取 `description` 的前 250 字符，触发词写在后面就看不到。技能装得很多时，有的宿主的清单只列名字、不带简介，这时靠技能名和宿主规则里的指引来命中。Agent Skills 规范也建议 `description` 同时写清做什么和何时使用，并带上有助于命中的关键词。

英文版见姊妹仓库 **agent-skills-en**。

## 隐私说明

本仓库公开，作者为 GitHub 账号 `lwj19959632901-alt`，提交邮箱为 GitHub noreply 地址（含该账号名）。除此之外，内容已检查：

- 不含本机用户名、本机绝对路径（示例中的 `C:/Users/<你的用户名>/` 为占位符）
- 不含密码、访问令牌、API 密钥或真实邮箱地址
- 不含所引用提示词原作者的姓名或账号
- 文档中的 `{{PERSON_xxx}}` / `{{ACCOUNT_xxx}}` 为占位符机制的说明示例，非真实人名

## 来源

由使用者在日常 Agent 协作中逐步整理、合并、修订而成，非任何单一上游项目的拷贝。
