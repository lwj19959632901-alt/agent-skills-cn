#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
交付前机械校验：纯译文 md 与解读报告 html。

用法：
    python verify_delivery.py <译文.md> [<译文2.md> ...] [--html <报告.html> ...]

校验项（全部为机械检查，不依赖判断）：
译文 md：
  - 解读类关键词必须 0 命中（结构梳理/核心观点/术语对照/存疑/译者按/免责声明）
  - ASCII 引号必须 0（中文语境统一用「」）
  - 残留英文量词必须 0（million/billion/trillion/percent）
  - 远程图片引用应为 0（图片必须本地化或 base64 内嵌）
  - 抓取占位注释 <!-- ATOMIC 应为 0（表格或图片内容未补全）
html：
  - 标签配平（用 html.parser 逐标签检查，报告多余/未闭合）
  - 所有 class 必须在 CSS 中有定义（按完整类名匹配）
  - body 段零硬编码色值（主题色必须走 CSS 变量）
  - 零外部资源（无 CDN / 外部字体 / 外链 script）
  - table 必须逐张包在横向滚动容器里

退出码：0 = 全部通过，1 = 有问题。
"""

import re
import sys
from html.parser import HTMLParser

MD_FORBIDDEN = ["结构梳理", "核心观点", "术语对照", "存疑", "译者按", "关键结论", "解读报告"]
# 「免责声明」在涉及金融/医疗/法律内容时是必需的，不算泄漏；但必须只在文末出现
MD_DISCLAIMER_OK = "免责声明"
EN_UNITS = ["million", "billion", "trillion", "percent"]
VOID_TAGS = {"br", "hr", "img", "meta", "link", "input", "source", "area", "base", "col", "embed", "track", "wbr"}


class Balance(HTMLParser):
    def __init__(self):
        super().__init__()
        self.stack = []
        self.err = []

    def handle_starttag(self, tag, attrs):
        if tag not in VOID_TAGS:
            self.stack.append(tag)

    def handle_endtag(self, tag):
        if tag in VOID_TAGS:
            return
        if not self.stack:
            self.err.append(f"多余 </{tag}>")
            return
        if self.stack[-1] != tag:
            self.err.append(f"期望 </{self.stack[-1]}> 得到 </{tag}>")
            for i in range(len(self.stack) - 1, -1, -1):
                if self.stack[i] == tag:
                    del self.stack[i:]
                    break
        else:
            self.stack.pop()


def check_md(path):
    t = open(path, encoding="utf-8").read()
    problems = []

    hits = {k: t.count(k) for k in MD_FORBIDDEN if t.count(k)}
    if hits:
        problems.append(f"解读类关键词泄漏: {hits}")

    # 免责声明允许出现，但必须位于文末（后 15% 范围）
    if MD_DISCLAIMER_OK in t:
        pos = t.rfind(MD_DISCLAIMER_OK)
        if pos < len(t) * 0.85:
            problems.append(f"「{MD_DISCLAIMER_OK}」出现在正文中部（位置 {pos}/{len(t)}），应置于文末")

    nq = t.count('"')
    if nq:
        problems.append(f"残留 ASCII 引号 {nq} 处（应统一为「」）")

    units = []
    for u in EN_UNITS:
        for m in re.finditer(rf"\b{u}\b", t, re.I):
            units.append(u)
    if units:
        problems.append(f"残留英文量词 {len(units)} 处: {sorted(set(units))}（金额单位必须中文化）")

    remote = re.findall(r"!\[[^\]]*\]\((https?://[^)]+)\)", t)
    if remote:
        problems.append(f"远程图片引用 {len(remote)} 处（应本地化或 base64 内嵌）")

    if "<!-- ATOMIC" in t:
        problems.append("残留抓取占位注释 <!-- ATOMIC（表格或图片内容未补全）")

    hanzi = len(re.findall(r"[\u4e00-\u9fff]", t))
    h1 = len(re.findall(r"^# ", t, re.M))
    h2 = len(re.findall(r"^## ", t, re.M))
    imgs = len(re.findall(r"!\[[^\]]*\]\(", t))
    embedded = t.count("base64,")

    print(f"\n[md] {path}")
    print(f"     {len(t.encode())} 字节 | {hanzi} 汉字 | H1={h1} H2={h2} | 图片 {imgs}（内嵌 {embedded}）")
    for p in problems:
        print(f"     ✗ {p}")
    if not problems:
        print("     ✓ 通过")
    return problems


def check_html(path):
    t = open(path, encoding="utf-8").read()
    problems = []

    if "</style>" not in t:
        problems.append("未找到 </style>，无法分离 CSS 与 body")
        print(f"\n[html] {path}\n     ✗ {problems[0]}")
        return problems

    css, body = t.split("</style>", 1)

    bal = Balance()
    bal.feed(t)
    if bal.err:
        problems.append(f"标签不平衡: {bal.err[:5]}")
    if bal.stack:
        problems.append(f"未闭合标签: {bal.stack}")

    used = set()
    for m in re.finditer(r'class="([^"]+)"', body):
        used.update(m.group(1).split())
    # 按完整类名匹配：`.n` 是 `.num` 的子串，子串判断会放行设计系统里记录过的真实事故（81 处 class="n"）
    missing = sorted(c for c in used if c and not re.search(r"\.%s(?![\w-])" % re.escape(c), css))
    if missing:
        problems.append(f"CSS 中未定义的 class: {missing}")

    hexes = re.findall(r"#[0-9a-fA-F]{3,8}\b", body)
    rgbs = re.findall(r"rgba?\(", body)
    if hexes or rgbs:
        problems.append(f"body 段硬编码色值: hex={len(hexes)} rgb={len(rgbs)}（应走 CSS 变量）")

    ext = re.findall(r"<(?:link|script)[^>]+(?:href|src)=", body)
    if ext:
        problems.append(f"外部资源依赖 {len(ext)} 处（应单文件零依赖）")

    # 每张表各占一个滚动容器，所以按数量比，而不是「出现过容器」就算过
    ntable = body.count("<table")
    wrap = sum(1 for m in re.finditer(r"<[a-zA-Z][^>]*\bclass=\"([^\"]*)\"", body) if "tw" in m.group(1).split())
    wrap += body.count("overflow-x:auto")
    if ntable > wrap:
        problems.append(f"{ntable - wrap} 张表未包在横向滚动容器里（表 {ntable} 张，滚动容器 {wrap} 个）")

    has_dark = "prefers-color-scheme:dark" in css
    has_print = "@media print" in css
    if not has_dark:
        problems.append("缺深色模式（prefers-color-scheme:dark）")
    if not has_print:
        problems.append("缺打印样式（@media print）")

    if "<title>" in t:
        title = re.search(r"<title>(.*?)</title>", t, re.S).group(1).strip()
        if title in ("解读报告", "", "报告"):
            problems.append(f"title 无区分度: 「{title}」")

    if "免责" not in t:
        problems.append("缺免责声明")

    print(f"\n[html] {path}")
    print(f"     {len(t.encode())} 字节 | section {body.count('<section')} | table {ntable} | class {len(used)}")
    for p in problems:
        print(f"     ✗ {p}")
    if not problems:
        print("     ✓ 通过")
    return problems


def main(argv):
    mds, htmls = [], []
    cur = None
    for a in argv[1:]:
        if a == "--html":
            cur = "h"
        elif a == "--md":
            cur = "m"
        elif cur == "h":
            htmls.append(a)
        else:
            mds.append(a)

    if not mds and not htmls:
        print(__doc__)
        return 1

    bad = 0
    for p in mds:
        bad += len(check_md(p))
    for p in htmls:
        bad += len(check_html(p))

    print(f"\n{'=' * 46}")
    print(f"{'全部通过 ✓' if bad == 0 else f'{bad} 项问题待修'}")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
