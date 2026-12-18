# 解读报告 HTML 设计系统

本文件是解读报告 HTML 的完整设计规范。**直接复用，不要每次重新设计。**

设计目标：信息层级清楚、表格可扫读、深浅色都能读。**不做视觉炫技**——粒子背景、渐变动画、视差滚动、卡片翻转、打字机效果、彩色渐变标题一律禁止，它们会让报告难读。

---

## 一、技术硬约束

| 约束 | 说明 |
|---|---|
| 单文件 | 零外部依赖：不引 CDN、不引外部字体、不引 JS 框架 |
| 双主题 | CSS 变量 + `@media (prefers-color-scheme:dark)` |
| 零硬编码色值 | body 段不得出现 `#hex` 或 `rgb()`，全部走语义变量 |
| 表格可滚动 | 每张 `<table>` 必须包在 `overflow-x:auto` 容器里 |
| 打印样式 | 必须有 `@media print`（隐藏导航、避免区块跨页断裂） |
| 标签配平 | 用 `html.parser` 验证，不能靠肉眼 |
| class 完整 | 所有用到的 class 必须在 CSS 中有定义 |
| title 有区分度 | 不能都叫「解读报告」，需加 `<meta name="description">` |
| 免责声明 | 涉及金融/医疗/法律内容必须带 |

---

## 二、语义色变量

每色配三件套：主色 / 浅底 / 描边。

```css
:root{
  --bg:#f6f7f9; --surface:#ffffff; --surface-2:#fbfcfd;
  --line:#e4e7ec; --line-soft:#eef0f4;
  --ink:#11151c; --ink-2:#39414e; --ink-3:#6b7482; --ink-4:#98a1ae;

  --brand:#1a56db; --brand-soft:#eef3ff; --brand-line:#c7d7fb;
  --amber:#9a6700; --amber-soft:#fff8e6; --amber-line:#f0dca8;
  --teal:#0e7065;  --teal-soft:#e7f6f4;  --teal-line:#b5ded8;
  --rose:#b42318;  --rose-soft:#fef1f0;  --rose-line:#f7c9c4;
  --violet:#6941c6;--violet-soft:#f4f0ff;--violet-line:#d9cbfb;

  --radius:12px; --radius-lg:16px;
  --shadow-sm:0 1px 2px rgba(16,24,40,.05);
  --shadow:0 1px 3px rgba(16,24,40,.06),0 8px 28px rgba(16,24,40,.06);
  --mono:ui-monospace,SFMono-Regular,"SF Mono",Consolas,"Liberation Mono",Menlo,monospace;
}
@media (prefers-color-scheme:dark){
  :root{
    --bg:#0d1014; --surface:#161a20; --surface-2:#1b2027;
    --line:#2a2f38; --line-soft:#222730;
    --ink:#eceef1; --ink-2:#b9c0ca; --ink-3:#8a93a1; --ink-4:#68707d;
    --brand:#7ea6ff; --brand-soft:#18213a; --brand-line:#2c3e6b;
    --amber:#e6b84a; --amber-soft:#2b2310; --amber-line:#5a4a20;
    --teal:#5ed0c2;  --teal-soft:#102927;  --teal-line:#1f4f49;
    --rose:#ff9b8f;  --rose-soft:#2e1816;  --rose-line:#5c2a25;
    --violet:#b89cff;--violet-soft:#221a3a;--violet-line:#43346b;
    --shadow-sm:0 1px 2px rgba(0,0,0,.35);
    --shadow:0 1px 3px rgba(0,0,0,.4),0 8px 28px rgba(0,0,0,.35);
  }
}
```

---

## 三、字体与基础排版

```css
body{
  background:var(--bg); color:var(--ink);
  font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Hiragino Sans GB",
              "Microsoft YaHei","Noto Sans CJK SC","Source Han Sans SC",sans-serif;
  font-size:16px; line-height:1.75;
  -webkit-font-smoothing:antialiased;
}
.wrap{max-width:1060px;margin:0 auto;padding:0 24px}
```

- 正文 16px / 行高 1.75（中文长文舒适区）
- 内容区最大宽 1060px
- 数字用 `font-variant-numeric:tabular-nums`
- 章节标题 `letter-spacing:-.012em`（大字号收紧）
- 段落 `max-width:82ch`（导语）/ `74ch`（元信息）

---

## 四、组件清单

### 顶部导航（吸顶 + 滚动高亮）

