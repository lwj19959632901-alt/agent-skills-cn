---
name: x-article-translate
description: 把 X/Twitter 长文（X Article）抓取、翻译成简体中文，并产出「纯译文 md + 解读报告 html」双文件交付。当用户提供 x.com 或 twitter.com 的 status 链接、要求翻译长帖/长文、要求做译文或解读报告、或要求把文章翻译并梳理结构与核心观点时使用。内置抓取脚本、设计系统、术语规范与交付前机械校验。
agent_created: true
---

# X 长文翻译与解读报告

把一篇 X/Twitter 长文（X Article）变成两个文件：**纯译文 md**（直接读）+ **解读报告 html**（结构梳理与核心观点）。

## 何时使用

- 用户给出 `x.com/.../status/...` 或 `twitter.com/.../status/...` 链接
- 用户要求翻译长帖、长文、公众号文章
- 用户要求「翻译 + 结构梳理 + 核心观点」
- 用户要求做译文 md 或解读报告 html

## 交付形态

| 文件 | 内容 | 纪律 |
|---|---|---|
| `YYYY-MM-DD 中文标题（译文）.md` | **只有译文** | 禁止任何解读类内容 |
| `YYYY-MM-DD 中文标题（解读报告）.html` | 全部解读内容 | 7 分区固定结构 |

**命名规则**：日期前缀（按时间排序）+ 中文标题 + 括号标类型。

**长度判断**：短文（< 约 5000 字）可对话内联；长文走文件交付并说明理由。

---

## 流程

### 1. 抓取原文

```bash
python scripts/fetch_x_article.py "<推文URL>" <输出前缀>
```

产出 `<前缀>.md`（原文 Markdown）、`<前缀>.meta.txt`（元数据 + 图片真实 URL + 链接清单）、`<前缀>.json`（原始 JSON 备查）。

**关键点**：
- 直接抓 `x.com/status/...` 只返回 "JavaScript is not available"，必须用镜像 API（脚本已封装）
- 长文必须落盘 + python 解析，不要用 WebFetch（会 60s 超时并截断）
- 图片 URL 只能从 `article.media_entities` 读取，**严禁编造**
- 图片 CDN（`pbs.twimg.com`）与文本 API 是不同域名，可能单独不通

### 2. 翻译

读取 `references/translation-rules.md`，按规范翻译。

**双语文章特殊处理**：若原文已是英中双语（作者自译），**不要二次翻译**——以作者中文原稿为主体，只补出中文版从略的细节并标 `【译补】`。

### 3. 写解读报告 HTML

读取 `references/html-design-system.md`，套用设计系统，7 分区固定结构：

`结构梳理` / `核心观点` / `关键结论与数据` / `作者自述` / `阅读提示` / `术语对照` / `存疑说明`

**事实与作者判断必须分区**，不能混。

### 4. 机械校验（必做）

```bash
python scripts/verify_delivery.py <译文.md> --html <报告.html>
```

全部为机械检查：md 解读词泄漏、ASCII 引号、英文量词、远程图片；html 标签配平、CSS class 完整性、硬编码色值、外部依赖、深浅色、打印样式、title 区分度、免责声明。

**HTML 结构必须用解析器验证，不能靠肉眼**——实践中发现过多余 `</section>`、重复 footer、`</main>` 丢失，这些截图看不出来。

### 5. 专家团审校（长文或正式发布时）

调用「翻译专家团」：

1. `TeamCreate` 建团队（**只能由主理人执行**）
2. 派 `translation-editor`（译审校）：数据准确性、引述保真度、结论是否夸大
3. 派 `translation-terminologist`（译本顾）：术语一致性、本地化风险
4. 两成员**可并行**（独立任务）
5. 收到结论后修复，**主理人不代写专业产出**

### 6. 同步交付

如用户要求放桌面，复制后用 md5 校验一致性。

---

## 硬性纪律

### 不得编造

- **图片 URL**：只能从 `media_entities` 读取。实践中 7 个里有 3 个是编的。
- **引文**：只能引用抓取到的原文。实践中出现过把不存在的简介文字写进报告。
- **数字**：必须与原文逐一核对。报告若声明「已核对」就必须真核对——实践中出现过自称已核对但年份写错（2007 应为 2017）。

### 金额换算必须核验

**`1 billion = 10 亿`，不是 1 亿。** 这是唯一会让读者得出错误结论的错误类型，实践中 7 处全部错过。

换算后用脚本核验，不要目测。

### 人名脱敏陷阱

工具输出到对话时，人名会被替换成 `{{PERSON_xxx}}` 占位符，**但磁盘文件是干净的**。

核对文件真实内容靠 python 统计（关键词命中数、字符长度、ASCII 检测），**不要相信自己在对话输出里看到的占位符**。base64、码位输出都绕不过过滤，别试。

### 子代理验收必查

- md 解读类关键词 0 命中
- 标题层级数与原文 blocks 的 header 数对应
- 配图数与 `media_entities` 一致
- html 零 script / 零外链 / 表格容器 / body 段零硬编码色
- 临时文件已清理
- 子代理容易在 md 里塞冗余推断注释，这类内容应只放 html 存疑分区

---

## 目录

```
x-article-translate/
├── SKILL.md
├── scripts/
│   ├── fetch_x_article.py       抓取 + 导出结构化 Markdown
│   └── verify_delivery.py       交付前机械校验
└── references/
    ├── html-design-system.md    解读报告 HTML 完整设计规范
    └── translation-rules.md     翻译与术语规范（含踩坑记录）
```

## 参考文件何时读

- 写 HTML 前 → 读 `references/html-design-system.md`
- 翻译前 → 读 `references/translation-rules.md`
- 脚本用法 → 读脚本文件头部 docstring
