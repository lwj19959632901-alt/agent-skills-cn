#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
抓取 X/Twitter 长文（X Article）并导出为结构化 Markdown；可选同时抓取评论区。

用法：
    python fetch_x_article.py <推文URL或数字ID> <out_prefix> [--replies]

例：
    python fetch_x_article.py "https://x.com/antibearthesis/status/2130369758831034744" b
    python fetch_x_article.py "https://x.com/antibearthesis/status/2130369758831034744" b --replies

产出：
    <out_prefix>.json        原始 JSON（保留备查）
    <out_prefix>.md          按 blocks 层级导出的英文/原文 Markdown
    <out_prefix>.meta.txt    关键元数据与图片 URL 清单
    <out_prefix>.replies.json / .replies.md    仅 --replies：评论区原始数据与按赞数排序的列表

接口：FxEmbed（原 FixTweet/FxTwitter）镜像 API，固定主机 api.fxtwitter.com，v2：
    /2/status/<id>          长文
    /2/conversation/<id>    评论区第一页（约 50 条；.replies.md 开头给出下一页游标）

退出码：0 成功；2 用法、抓取或数据错误；3 有原子块未解析（表格等内容可能丢失）。

关键坑（已在实践中验证）：
1. 直接抓 x.com/status/... 只返回 "JavaScript is not available"，必须用镜像 API。
2. article.content.blocks 给出逐段原文数组，可完整还原层级。v1 路径 /<handle>/status/<id>
   已被上游标为遗留接口；v2 的 /2/status/<id> 返回的文章内容与 v1 逐字段相同（2026-12-19 实测）。
3. 长文必须落盘 + python 解析，不要用 WebFetch（60s 超时 + 截断）。
4. 图片 CDN 是 pbs.twimg.com，与文本 API 域名不同，可能单独不通。
5. 图片 URL 必须从 article.media_entities 逐个读取，严禁凭文件名规律推测。
6. 表格与代码块是 type=MARKDOWN 的原子实体，内容在 entityMap[*].value.data.markdown。
   早期版本把所有 atomic 块一律写成 <!-- ATOMIC --> 占位符，导致表格丢失。
   根因是 entityMap 的 key 为字符串、entityRanges 的 key 为整数，类型不一致导致
   实体永远查不到。现已统一类型后再查询；有 data.markdown 就直接输出原文，
   仅对真正的媒体实体保留占位注释。