```html
<nav class="topbar"><div class="wrap">
  <span class="brandmark">解读报告</span>
  <a href="#structure">结构梳理</a>
  <a href="#claims">核心观点</a>
  <!-- ... -->
</div></nav>
```

```css
.topbar{position:sticky;top:0;z-index:50;
  background:color-mix(in srgb,var(--bg) 86%,transparent);
  backdrop-filter:saturate(180%) blur(12px);
  border-bottom:1px solid var(--line)}
.topbar .wrap{display:flex;align-items:center;gap:8px;padding:9px 24px;
  overflow-x:auto;scrollbar-width:none}
.topbar a{flex:none;font-size:13px;color:var(--ink-3);text-decoration:none;
  padding:5px 11px;border-radius:999px;border:1px solid transparent;white-space:nowrap}
.topbar a.on{background:var(--brand-soft);color:var(--brand);
  border-color:var(--brand-line);font-weight:600}
```

滚动高亮用原生 JS（约 20 行，无框架）：

```js
(function(){
  var links=[].slice.call(document.querySelectorAll('.topbar a[href^="#"]'));
  if(!links.length)return;
  var map={};links.forEach(function(a){map[a.getAttribute('href').slice(1)]=a;});
  var secs=Object.keys(map).map(function(id){return document.getElementById(id);}).filter(Boolean);
  function upd(){
    var y=window.scrollY+96,cur=null;
    for(var i=0;i<secs.length;i++){if(secs[i].offsetTop<=y)cur=secs[i];}
    links.forEach(function(a){a.classList.remove('on');});
    if(cur&&map[cur.id])map[cur.id].classList.add('on');
  }
  var t=null;
  window.addEventListener('scroll',function(){if(t)return;t=setTimeout(function(){upd();t=null;},90);},{passive:true});
  upd();
})();
```

### 报告头（hero）

```html
<header class="hero"><div class="wrap">
  <span class="kicker">解读报告 · X 长文</span>
  <h1>《标题》解读报告</h1>
  <p class="meta">原文 / 作者 / 发布信息</p>
  <div class="metrics">
    <div class="metric"><b>3,559 万</b><span>浏览</span></div>
    <!-- ... -->
  </div>
</div></header>
```

```css
header.hero{background:var(--surface);border-bottom:1px solid var(--line);padding:44px 0 36px}
.hero .kicker{display:inline-flex;font-size:11.5px;font-weight:700;letter-spacing:.14em;
  color:var(--brand);background:var(--brand-soft);border:1px solid var(--brand-line);
  padding:4px 11px;border-radius:999px;margin-bottom:16px}
.hero h1{font-size:31px;line-height:1.3;letter-spacing:-.018em;font-weight:750;
  margin-bottom:10px;text-wrap:balance}
.hero .meta{color:var(--ink-3);font-size:14px;line-height:1.7;max-width:74ch}
.metrics{display:grid;grid-template-columns:repeat(auto-fit,minmax(118px,1fr));gap:10px;margin-top:26px}
.metric{background:var(--surface-2);border:1px solid var(--line);
  border-radius:var(--radius);padding:13px 15px}
.metric b{display:block;font-size:21px;line-height:1.25;font-weight:700;
  letter-spacing:-.02em;font-variant-numeric:tabular-nums}
.metric span{display:block;font-size:12px;color:var(--ink-3);margin-top:2px}
```

### 章节头（sec-head）

```html
<div class="sec-head"><span class="num">1</span><h2>结构梳理</h2></div>
<p class="sec-lead">导语说明</p>
```

```css
section{padding:40px 0 4px;scroll-margin-top:56px}
section+section{border-top:1px solid var(--line-soft)}
.sec-head{display:flex;align-items:baseline;gap:13px;margin-bottom:6px}
.sec-head .num{font-family:var(--mono);font-size:12px;font-weight:700;color:var(--brand);
  background:var(--brand-soft);border:1px solid var(--brand-line);
  padding:2px 8px;border-radius:6px;flex:none}
.sec-head h2{font-size:22px;font-weight:720;letter-spacing:-.012em;line-height:1.35}
.sec-lead{color:var(--ink-3);font-size:14.5px;margin:8px 0 20px;max-width:82ch}
```

**⚠️ 坑**：`<span class="num">` 必须闭合。子代理生成时曾写成 `<span class="num">1结构梳理</span>` 未闭合，导致正则替换失败。

