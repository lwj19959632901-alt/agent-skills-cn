#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
抓取 X/Twitter 长文（X Article）并导出为结构化 Markdown。

用法：
    python fetch_x_article.py <tweet_url_or_handle_status_id> <out_prefix>

例：
    python fetch_x_article.py "https://x.com/antibearthesis/status/2130369758831034744" b

产出：
    <out_prefix>.json        原始 JSON（保留备查）
    <out_prefix>.md          按 blocks 层级导出的英文/原文 Markdown
    <out_prefix>.meta.txt    关键元数据与图片 URL 清单

关键坑（已在实践中验证）：
1. 直接抓 x.com/status/... 只返回 "JavaScript is not available"，必须用镜像 API。
2. api.fxtwitter.com 优于 api.vxtwitter.com：前者的 article.content.blocks
   给出逐段原文数组，可完整还原层级；后者只有 title/preview_text（截断）。
3. 长文必须 curl 落盘 + python 解析，不要用 WebFetch（60s 超时 + 截断 15000 字符）。
4. 图片 CDN 是 pbs.twimg.com，与文本 API 域名不同，可能单独不通。
5. 图片 URL 必须从 article.media_entities 逐个读取，严禁凭文件名规律推测。
6. 表格是 type=MARKDOWN 的实体，内容在 entityMap[*].value.data.markdown。
   早期版本把所有 atomic 块一律写成 <!-- ATOMIC --> 占位符，导致表格丢失。
   根因是 entityMap 的 key 为字符串、entityRanges 的 key 为整数，类型不一致导致
   实体永远查不到。现已统一类型后再查询；有 data.markdown 就直接输出原文，
   仅对真正的媒体实体保留占位注释。
"""

import json
import re
import ssl
import sys
import time
import urllib.request

VOID = {"br", "hr", "img", "meta", "link", "input", "source"}


def fetch(handle_status: str, out_prefix: str):
    if handle_status.startswith("http"):
        m = re.search(r"x\.com/([^/]+)/status/(\d+)", handle_status)
        if not m:
            raise SystemExit(f"无法解析推文 URL: {handle_status}")
        handle, sid = m.group(1), m.group(2)
    else:
        handle, sid = handle_status.split("/", 1)

    url = f"https://api.fxtwitter.com/{handle}/status/{sid}"
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE

    raw = None
    last_err = None
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            raw = urllib.request.urlopen(req, timeout=120, context=ctx).read().decode("utf-8")
            break
        except Exception as e:
            last_err = e
            print(f"  重试 {attempt + 1}/4: {type(e).__name__}", file=sys.stderr)
            time.sleep(2)

    if raw is None:
        raise SystemExit(f"抓取失败（镜像站不可达）: {last_err}")

    with open(f"{out_prefix}.json", "w", encoding="utf-8") as f:
        f.write(raw)

    d = json.loads(raw)
    t = d["tweet"]
    art = t.get("article")
    if not art:
        raise SystemExit("该推文不含 X Article 长文")

    blocks = art["content"]["blocks"]
    entity_map = {e["key"]: e["value"] for e in art["content"].get("entityMap", [])}

    # ---- 导出 Markdown ----
    out = []
    for b in blocks:
        btype = b.get("type")
        text = b.get("text", "")
        if btype == "atomic":
            er = b.get("entityRanges") or []
            raw_key = er[0]["key"] if er else None
            # entityMap 的 key 是字符串，entityRanges 里的 key 是整数，必须统一后再查，
            # 否则永远查不到实体会全部落入占位分支（表格与媒体信息都会丢）。
            ent = entity_map.get(raw_key) or entity_map.get(str(raw_key)) or {}
            data = ent.get("data") or {}
            md = data.get("markdown")
            if md:
                # MARKDOWN 实体（表格等）的内容就在 data.markdown，直接输出，不要占位。
                out.append(md.strip())
                continue
            media = data.get("mediaItems") or []
            caption = data.get("caption", "")
            mid = media[0].get("mediaId") if media else None
            out.append(f"<!-- ATOMIC entityKey={raw_key} mediaId={mid} caption={caption} -->")
            continue
        if not text.strip():
            out.append("")
            continue
        if btype == "header-one":
            out.append(f"\n# {text}")
        elif btype == "header-two":
            out.append(f"\n## {text}")
        elif btype == "header-three":
            out.append(f"\n### {text}")
        elif btype == "blockquote":
            out.append(f"> {text}")
        elif btype == "unordered-list-item":
            out.append(f"- {text}")
        elif btype == "ordered-list-item":
            out.append(f"1. {text}")
        elif btype == "code-block":
            out.append(f"```\n{text}\n```")
        else:
            out.append(text)

    with open(f"{out_prefix}.md", "w", encoding="utf-8") as f:
        f.write("\n\n".join(out))

    # ---- 导出元数据 ----
    links, media_urls = [], []
    for key, v in entity_map.items():
        data = v.get("data") or {}
        if v.get("type") == "LINK" and data.get("url"):
            links.append(data["url"])
        if v.get("type") == "MEDIA":
            media_items = data.get("mediaItems") or []
            media_urls.append({
                "entityKey": key,
                "mediaId": media_items[0].get("mediaId") if media_items else None,
                "caption": data.get("caption", ""),
            })

    # media_entities 给出真实图片 URL（entityMap 里只有 mediaId）
    real_imgs = []
    for i, m in enumerate(art.get("media_entities", [])):
        mi = m.get("media_info") or {}
        real_imgs.append(mi.get("original_img_url"))

    counts = {}
    for b in blocks:
        counts[b.get("type")] = counts.get(b.get("type"), 0) + 1

    meta = []
    meta.append(f"标题: {art.get('title')}")
    meta.append(f"作者: @{t.get('author', {}).get('screen_name')}")
    meta.append(f"作者简介: {t.get('author', {}).get('description')}")
    meta.append(f"发布: {t.get('created_at')}")
    meta.append(f"浏览: {t.get('views')} | 赞: {t.get('likes')} | 转: {t.get('retweets')} | 藏: {t.get('bookmarks')} | 评: {t.get('replies')}")
    meta.append(f"blocks 总数: {len(blocks)} | 类型分布: {counts}")
    meta.append(f"entityMap: LINK={len(links)} MEDIA={len(media_urls)}")
    meta.append("")
    meta.append("=== 图片真实 URL（取自 article.media_entities，必须逐个核对，禁止编造）===")
    for i, u in enumerate(real_imgs):
        meta.append(f"  [{i}] {u}")
    meta.append("")
    meta.append("=== atomic 块 → mediaId 映射（用于定位图片插入位置）===")
    for m in media_urls:
        meta.append(f"  entityKey={m['entityKey']} mediaId={m['mediaId']} caption={m['caption']}")
    meta.append("")
    meta.append("=== 全部超链接 ===")
    for u in links:
        meta.append(f"  {u}")

    with open(f"{out_prefix}.meta.txt", "w", encoding="utf-8") as f:
        f.write("\n".join(meta))

    print(f"OK  {out_prefix}.md  ({len(blocks)} blocks)")
    print(f"    图片 {len(real_imgs)} 张 | 链接 {len(links)} 个")
    print(f"    类型: {counts}")
    return len(blocks)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__)
        raise SystemExit(1)
    fetch(sys.argv[1], sys.argv[2])