7. 嵌入推文是 type=TWEET 的原子实体（data.tweetId），导出为指向该推文的引用行。
8. 脚本结尾打印原子块自检计数；有任何原子实体未解析时以退出码 3 结束，不要带着占位符往下翻译。
"""

import http.client
import ipaddress
import json
import re
import socket
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import Counter

API_HOST = "api.fxtwitter.com"
RETRIES = 4
# fake-IP 型 VPN（Clash、sing-box 等的 TUN 模式）把域名解析成 198.18.0.0/15 里的合成地址，由隧道网卡接管。
# 那不是内网服务，所以不拦；环回、链路本地、私网和其余保留地址一律拒绝。
FAKE_IP_RANGE = ipaddress.ip_network("198.18.0.0/15")
STATUS_URL_RE = re.compile(r"(?:x|twitter)\.com/([A-Za-z0-9_]{1,15})/status(?:es)?/(\d+)", re.I)
HANDLE_ID_RE = re.compile(r"([A-Za-z0-9_]{1,15})/status(?:es)?/(\d+)")


class UnsafeTarget(Exception):
    """请求目标不在允许范围内。"""


def check_target(url):
    """发请求前校验目标：只允许 https、只允许固定主机，并拒绝解析到本机、内网或保留地址。

    主机名是写死的常量，请求路径只含数字 ID，调用方无法影响目标主机；校验解析结果防的是
    本机 DNS 被劫持后把请求带进内网。
    """
    parts = urllib.parse.urlsplit(url)
    if parts.scheme != "https":
        raise UnsafeTarget(f"只允许 https：{url}")
    if parts.hostname != API_HOST:
        raise UnsafeTarget(f"只允许访问 {API_HOST}：{url}")
    for info in socket.getaddrinfo(API_HOST, 443, type=socket.SOCK_STREAM):
        ip = ipaddress.ip_address(info[4][0])
        blocked = (ip.is_loopback or ip.is_link_local or ip.is_unspecified or ip.is_multicast
                   or ip.is_reserved or (ip.is_private and ip not in FAKE_IP_RANGE))
        if blocked:
            raise UnsafeTarget(f"{API_HOST} 解析到了不允许访问的地址 {ip}")


class SameHostRedirect(urllib.request.HTTPRedirectHandler):
    """重定向只允许留在同一个 https 主机，最多跟 3 跳。"""
    max_redirections = 3

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check_target(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


OPENER = urllib.request.build_opener(
    SameHostRedirect(),
    urllib.request.HTTPSHandler(context=ssl.create_default_context()),
)


def get_json(path):
    """GET https://api.fxtwitter.com<path>，返回 (解析后的 JSON, 原始文本)。网络错误重试，目标不安全立即失败。"""
    url = f"https://{API_HOST}{path}"
    check_target(url)
    last_err = None
    for attempt in range(1, RETRIES + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with OPENER.open(req, timeout=120) as resp:
                raw = resp.read().decode("utf-8")
            return json.loads(raw), raw
        except urllib.error.HTTPError as e:
            if 400 <= e.code < 500:
                fail(f"镜像站返回 HTTP {e.code}（推文不存在、受保护或链接有误）: {path}")
            last_err = e
        except (urllib.error.URLError, OSError, ValueError, http.client.HTTPException) as e:
            # HTTPException covers a response cut off mid-body (IncompleteRead) and a malformed
            # status line: transport faults, so retry like a dropped connection.
            last_err = e
        print(f"  重试 {attempt}/{RETRIES}: {type(last_err).__name__}", file=sys.stderr)
        time.sleep(2)
    fail(f"抓取失败（镜像站不可达）: {last_err}")


def write_text(path, text):
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def fail(message):
    """用法、抓取或数据错误：把原因打到 stderr，以退出码 2 结束。"""
    print(message, file=sys.stderr)
    raise SystemExit(2)


def parse_status(text):
    """接受推文 URL、`handle/status/<id>` 或纯数字 ID，返回 status id。"""
    text = text.strip()
    m = STATUS_URL_RE.search(text) or HANDLE_ID_RE.fullmatch(text)
    if m:
        return m.group(2)
    if re.fullmatch(r"\d{5,25}", text):
        return text
    fail(f"无法解析推文 URL: {text}")


def render_entity(entity, key):
    """把一个原子实体渲染成一行 Markdown，返回 (行, 类别)。类别计入自检。"""
    data = entity.get("data") or {}
    etype = entity.get("type")
    if etype == "MARKDOWN" and data.get("markdown"):
        # MARKDOWN 实体（表格、代码块）的内容就在 data.markdown，直接输出，不要占位。
        return data["markdown"].strip(), "markdown"
    if etype == "TWEET" and data.get("tweetId"):
        return f"> 嵌入推文：https://x.com/i/status/{data['tweetId']}", "tweet"
    if etype == "MEDIA":
        media = data.get("mediaItems") or []
        media_id = media[0].get("mediaId") if media else None
        return f"<!-- ATOMIC entityKey={key} mediaId={media_id} caption={data.get('caption', '')} -->", "media"
    return f"<!-- ATOMIC entityKey={key} 未解析 type={etype} -->", "unresolved"


def export_article(status, out_prefix):
    """导出 <out_prefix>.md 与 <out_prefix>.meta.txt，返回未解析的原子实体数。"""
    art = status["article"]
    content = art["content"]
    blocks = content["blocks"]
    raw_map = content.get("entityMap") or []
    if not isinstance(raw_map, list):
        fail(
            f"entityMap 不是预期的数组（实际为 {type(raw_map).__name__}），API 结构可能已变，请对照原始 JSON")

    # entityMap 的 key 是字符串，entityRanges 里的 key 是整数，必须统一后再查询，
    # 否则永远查不到实体，表格与媒体信息都会丢。
    entity_map = {str(e.get("key")): e.get("value") or {} for e in raw_map}

    out = []
    counts = Counter()
    block_types = Counter()

    def emit_entities(block):
        """输出块里引用的原子实体；链接类实体不在这里处理，由 meta 文件汇总。"""
        for er in block.get("entityRanges") or []:
            key = str(er.get("key"))
            entity = entity_map.get(key) or {}
            if entity.get("type") == "LINK":
                continue
            line, kind = render_entity(entity, key)
            out.append(line)
            counts[kind] += 1

    for b in blocks:
        btype = b.get("type")
        text = b.get("text", "")
        block_types[btype] += 1
        if btype == "atomic":
            emit_entities(b)
            continue
        if not text.strip():
            out.append("")
        elif btype == "header-one":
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
        # 非原子块里也可能嵌着表格或媒体实体，不能只导出文字
        emit_entities(b)

    write_text(f"{out_prefix}.md", "\n\n".join(out))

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
    entity_types = Counter(v.get("type") for v in entity_map.values())

    # media_entities 给出真实图片 URL（entityMap 里只有 mediaId）
    real_imgs = []
    for m in art.get("media_entities", []):
        mi = m.get("media_info") or {}
        real_imgs.append(mi.get("original_img_url"))

    self_check = (f"原子块自检: 表格/代码块 {counts['markdown']} | 媒体占位 {counts['media']}"
                  f" | 嵌入推文 {counts['tweet']} | 未解析 {counts['unresolved']}")
    meta = []
    meta.append(f"标题: {art.get('title')}")
    author = status.get("author") or {}
    meta.append(f"作者: @{author.get('screen_name')}")
    meta.append(f"作者简介: {author.get('description')}")
    meta.append(f"发布: {status.get('created_at')}")
    meta.append(
        f"浏览: {status.get('views')} | 赞: {status.get('likes')} | 转: {status.get('reposts')}"
        f" | 藏: {status.get('bookmarks')} | 评: {status.get('replies')}")
    meta.append(f"blocks 总数: {len(blocks)} | 类型分布: {dict(block_types)}")
    meta.append(f"entityMap 类型分布: {dict(entity_types)} | LINK={len(links)} MEDIA={len(media_urls)}")
    meta.append(self_check)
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
    write_text(f"{out_prefix}.meta.txt", "\n".join(meta))

    print(f"OK  {out_prefix}.md  ({len(blocks)} blocks)")
    print(f"    图片 {len(real_imgs)} 张 | 链接 {len(links)} 个")
    print(f"    类型: {dict(block_types)}")
    print(f"    {self_check}")
    return counts["unresolved"]


def export_replies(status_id, out_prefix):
    """抓评论区第一页，落盘原始 JSON，并导出按赞数排序的 <out_prefix>.replies.md，返回条数。"""
    data, raw = get_json(f"/2/conversation/{status_id}")
    write_text(f"{out_prefix}.replies.json", raw)
    replies = data.get("replies") or []
    # API 按会话顺序返回（楼中楼混排）；要「热门」就按赞数重排
    ranked = sorted(replies, key=lambda r: r.get("likes") or 0, reverse=True)
    next_cursor = (data.get("cursor") or {}).get("bottom")

    lines = [f"# 评论区（共 {len(replies)} 条，按赞数排序）", ""]
    if next_cursor:
        lines += [f"下一页游标（cursor.bottom）: {next_cursor}", ""]
    for i, r in enumerate(ranked, 1):
        a = r.get("author") or {}
        head = (f"## {i}. @{a.get('screen_name')}（{a.get('name')}）| 赞 {r.get('likes')}"
                f" | 回复 {r.get('replies')} | {r.get('created_at')}")
        parent = (r.get("replying_to") or {}).get("status")
        if parent and parent != status_id:
            head += f" | 回复对象 https://x.com/i/status/{parent}"
        lines += [head, "", (r.get("text") or "").strip(), ""]
        for m in (r.get("media") or {}).get("all") or []:
            lines.append(f"- [{m.get('type')}] {m.get('url')}")
        lines += [f"原文: {r.get('url')}", ""]
    write_text(f"{out_prefix}.replies.md", "\n".join(lines))
    print(f"OK  {out_prefix}.replies.md  ({len(replies)} 条回复)")
    return len(replies)


def main(argv):
    extra = [a for a in argv[2:] if a != "--replies"]
    if len(argv) < 2 or extra:
        print(__doc__)
        if extra:
            print(f"未知参数: {extra}", file=sys.stderr)
        return 2
    status_id = parse_status(argv[0])
    out_prefix = argv[1]

    data, raw = get_json(f"/2/status/{status_id}")
    write_text(f"{out_prefix}.json", raw)
    if data.get("code") != 200:
        fail(f"镜像站返回 code={data.get('code')}: {data.get('message')}")
    status = data.get("status") or {}

    unresolved = 0
    if status.get("article"):
        unresolved = export_article(status, out_prefix)
    else:
        print("该推文不含 X Article 长文：跳过正文导出（普通推文正文见 .json 的 status.text）")

    n_replies = export_replies(status_id, out_prefix) if "--replies" in argv else None
    if not status.get("article") and n_replies is None:
        return 2
    if unresolved:
        print(
            f"有 {unresolved} 个原子块未解析，表格等内容可能丢失；对照 {out_prefix}.json 查清原因后再继续",
            file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