### 表格（.tw 容器）

```html
<div class="tw">
  <table>
    <thead><tr><th>项目</th><th class="num">数值</th></tr></thead>
    <tbody><tr><td>…</td><td class="num">19.7%</td></tr></tbody>
  </table>
</div>
```

```css
.tw{overflow-x:auto;border:1px solid var(--line);border-radius:var(--radius);
  background:var(--surface);margin:0 0 16px;-webkit-overflow-scrolling:touch}
.tw table{border-collapse:collapse;width:100%;font-size:14px;line-height:1.65;min-width:560px}
.tw th,.tw td{text-align:left;padding:11px 15px;
  border-bottom:1px solid var(--line-soft);vertical-align:top}
.tw thead th{background:var(--surface-2);font-size:11.5px;font-weight:700;
  letter-spacing:.06em;color:var(--ink-3);white-space:nowrap;
  border-bottom:1px solid var(--line);position:sticky;top:0}
.tw tbody tr:last-child td{border-bottom:none}
.tw tbody tr:hover{background:var(--surface-2)}
.tw td.num,.tw th.num{font-family:var(--mono);font-variant-numeric:tabular-nums;
  white-space:nowrap;font-size:12.5px}
```

**⚠️ 坑**：数字列的 class 必须与 CSS 定义名一致。实践中出现过 81 处 `class="n"` 但 CSS 只定义了 `.num`，导致等宽完全失效。

### 标签（语义色 + 文字）

```css
.tag{display:inline-flex;align-items:center;font-size:11px;font-weight:700;
  letter-spacing:.03em;padding:2px 8px;border-radius:999px;
  border:1px solid transparent;white-space:nowrap;vertical-align:1px}
.tag.t-def  {background:var(--brand-soft); color:var(--brand);  border-color:var(--brand-line)}
.tag.t-risk {background:var(--rose-soft);  color:var(--rose);   border-color:var(--rose-line)}
.tag.t-fact {background:var(--teal-soft);  color:var(--teal);   border-color:var(--teal-line)}
.tag.t-do   {background:var(--violet-soft);color:var(--violet); border-color:var(--violet-line)}
.tag.t-gold,.tag.t-claim,.tag.t-warn{background:var(--amber-soft);color:var(--amber);border-color:var(--amber-line)}
.tag.t-mute {background:var(--line-soft); color:var(--ink-3);   border-color:var(--line)}
.tag.t-fict {background:var(--amber-soft);color:var(--amber);  border-color:var(--amber-line)}
.tag.t-self {background:var(--violet-soft);color:var(--violet);border-color:var(--violet-line)}
```

**硬规则**：颜色永远配文字，不靠颜色单独传意（无障碍要求）。

### 编号要点列表

```html
<ol class="points">
  <li><b>标题</b><span class="tag t-def">定义</span>
      <p>说明文字</p></li>
</ol>
```

```css
ol.points{list-style:none;padding:0;counter-reset:pt}
ol.points>li{counter-increment:pt;position:relative;
  padding:18px 0 18px 48px;border-bottom:1px solid var(--line-soft)}
ol.points>li:last-child{border-bottom:none;padding-bottom:4px}
ol.points>li::before{content:counter(pt,decimal-leading-zero);position:absolute;
  left:0;top:19px;font-family:var(--mono);font-size:12px;font-weight:700;color:var(--brand);
  background:var(--brand-soft);border:1px solid var(--brand-line);
  width:30px;height:26px;border-radius:7px;
  display:flex;align-items:center;justify-content:center}
ol.points>li>b{display:block;font-size:15.5px;font-weight:680;margin-bottom:4px;line-height:1.5}
ol.points>li>p{color:var(--ink-2);font-size:14.5px}
```

### 公式 / 提示框 / 引用

