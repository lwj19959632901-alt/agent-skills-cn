#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Offline tests for the two scripts of x-article-translate.

Run from the repository root; no network access is needed:

    python -B -m unittest discover -s tests -v

The tests load the scripts straight from skills/x-article-translate/scripts/, feed them small
fixtures shaped like the mirror API's responses, and run the delivery checker as a subprocess.
The same file serves the Chinese and the English edition: everything it looks for is either
language-neutral or read from the two per-edition strings below.
"""
import contextlib
import copy
import http.client
import importlib.util
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

SCRIPTS = Path(__file__).resolve().parents[1] / "skills" / "x-article-translate" / "scripts"
FETCH = SCRIPTS / "fetch_x_article.py"
VERIFY = SCRIPTS / "verify_delivery.py"
CHINESE = "原子块自检" in FETCH.read_text(encoding="utf-8")
SELF_CHECK_CLEAN = "未解析 0" if CHINESE else "unresolved 0"
UNKNOWN_OPTION = "未知参数" if CHINESE else "Unknown option"

TABLE = "| 模块 | 始终生效 |\n|---|---|\n| 角色定义 | 是 |"
INLINE_TABLE = "| 接入方式 | 成本 |\n|---|---|\n| A | 低 |\n| B | 高 |"
CODE = "```python\nprint(1)\n```"


def _entity(key, etype, **data):
    return {"key": str(key), "value": {"type": etype, "data": data}}


def _block(btype, text="", ranges=()):
    b = {"type": btype, "text": text}
    if ranges:
        b["entityRanges"] = [{"key": k, "length": 1, "offset": 0} for k in ranges]
    return b


# Shaped like /2/status/<id>: entityMap keys are strings, entityRanges keys are integers.
ARTICLE = {"code": 200, "status": {
    "article": {
        "title": "T",
        "media_entities": [{"media_id": "m1", "media_info": {"original_img_url": "https://pbs.twimg.com/x.png"}}],
        "content": {
            "blocks": [
                _block("header-one", "标题"),
                _block("unstyled", "正文一段", ranges=[7]),
                _block("atomic", " ", ranges=[0]),
                _block("atomic", " ", ranges=[1]),
                _block("atomic", " ", ranges=[2]),
                _block("atomic", " ", ranges=[3]),
                _block("unstyled", "段内嵌表", ranges=[4]),
                _block("blockquote", "引用"),
                _block("unordered-list-item", "条目"),
            ],
            "entityMap": [
                _entity(0, "MARKDOWN", markdown=TABLE),
                _entity(1, "MARKDOWN", markdown=CODE),
                _entity(2, "TWEET", tweetId="999888777"),
                _entity(3, "MEDIA", mediaItems=[{"mediaId": "m1"}], caption="图"),
                _entity(4, "MARKDOWN", markdown=INLINE_TABLE),
                _entity(7, "LINK", url="https://example.com/a"),
            ],
        },
    },
    "author": {"screen_name": "someone", "description": "bio"},
    "created_at": "Tue Dec 08 18:31:45 +0000 2026",
    "views": 1, "likes": 2, "reposts": 3, "bookmarks": 4, "replies": 5,
}}
CONVERSATION = {"code": 200, "cursor": {"bottom": "CUR"}, "replies": [
    {"author": {"screen_name": "a", "name": "A"}, "text": "low", "likes": 5, "replies": 0, "created_at": "d1",
     "url": "u1", "replying_to": {"status": "123456"}, "media": {"all": []}},
    {"author": {"screen_name": "b", "name": "B"}, "text": "high", "likes": 50, "replies": 2, "created_at": "d2",
     "url": "u2", "replying_to": {"status": "111"},
     "media": {"all": [{"type": "image", "url": "https://pbs.twimg.com/media/zz.jpg"}]}},
    {"author": {"screen_name": "c", "name": "C"}, "text": "mid", "likes": 20, "replies": 0, "created_at": "d3",
     "url": "u3", "replying_to": {"status": "123456"}, "media": {"all": []}},
]}
PLAIN_TWEET = {"code": 200, "status": {"text": "plain"}}


def load_fetch():
    spec = importlib.util.spec_from_file_location("fetch_x_article", FETCH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def run(cmd):
    """Run a command given as an explicit argument list (no shell)."""
    p = subprocess.run(cmd, capture_output=True, timeout=120)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


class ScratchCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def write(self, name, text):
        path = self.dir / name
        path.write_bytes(text.encode("utf-8"))
        return path


class FetchExportTests(ScratchCase):
    def setUp(self):
        super().setUp()
        self.mod = load_fetch()

    def export(self, data, name):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            unresolved = self.mod.export_article(copy.deepcopy(data["status"]), str(self.dir / name))
        return unresolved, (self.dir / f"{name}.md").read_text(encoding="utf-8"), \
            (self.dir / f"{name}.meta.txt").read_text(encoding="utf-8"), out.getvalue()

    def test_tables_and_code_blocks_are_exported_verbatim(self):
        unresolved, md, _, _ = self.export(ARTICLE, "ok")
        self.assertEqual(unresolved, 0)
        self.assertIn(TABLE, md)
        self.assertIn(CODE, md)

    def test_embedded_tweet_becomes_a_reference_not_a_placeholder(self):
        _, md, _, _ = self.export(ARTICLE, "ok")
        self.assertIn("https://x.com/i/status/999888777", md)

    def test_real_media_keeps_its_placeholder_comment(self):
        _, md, _, _ = self.export(ARTICLE, "ok")
        self.assertIn("<!-- ATOMIC entityKey=3 mediaId=m1 caption=图 -->", md)

    def test_table_embedded_in_a_text_block_is_exported_after_that_text(self):
        _, md, _, _ = self.export(ARTICLE, "ok")
        self.assertLess(md.index("段内嵌表"), md.index(INLINE_TABLE))
        self.assertLess(md.index(INLINE_TABLE), md.index("> 引用"))

    def test_self_check_counts(self):
        _, _, meta, out = self.export(ARTICLE, "ok")
        self.assertIn(SELF_CHECK_CLEAN, meta)
        self.assertIn(SELF_CHECK_CLEAN, out)

    def test_block_types_are_exported(self):
        _, md, _, _ = self.export(ARTICLE, "ok")
        self.assertEqual(md.count("\n# 标题"), 1)
        self.assertIn("> 引用", md)
        self.assertIn("- 条目", md)

    def test_dangling_entity_is_reported_as_unresolved(self):
        broken = copy.deepcopy(ARTICLE)
        broken["status"]["article"]["content"]["blocks"].append(_block("atomic", " ", ranges=[99]))
        unresolved, md, _, _ = self.export(broken, "broken")
        self.assertEqual(unresolved, 1)
        self.assertIn("entityKey=99", md)
        self.assertIn("type=None", md)

    def test_entity_map_that_is_not_a_list_is_refused(self):
        odd = copy.deepcopy(ARTICLE)
        odd["status"]["article"]["content"]["entityMap"] = {"0": _entity(0, "MARKDOWN", markdown=TABLE)["value"]}
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as caught:
                self.mod.export_article(odd["status"], str(self.dir / "odd"))
        self.assertEqual(caught.exception.code, 2)


class FetchMainTests(ScratchCase):
    def setUp(self):
        super().setUp()
        self.mod = load_fetch()

    def serve(self, status, conversation=None):
        responses = {"/2/status/123456": status}
        if conversation is not None:
            responses["/2/conversation/123456"] = conversation

        def fake(path):
            data = responses[path]
            return copy.deepcopy(data), json.dumps(data)
        self.mod.get_json = fake

    def call(self, args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = self.mod.main(args)
        return rc, out.getvalue()

    def test_clean_article_with_replies_exits_zero(self):
        self.serve(ARTICLE, CONVERSATION)
        rc, out = self.call(["https://x.com/foo/status/123456", str(self.dir / "a"), "--replies"])
        self.assertEqual(rc, 0)
        replies = (self.dir / "a.replies.md").read_text(encoding="utf-8")
        self.assertLess(replies.index("## 1. @b"), replies.index("## 2. @c"))
        self.assertLess(replies.index("## 2. @c"), replies.index("## 3. @a"))
        self.assertIn("CUR", replies)
        self.assertIn("https://x.com/i/status/111", replies)
        self.assertIn("- [image] https://pbs.twimg.com/media/zz.jpg", replies)
        self.assertTrue((self.dir / "a.replies.json").is_file())

    def test_unresolved_block_stops_the_pipeline_with_exit_3(self):
        broken = copy.deepcopy(ARTICLE)
        broken["status"]["article"]["content"]["blocks"].append(_block("atomic", " ", ranges=[99]))
        self.serve(broken)
        with contextlib.redirect_stderr(io.StringIO()):
            rc, _ = self.call(["123456", str(self.dir / "b")])
        self.assertEqual(rc, 3)

    def test_api_error_exits_2(self):
        self.serve({"code": 401, "message": "not found"})
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as caught:
                self.call(["123456", str(self.dir / "c")])
        self.assertEqual(caught.exception.code, 2)

    def test_plain_tweet_needs_replies(self):
        self.serve(PLAIN_TWEET)
        rc, _ = self.call(["123456", str(self.dir / "d")])
        self.assertEqual(rc, 2)
        self.serve(PLAIN_TWEET, CONVERSATION)
        rc, _ = self.call(["123456", str(self.dir / "e"), "--replies"])
        self.assertEqual(rc, 0)

    def test_bad_arguments_exit_2(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(self.call(["123456", str(self.dir / "f"), "--bogus"])[0], 2)
        self.assertEqual(self.call(["123456"])[0], 2)
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as caught:
                self.mod.parse_status("not a tweet url")
        self.assertEqual(caught.exception.code, 2)

    def test_status_id_forms(self):
        self.assertEqual(self.mod.parse_status("https://x.com/foo/status/123456"), "123456")
        self.assertEqual(self.mod.parse_status("foo/status/123456"), "123456")
        self.assertEqual(self.mod.parse_status("123456"), "123456")


class FetchRetryTests(unittest.TestCase):
    """A response cut off mid-body is a transport fault and must be retried, not crash the run."""

    class Response:
        def __init__(self, body):
            self.body = body

        def read(self):
            if isinstance(self.body, Exception):
                raise self.body
            return self.body

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

    class Opener:
        def __init__(self, bodies):
            self.bodies = iter(bodies)
            self.calls = 0

        def open(self, req, timeout=None):
            self.calls += 1
            return FetchRetryTests.Response(next(self.bodies))

    def setUp(self):
        self.mod = load_fetch()
        self.mod.time.sleep = lambda seconds: None
        self.checked = []
        self.mod.check_target = self.checked.append

    def test_truncated_response_is_retried(self):
        cut = http.client.IncompleteRead(b'{"code": 2', 100)
        self.mod.OPENER = self.Opener([cut, cut, b'{"code": 200}'])
        data, raw = self.mod.get_json("/2/status/123456")
        self.assertEqual((data, raw, self.mod.OPENER.calls), ({"code": 200}, '{"code": 200}', 3))
        self.assertEqual(self.checked, ["https://api.fxtwitter.com/2/status/123456"])

    def test_persistent_truncation_fails_with_exit_2(self):
        cut = http.client.IncompleteRead(b"", 100)
        self.mod.OPENER = self.Opener([cut] * self.mod.RETRIES)
        with contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit) as caught:
                self.mod.get_json("/2/status/123456")
        self.assertEqual((caught.exception.code, self.mod.OPENER.calls), (2, self.mod.RETRIES))


class RequestGuardTests(unittest.TestCase):
    def setUp(self):
        self.mod = load_fetch()

    def test_only_the_mirror_host_over_https(self):
        for url in ("http://api.fxtwitter.com/2/status/1", "https://example.com/2/status/1",
                    "https://localhost/x", "https://127.0.0.1/x", "http://169.254.169.254/latest/meta-data"):
            with self.assertRaises(self.mod.UnsafeTarget, msg=url):
                self.mod.check_target(url)

    def test_tls_verification_is_on_and_redirects_are_capped(self):
        source = FETCH.read_text(encoding="utf-8")
        self.assertNotIn("CERT_NONE", source)
        self.assertNotIn("check_hostname = False", source)
        self.assertEqual(self.mod.SameHostRedirect.max_redirections, 3)


class FetchEntryPointTests(ScratchCase):
    """The real command-line entry point, which the direct main() calls above bypass."""

    def test_usage_without_arguments(self):
        rc, out, _ = run([sys.executable, "-B", str(FETCH)])
        self.assertEqual(rc, 2)
        self.assertIn("replies", out)

    def test_output_prefix_is_not_mistaken_for_an_option(self):
        rc, _, err = run([sys.executable, "-B", str(FETCH), "not-a-tweet-url", str(self.dir / "out"), "--replies"])
        self.assertEqual(rc, 2)
        self.assertNotIn(UNKNOWN_OPTION, err)


GOOD_CSS = (".num{color:var(--ink)}\n.tw{overflow-x:auto}\n"
            "@media (prefers-color-scheme:dark){:root{--ink:#eee}}\n@media print{.x{display:none}}")


def html_doc(body, css=GOOD_CSS, title="某标题"):
    return ('<!doctype html><html><head><meta charset="utf-8"><title>' + title + '</title><style>' + css
            + '</style></head><body><main>' + body + '</main><footer>免责声明：仅供参考。</footer></body></html>')


TABLE_HTML = '<div class="tw"><table><tr><td class="num">1</td></tr></table></div>'


class VerifyDeliveryTests(ScratchCase):
    def verify(self, args):
        return run([sys.executable, "-B", str(VERIFY), *[str(a) for a in args]])

    def problems(self, out):
        return " / ".join(line.strip() for line in out.split("\n") if "✗" in line)

    def test_clean_translation_passes(self):
        path = self.write("ok.md", "# 标题\n\n这是译文。「引号」\n\n![图](data:image/svg+xml;base64,AAAA)\n\n---\n原文：https://x.com/a/status/1\n")
        rc, out, _ = self.verify([path])
        self.assertEqual(rc, 0, self.problems(out))

    def test_translation_problems_are_caught(self):
        cases = {
            "word.md": ("# 标题\n\n核心观点是……\n", "'核心观点': 1"),
            "atomic.md": ("# 标题\n\n译文。\n\n<!-- ATOMIC entityKey=3 mediaId=m caption= -->\n", "ATOMIC"),
            "quote.md": ('# 标题\n\n他说"你好"。\n', "ASCII"),
            "unit.md": ("# 标题\n\n估值 15.6 billion 美元。\n", "['billion']"),
        }
        for name, (text, token) in cases.items():
            with self.subTest(name=name):
                rc, out, _ = self.verify([self.write(name, text)])
                self.assertEqual(rc, 1)
                self.assertIn(token, self.problems(out))

    def test_clean_report_passes(self):
        good = html_doc('<section><p class="num">x</p>' + TABLE_HTML + TABLE_HTML + '</section>')
        multi = html_doc('<section><div class="tw wide"><table><tr><td class="num">1</td></tr></table></div></section>',
                         css=GOOD_CSS + "\n.wide{margin:0}")
        for name, text in (("good.html", good), ("multi.html", multi)):
            with self.subTest(name=name):
                rc, out, _ = self.verify(["--html", self.write(name, text)])
                self.assertEqual(rc, 0, self.problems(out))

    def test_report_problems_are_caught(self):
        cases = {
            # .n is a substring of .num: a substring test would let this pass
            "class.html": (html_doc('<section><p class="n">x</p>' + TABLE_HTML + '</section>'), "['n']"),
            "wrap.html": (html_doc('<section>' + TABLE_HTML + '<table><tr><td class="num">2</td></tr></table></section>'), "2"),
            "tag.html": (html_doc('<section><p>' + TABLE_HTML + '</p></section></section>'), "section"),
            "title.html": (html_doc('<section>' + TABLE_HTML + '</section>', title="解读报告"), "解读报告"),
        }
        for name, (text, token) in cases.items():
            with self.subTest(name=name):
                rc, out, _ = self.verify(["--html", self.write(name, text)])
                self.assertEqual(rc, 1)
                self.assertIn(token, self.problems(out))


if __name__ == "__main__":
    unittest.main()
