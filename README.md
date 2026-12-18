# agent-skills-cn

自用的中文 Agent Skill 集合，从 WorkBuddy 环境整理导出。四个技能各自独立、互不相干，按需取用。

## 技能清单

| 技能 | 用途 | 结构 | 环境依赖 |
|---|---|---|---|
| `coding-orchestration` | 编码任务分档编排：tiny 自做自验 / medium 计划→预审→实现→复审 / large 加规划员与独立验证员 | 单文件 | 无 |
| `persona-prompt-craft` | 角色人设提示词构建规范：人设是可执行约束而非形容词 | 单文件 | 无 |
| `wifi-latency-triage` | Windows 家庭网络慢/抖/跳 ping 的分层诊断 | 主文件 + 2 个 references | Windows 命令 |
| `x-article-translate` | 抓取 X/Twitter 长文并译为简体中文，产出「纯译文 md + 解读报告 html」 | 主文件 + 2 个 references + 2 个 Python 脚本 | Python、可访问镜像 API |

## 安装

把整个 `skills/` 目录下的技能文件夹复制到你的技能目录即可。每个技能都是独立目录，可以只挑需要的。

以 WorkBuddy 为例：

```bash
# Windows (Git Bash)
cp -r skills/coding-orchestration "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/persona-prompt-craft "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/wifi-latency-triage "C:/Users/<你的用户名>/.workbuddy/skills/"
cp -r skills/x-article-translate "C:/Users/<你的用户名>/.workbuddy/skills/"
```

其他 Harness（Claude Code、Codex 等）按各自的技能目录约定放置。`SKILL.md` 顶部的 YAML frontmatter（`name` / `description` / `agent_created`）是通用格式。

## 各技能详情

### coding-orchestration — 编码任务编排

让模型接编码任务时按规模决定工作方式，而不是一律自己闷头写。

- **tiny**（单处小改）：自做自验
- **medium**（多文件修改）：内联计划 → 用户预审 → 子代理实现 → 主会话复审
- **large**（新功能/重构）：加规划员子代理与独立验证员子代理

核心硬规则：**验证 = 实际运行通过**。审查通过不算验证，跑不通就标「未验证」，不凭空声称成功。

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

### wifi-latency-triage — 网络慢/抖诊断

能上网但卡的时候，分层定位瓶颈在哪一段。核心思路是**先隔离无线最后一跳**：把「设备 ↔ 网关」的本地无线质量，与「宽带出口 / VPN / 代理 TUN / DNS」彻底分开，不要用公网测速或公网 ping 代替无线质量判断。

- 用约 100ms 高频采样抓 max / stddev，盯长尾抖动而非平均值
- 先只读采集和拓扑确认，再按分诊门走无线射频或全链路分支
- 修改需用户确认，改完用完全相同的命令和口径复测

**与断网急救互补**：断网用网络急救类技能，能上网但体验差才用本技能。

⚠️ **命令是 Windows 专属**：`netsh wlan show interfaces`、`netsh wlan show networks mode=bssid`、`Test-Connection`、`Get-NetAdapterStatistics`、`Resolve-DnsName`、`ping -S`。非 Windows 环境需替换 references 中的命令（macOS 用 `system_profiler SPAirPortDataType`、`networkQuality` 等）。另外 `tracert` 不支持 `-S`，绕 TUN 需临时禁用或用 `Test-NetConnection -InterfaceAlias`。

### x-article-translate — X 长文翻译

给一个 X/Twitter 长文链接，抓取并翻译为简体中文，交付两份文件：

- `YYYY-MM-DD 标题（译文）.md`：只放译文，不含解读
- `YYYY-MM-DD 标题（解读报告）.html`：结构梳理、核心观点、关键结论与数据、作者自述、阅读提示、术语对照、存疑说明

内置两个脚本（**必须实际运行，不要跳过**）：

- `scripts/fetch_x_article.py <推文URL> <输出前缀>` — 抓取并导出结构化 Markdown
- `scripts/verify_delivery.py <md文件> [--html <html文件>]` — 交付前机械校验

**环境依赖**：Python 可运行、能访问 `api.fxtwitter.com`。脚本中的输出路径与临时目录写的是 Windows D 盘路径，其他环境请自行调整。

**抓取要点**：X 长文和评论区不要用普通网页抓取（会超时且截断）。用 `api.fxtwitter.com` 镜像 API + curl 落盘 + python 解析；长文用自带 fetch 脚本。

## 已修复的缺陷（重要）

**`x-article-translate` 的表格导出问题已在本仓库修复。**

早期版本在导出 Markdown 时，**所有 `atomic` 块一律写成 `<!-- ATOMIC -->` 占位符，导致表格内容整体丢失**（曾因此丢掉人设八模块表、三种接入方式对比表等关键内容）。

根因不是简单的漏判，而是 **`entityMap` 的 key 是字符串（`"0"`），而 `entityRanges` 里的 key 是整数（`0`）**，类型不匹配导致实体永远查不到，全部落入占位分支。

修复方式：查询前先统一 key 类型；实体含 `data.markdown` 时直接输出真实表格内容，仅对真正的媒体实体保留占位注释。

已实测验证：同一篇含 5 张表格的长文，修复前表格 0 行、占位符 5 个，修复后表格 43 行、占位符 0 个，且与手工还原版本逐行一致。

## 语言说明

这些技能的 `description` 与触发词以中文为主。如果你的工作环境以英文为主，需要在各 `SKILL.md` 的 frontmatter `description` 中补充英文触发词，否则技能不会被自动命中。

英文版见姊妹仓库 **agent-skills-en**。

## 隐私说明

本仓库公开，作者为 GitHub 账号 `lwj19959632901-alt`，提交邮箱为 GitHub noreply 地址（含该账号名）。除此之外，内容已检查：

- 不含本机用户名、本机绝对路径（示例中的 `C:/Users/<你的用户名>/` 为占位符）
- 不含密码、访问令牌、API 密钥或真实邮箱地址
- 不含所引用提示词原作者的姓名或账号
- 文档中的 `{{PERSON_xxx}}` / `{{ACCOUNT_xxx}}` 为占位符机制的说明示例，非真实人名

## 来源

由使用者在日常 Agent 协作中逐步整理、合并、修订而成，非任何单一上游项目的拷贝。