```css
.formula{background:var(--amber-soft);border:1px solid var(--amber-line);
  border-left:3px solid var(--amber);border-radius:var(--radius);
  padding:14px 18px;margin:12px 0;font-family:var(--mono);font-size:14px;line-height:1.7}
.formula em{display:block;font-style:normal;font-family:inherit;
  font-size:12.5px;color:var(--ink-3);margin-top:6px}

.note{border-radius:var(--radius);padding:15px 18px;font-size:14.5px;line-height:1.7;
  border:1px solid var(--line);border-left:3px solid var(--brand);background:var(--brand-soft)}
.note b{color:var(--brand)}
.note.warn{border-left-color:var(--amber);background:var(--amber-soft)}
.note.warn b{color:var(--amber)}
.note.risk{border-left-color:var(--rose);background:var(--rose-soft)}
.note.risk b{color:var(--rose)}
.note.ok{border-left-color:var(--teal);background:var(--teal-soft)}
.note.ok b{color:var(--teal)}

blockquote{margin:12px 0;padding:12px 16px;border-left:3px solid var(--line);
  background:var(--surface-2);border-radius:0 var(--radius) var(--radius) 0;
  color:var(--ink-2);font-size:14.5px}
blockquote cite{display:block;margin-top:7px;font-size:12.5px;color:var(--ink-3);font-style:normal}
```

### 论证链条（flow + step）

```html
<div class="flow">
  <div class="step"><i>痛点</i><b>不懂钱 = 失去决定权</b></div>
  <span class="arrow">→</span>
  <div class="step"><i>定义</i><b>用自由月数量化财富</b></div>
</div>
```

```css
.flow{display:flex;flex-wrap:wrap;gap:9px;align-items:stretch;margin:10px 0}
.step{flex:1 1 148px;background:var(--surface);border:1px solid var(--line);
  border-top:2px solid var(--brand);border-radius:var(--radius);padding:11px 13px}
.step i{font-style:normal;display:block;font-family:var(--mono);font-size:11px;
  color:var(--ink-4);margin-bottom:3px}
.step b{display:block;font-size:13.5px;font-weight:650;line-height:1.5}
.arrow{flex:none;align-self:center;color:var(--ink-4);font-size:14px;user-select:none}
```

**⚠️ 坑**：`.flow` 是 flex 容器，直接子元素必须是 `.step` / `.arrow`。实践中出现过 `<div class="flow"><ol><li>…</li></ol></div>`，导致 flex 完全失效、渲染成默认编号列表。

---

## 五、响应式与打印

```css
@media (max-width:640px){
  .wrap{padding:0 16px}
  .hero{padding:32px 0 26px}
  .hero h1{font-size:25px}
  .card{padding:17px 16px}
  .sec-head h2{font-size:19px}
  ol.points>li{padding-left:42px}
  .topbar .brandmark{display:none}
}
@media print{
  .topbar{display:none}
  body{background:#fff;font-size:11.5pt}
  header.hero{padding:18px 0}
  section{break-inside:avoid;padding:18px 0}
  .card,.tw,.note,.formula{break-inside:avoid;box-shadow:none}
  a{color:inherit;text-decoration:none}
  .tag{border:1px solid #999}
}
```

---

## 六、标准分区结构（7 分区）

解读报告固定 7 个分区，导航锚点固定：

| # | 锚点 | 标题 | 内容 |
|---|---|---|---|
| 1 | `structure` | 结构梳理 | 章节骨架表（章号/标题/性质/一句话主旨）+ 论证链条 |
| 2 | `claims` | 核心观点 | 作者判断，编号列表，**必须与事实分区** |
| 3 | `facts` | 关键结论与数据 | 可验证数据，表格化，数字等宽 |
| 4 | `author` / `self` | 作者自述 | 个人经历，标明「非可验证数据」 |
| 5 | `reading` | 阅读提示 | 前提假设、对读者的限制 |
| 6 | `terms` | 术语对照 | 原文/译法/说明表格 |
| 7 | `caveats` | 存疑说明 | 人名脱敏、数字口径、争议表述、虚构示例边界 |

**分区纪律**：
- 事实与作者判断必须分区，不能混
- 虚构示例必须标「作者明示的虚构示例」
- 争议性表述照原样保留，在存疑分区指出
- 涉及金融/医疗/法律必须加免责声明

---

## 七、交付前校验

跑 `scripts/verify_delivery.py`，全部为机械检查：

```
[html] 文件路径
     ✗ 标签不平衡: [...]
     ✗ CSS 中未定义的 class: [...]
     ✗ body 段硬编码色值: hex=N rgb=N
     ✗ 外部资源依赖 N 处
     ✗ 缺深色模式 / 缺打印样式 / title 无区分度 / 缺免责声明
```

**HTML 结构必须用解析器验证，不能靠肉眼**。实践中发现过：多出 7 个 `</section>`、重复 footer、footer 嵌两层 `.wrap`、`</main>` 丢失——这些肉眼看截图都发现不了。
