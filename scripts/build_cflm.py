#!/usr/bin/env python3
"""
build_cflm.py — Builds Caffee's compact Modified Kneser-Ney 3-gram Language Model (.cflm v1).

Usage:
  python3 scripts/build_cflm.py \
      --corpora-dir /path/to/corpora \
      --output Caffee/Resources/caffee-vi-en.cflm \
      --max-bigrams 200000 \
      --max-trigrams 480000
"""

import argparse
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
import unicodedata
from collections import Counter
from pathlib import Path

FLAG_VIETNAMESE = 1 << 0
FLAG_ENGLISH = 1 << 1
FLAG_PROTECTED_ABBREV = 1 << 2

# ---------------------------------------------------------------------------
# 1. Exact Vietnamese Syllable Model (mirrors CaffeeTests/CorpusTests.swift)
# ---------------------------------------------------------------------------

TONES = [
    ("", False),        # ngang
    ("\u0301", True),   # sắc
    ("\u0300", False),  # huyền
    ("\u0309", False),  # hỏi
    ("\u0303", False),  # ngã
    ("\u0323", True),   # nặng
]

STOP_CODAS = {"c", "ch", "p", "t"}
ALL_CODAS = ["c", "ch", "m", "n", "ng", "nh", "p", "t"]

PLAIN_NUCLEI = [
    ("a", [""] + ALL_CODAS),
    ("ă", ["c", "m", "n", "ng", "p", "t"]),
    ("â", ["c", "m", "n", "ng", "p", "t"]),
    ("e", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ê", ["", "ch", "m", "n", "nh", "p", "t"]),
    ("i", ["", "ch", "m", "n", "nh", "p", "t"]),
    ("o", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ô", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ơ", ["", "m", "n", "p", "t"]),
    ("u", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ư", ["", "c", "m", "n", "ng", "t"]),
    ("ai", [""]), ("ao", [""]), ("au", [""]), ("ay", [""]), ("âu", [""]), ("ây", [""]),
    ("eo", [""]), ("êu", [""]), ("ia", [""]), ("iu", [""]), ("oi", [""]), ("ôi", [""]),
    ("ơi", [""]), ("ua", [""]), ("ui", [""]), ("ưa", [""]), ("ưi", [""]), ("ưu", [""]),
    ("iê", ["c", "m", "n", "ng", "p", "t"]),
    ("iêu", [""]),
    ("uô", ["c", "m", "n", "ng", "t"]),
    ("uôi", [""]),
    ("ươ", ["c", "m", "n", "ng", "p", "t"]),
    ("ươi", [""]), ("ươu", [""]),
    # Extra legitimate Vietnamese loan/colloquial nuclei (boóng, soóc, xoòng, yến, yêu)
    ("oo", ["c", "ng"]),
    ("y", ["", "n", "t"]),
    ("yê", ["n", "t", "m", "u"]),
    ("yêu", [""]),
]

GLIDE_NUCLEI = [
    ("oa", [""] + ALL_CODAS),
    ("oă", ["c", "n", "ng", "t"]),
    ("oe", ["", "n", "t"]),
    ("oeo", [""]),
    ("oai", [""]), ("oao", [""]), ("oay", [""]), ("uây", [""]),
    ("uâ", ["n", "ng", "t"]),
    ("uê", ["", "nh", "ch", "n", "t"]),
    ("uy", ["", "nh", "ch", "p", "t", "n"]),
    ("uyê", ["n", "t"]),
    ("uya", [""]), ("uyu", [""]),
]

GLIDE_ONSETS = ["", "h", "kh", "l", "ng", "nh", "th", "t", "x", "ch", "đ", "d", "s", "tr", "k", "b", "c", "g", "m", "n", "ph", "r", "v"]

QU_NUCLEI = [
    ("a", [""] + ALL_CODAS), ("ă", ["c", "n", "ng", "t"]), ("â", ["n", "ng", "t"]),
    ("e", ["", "n", "t", "o"]), ("ê", ["", "nh", "ch", "n", "t"]), ("ơ", [""]),
    ("y", ["", "nh", "ch", "t", "n"]), ("yê", ["n", "t"]), ("ya", [""]),
    ("ai", [""]), ("ay", [""]), ("ao", [""]), ("au", [""]), ("ây", [""]), ("eo", [""]),
]

GI_NUCLEI = [
    ("a", [""] + ALL_CODAS), ("ă", ["c", "m", "n", "ng", "p", "t"]),
    ("â", ["c", "m", "n", "ng", "p", "t"]), ("e", ["", "n", "t", "m"]),
    ("ê", ["", "c", "ch", "m", "n", "ng", "nh", "p", "t"]),
    ("o", ["", "c", "m", "n", "ng", "p", "t"]), ("ô", ["", "c", "m", "n", "ng", "t"]),
    ("ơ", ["", "n", "t", "m"]), ("u", ["", "c", "m", "n", "ng", "p", "t"]),
    ("ư", ["", "n", "ng"]), ("ai", [""]), ("au", [""]), ("ay", [""]),
    ("ao", [""]), ("âu", [""]), ("ây", [""]), ("eo", [""]), ("êu", [""]),
    ("oi", [""]), ("ôi", [""]), ("ơi", [""]), ("ua", [""]), ("ui", [""]),
    ("ưa", [""]), ("ưi", [""]), ("ưu", [""]),
    ("uô", ["c", "m", "n", "ng", "t"]), ("ươ", ["c", "m", "n", "ng", "p", "t"]),
    ("uôi", [""]), ("ươi", [""]), ("ươu", [""]),
]

ONSETS = [
    "", "b", "c", "ch", "d", "đ", "g", "gh", "gi", "h", "k", "kh", "l", "m", "n", "ng", "ngh",
    "nh", "p", "ph", "qu", "r", "s", "t", "th", "tr", "v", "x",
]


def nuclei_for(onset: str):
    back = set("aăâoôơuư")
    front = set("eêi")
    if onset == "c":
        return [x for x in PLAIN_NUCLEI if x[0][0] in back]
    if onset == "k":
        return [x for x in PLAIN_NUCLEI if x[0][0] in front or x[0] in ("iê", "iêu", "y", "yê", "yêu")]
    if onset == "g":
        return [x for x in PLAIN_NUCLEI if x[0][0] in back and x[0] not in ("ua", "uô", "uôi")] + [
            ("i", ["", "ch", "m", "n", "nh", "p", "t"])
        ]
    if onset == "ng":
        return [x for x in PLAIN_NUCLEI if x[0][0] in back and x[0] not in ("ua", "uô", "uôi")]
    if onset in ("gh", "ngh"):
        return [x for x in PLAIN_NUCLEI if (x[0][0] in front or x[0] in ("iê", "iêu")) and x[0] not in ("ia", "iu")]
    if onset == "qu":
        return QU_NUCLEI
    if onset == "gi":
        return GI_NUCLEI
    return PLAIN_NUCLEI


def tone_index(nucleus: str, has_coda: bool, new_style: bool = False) -> int:
    marked = [i for i, ch in enumerate(nucleus) if ch in "ăâêôơư"]
    if marked:
        return marked[-1]
    if len(nucleus) == 1:
        return 0
    if len(nucleus) == 2:
        if has_coda:
            return 1
        if new_style and nucleus in ("oa", "oe", "uy"):
            return 1
        return 0
    return 1


def build_vietnamese_syllables_and_tone_map():
    """Returns (valid_canonical_syllables, new_style_to_old_style_map)."""
    valid = set()
    tone_map = {}

    def add_syllable(onset, nucleus, coda, tone_idx):
        comb = TONES[tone_idx][0]
        # Canonical (old / firstVowel style: hòa, thủy, khỏe)
        idx_old = tone_index(nucleus, bool(coda), new_style=False)
        chars_old = list(nucleus)
        chars_old[idx_old] = unicodedata.normalize("NFC", chars_old[idx_old] + comb)
        w_old = unicodedata.normalize("NFC", onset + "".join(chars_old) + coda)
        valid.add(w_old)

        # Alternate (new / secondVowel style: hoà, thuỷ, khoẻ)
        if tone_idx != 0 and not coda and nucleus in ("oa", "oe", "uy"):
            idx_new = tone_index(nucleus, False, new_style=True)
            if idx_new != idx_old:
                chars_new = list(nucleus)
                chars_new[idx_new] = unicodedata.normalize("NFC", chars_new[idx_new] + comb)
                w_new = unicodedata.normalize("NFC", onset + "".join(chars_new) + coda)
                if w_new != w_old:
                    tone_map[w_new] = w_old

    def emit(onset, nucleus, codas):
        for coda in codas:
            for ti, (_, ok_stop) in enumerate(TONES):
                if coda in STOP_CODAS and not ok_stop:
                    continue
                add_syllable(onset, nucleus, coda, ti)

    for onset in ONSETS:
        for nucleus, codas in nuclei_for(onset):
            emit(onset, nucleus, codas)
    for onset in GLIDE_ONSETS:
        for nucleus, codas in GLIDE_NUCLEI:
            if onset == "d" and nucleus == "oe":
                continue
            emit(onset, nucleus, codas)

    # Common valid Vietnamese loanwords / colloquial syllables with foreign consonants or special spelling
    extras = {
        "gì", "giềng", "giết", "giếng", "giễu", "giễu", "gìn",
        "quý", "quỳ", "quỷ", "quỹ", "quỵ", "quyết", "quyền", "quyển", "quyển", "quyện",
        "boóng", "soóc", "xoòng", "buýt", "tuýp", "sếp", "típ", "lít", "mít", "pin", "sô", "rô",
        "vôn", "oát", "kilô", "xăng", "ga", "gôn", "gốp", "pô", "lô", "mô", "bô", "tô",
        "zô", "zậy", "dzậy", "ừ", "ờ", "à", "ơ", "ư", "ồ", "ủa", "ối", "ái", "ây",
    }
    valid.update(unicodedata.normalize("NFC", w) for w in extras)

    # Extra manual tone-style canonical mappings (including qu- variants & gi- variants)
    for alt, canon in [
        ("quí", "quý"), ("quì", "quỳ"), ("quỉ", "quỷ"), ("quĩ", "quỹ"), ("quị", "quỵ"),
        ("kĩ", "ký"), ("lí", "lý"), ("mĩ", "mỹ"), ("kì", "kỳ"),
        ("hoà", "hòa"), ("hoá", "hóa"), ("hoả", "hỏa"), ("hoã", "hõa"), ("hoạ", "họa"),
        ("toà", "tòa"), ("toá", "tóa"), ("toả", "tỏa"), ("toạ", "tọa"),
        ("khoá", "khóa"), ("khoả", "khỏa"), ("khoẻ", "khỏe"), ("khoè", "khòe"),
        ("xoá", "xóa"), ("xoè", "xòe"), ("loá", "lóa"), ("loà", "lòa"), ("loè", "lòe"),
        ("nhoà", "nhòa"), ("nhoè", "nhòe"), ("đoá", "đóa"), ("đoà", "đòa"), ("đoạ", "đọa"),
        ("thoả", "thỏa"), ("thoá", "thóa"), ("doạ", "dọa"), ("loạ", "lọa"),
        ("thuỷ", "thủy"), ("thuý", "thúy"), ("thuỳ", "thùy"), ("thuỵ", "thụy"),
        ("huỷ", "hủy"), ("huý", "húy"), ("huỳ", "hùy"), ("huỵ", "hụy"),
        ("tuý", "túy"), ("tuỳ", "tùy"), ("tuỷ", "tủy"), ("tuỵ", "tụy"),
        ("luỹ", "lũy"), ("luý", "lúy"), ("luỳ", "lùy"), ("luỵ", "lụy"),
        ("nguỵ", "ngụy"), ("suý", "súy"), ("suỳ", "sùy"), ("suỵ", "sụy"),
        ("xuý", "xúy"), ("xuỳ", "xùy"), ("xuỵ", "xụy"),
        ("choé", "chóe"), ("choè", "chòe"), ("toé", "tóe"), ("toè", "tòe"),
    ]:
        a_nfc = unicodedata.normalize("NFC", alt)
        c_nfc = unicodedata.normalize("NFC", canon)
        if c_nfc in valid:
            tone_map[a_nfc] = c_nfc

    return valid, tone_map


PROTECTED_ABBREVS = {
    # Vietnamese short chat/messaging abbreviations
    "ko", "dc", "đc", "ok", "oke", "oki", "okie", "uk", "uh", "ah", "cx", "vs", "ntn", "mng",
    "ib", "rep", "cty", "sdt", "stk", "tks", "thx", "pls", "plz", "btw", "fyi", "imo", "asap",
    "tldr", "wip", "lgtm", "eta", "poc", "mvp", "hn", "hcm", "sg", "vn", "fb", "gg", "ig",
    "zalo", "momo", "tiki", "shopee", "caffee", "macos", "iphone", "ipad", "airpods",
    # Tech / dev / business short acronyms
    "pr", "mr", "id", "ui", "ux", "db", "ai", "ml", "dl", "cv", "it", "qa", "qc", "ci", "cd",
    "hr", "pm", "am", "tv", "pc", "os", "ip", "io", "js", "ts", "py", "go", "rs", "md", "sh",
    "cm", "km", "kg", "gb", "mb", "kb", "tb", "ms", "ns", "hz", "px", "em", "rem", "vw", "vh",
    "ceo", "cto", "cfo", "coo", "kpi", "okr", "roi", "b2b", "b2c", "saas",
    "api", "sdk", "cli", "gui", "ide", "sql", "css", "dom", "svg", "png", "jpg", "gif", "pdf",
    "zip", "dmg", "pkg", "app", "url", "uri", "dns", "vpn", "ssh", "tls", "ssl", "jwt", "tcp",
    "udp", "http", "https", "ftp", "smtp", "imap", "rest", "grpc", "json", "yaml", "toml", "xml",
    "html", "utf", "ascii", "ram", "cpu", "gpu", "ssd", "hdd", "usb", "led", "lcd", "sim", "sms",
    "otp", "atm", "vat", "dev", "ops", "sec", "prod", "env", "var", "let", "def", "fn", "int",
    "str", "nil", "null", "true", "false", "git", "npm", "pip", "brew", "vim", "zsh", "bash",
    "awk", "sed", "grep", "curl", "sudo", "chmod", "chown", "mkdir", "grep", "diff", "log",
    "k8s", "aws", "gcp", "s3", "ec2", "iam", "vpc", "cdn", "waf", "ddos", "xss", "csrf",
}

CURATED_TECH_ENGLISH = {
    "fix", "for", "was", "is", "of", "if", "us", "as", "or", "are", "were", "the", "and", "that",
    "this", "with", "from", "have", "has", "had", "not", "but", "what", "when", "where", "which",
    "who", "why", "how", "can", "will", "would", "could", "should", "may", "might", "must",
    "file", "files", "folder", "code", "bug", "bugs", "pull", "push", "merge", "branch", "commit",
    "commits", "rebase", "cherry", "pick", "stash", "clone", "fetch", "checkout", "diff", "patch",
    "deploy", "deployed", "deploying", "deployment", "build", "built", "building", "test", "tests",
    "testing", "unit", "integration", "release", "version", "update", "updated", "upgrade",
    "server", "client", "backend", "frontend", "fullstack", "database", "query", "queries",
    "schema", "table", "index", "cache", "redis", "postgres", "mysql", "sqlite", "mongo",
    "docker", "container", "kubernetes", "cluster", "node", "pod", "service", "ingress",
    "swift", "swiftui", "xcode", "appkit", "cocoa", "coreml", "metal", "clang", "llvm",
    "python", "rust", "golang", "typescript", "javascript", "react", "nextjs", "vue", "angular",
    "tailwind", "webpack", "vite", "eslint", "prettier", "jest", "pytest", "vitest",
    "async", "await", "struct", "class", "enum", "protocol", "actor", "func", "function",
    "return", "import", "export", "const", "static", "private", "public", "internal", "guard",
    "optional", "nil", "null", "undefined", "error", "errors", "warning", "exception", "crash",
    "debug", "debugger", "breakpoint", "profile", "benchmark", "latency", "throughput", "memory",
    "leak", "thread", "queue", "lock", "mutex", "atomic", "concurrency", "parallel", "batch",
    "token", "tokens", "auth", "oauth", "login", "logout", "signup", "password", "secret", "key",
    "admin", "user", "users", "account", "profile", "role", "permission", "policy", "scope",
    "config", "configuration", "setting", "settings", "option", "options", "flag", "flags",
    "script", "scripts", "terminal", "shell", "command", "process", "daemon", "worker", "cron",
    "mail", "email", "inbox", "reply", "forward", "attach", "attachment", "link", "links",
    "chat", "call", "meeting", "zoom", "meet", "slack", "discord", "teams", "notion", "figma",
    "jira", "linear", "github", "gitlab", "bitbucket", "vercel", "cloudflare", "supabase",
    "cursor", "claude", "gemini", "chatgpt", "openai", "anthropic", "copilot", "agent", "prompt",
    "model", "models", "dataset", "corpus", "train", "training", "eval", "metric", "score",
    "check", "checked", "checking", "review", "reviewed", "approve", "approved", "reject",
    "comment", "issue", "issues", "ticket", "sprint", "backlog", "roadmap", "milestone", "demo",
    "feature", "features", "hotfix", "refactor", "cleanup", "polish", "optimize", "performance",
    "core", "more", "here", "there", "care", "share", "make", "take", "use", "used", "using",
    "work", "working", "done", "ready", "draft", "open", "close", "closed", "pending", "active",
    "start", "stop", "run", "running", "restart", "reset", "clear", "clean", "sync", "load",
    "save", "saved", "export", "import", "backup", "restore", "copy", "paste", "undo", "redo",
    "search", "filter", "sort", "list", "grid", "card", "modal", "sheet", "popup", "menu", "tab",
    "button", "input", "form", "field", "label", "badge", "icon", "theme", "dark", "light",
    "font", "color", "style", "layout", "width", "height", "margin", "padding", "border",
    "text", "string", "number", "array", "map", "set", "dict", "object", "value", "type", "data",
    "info", "status", "state", "event", "events", "hook", "callback", "handler", "listener",
    "request", "response", "header", "body", "payload", "endpoint", "route", "router", "proxy",
    "gateway", "webhook", "socket", "stream", "buffer", "chunk", "frame", "packet", "port",
    "host", "domain", "path", "root", "home", "local", "remote", "cloud", "edge", "region",
    "google", "apple", "chrome", "safari", "firefox", "arc", "edge", "brave", "electron",
    "fox", "far", "fur", "war", "wax", "box", "tax", "max", "min", "mix", "six", "bar", "car",
    "star", "part", "fast", "last", "past", "best", "next", "first", "second", "third", "final",
    "new", "old", "good", "bad", "high", "low", "big", "small", "long", "short", "full", "empty",
    "main", "master", "stage", "staging", "preview", "canary", "beta", "alpha", "stable",
    "hello", "thanks", "thank", "please", "sorry", "yes", "no", "maybe", "sure", "great", "nice",
    "cool", "fine", "good", "morning", "afternoon", "evening", "night", "today", "tomorrow",
    "week", "month", "year", "time", "date", "hour", "minute", "second", "now", "later", "soon",
}

# Clean conversational Vietnamese & realistic bilingual dev/office sentences
# Boosted mildly to bridge news/wiki corpus with daily macOS typing
CURATED_BILINGUAL_SENTENCES = [
    # Daily Vietnamese conversational & common real-word disambiguation patterns
    "tôi đang làm việc ở văn phòng",
    "tôi đang đi học ở trường",
    "tôi đi học tiếng anh mỗi tối",
    "tôi muốn đi ăn trưa cùng mọi người",
    "chào bạn tôi là khánh",
    "chào anh tôi vừa gửi tài liệu rồi",
    "vào buổi tối trời mát lắm",
    "tối nay chúng ta đi ăn nhé",
    "buổi sáng hôm nay trời rất đẹp",
    "không có gì đâu bạn ơi",
    "không sao đâu cứ làm từ từ thôi",
    "cảm ơn bạn rất nhiều nhé",
    "cảm ơn anh đã hỗ trợ em",
    "được rồi để mình kiểm tra lại",
    "được rồi cảm ơn bạn nhiều",
    "rất vui được gặp lại bạn hôm nay",
    "anh ấy nói chuyện rất dễ thương",
    "bạn có thể gửi lại cho mình được không",
    "mình không biết tại sao nó bị lỗi",
    "bạn đang làm gì thế",
    "mọi người đang họp trong phòng họp",
    "chúng ta cần hoàn thành trước thứ sáu",
    "hôm nay có nhiều việc cần xử lý",
    "để tôi xem lại phần này một chút",
    "cái này cũng khá ổn rồi đấy",
    "nhưng mà tôi thấy vẫn còn vài chỗ chưa hợp lý",
    "những thay đổi này giúp tốc độ nhanh hơn nhiều",
    "người dùng có thể bật tắt trong phần cài đặt",
    "công việc hôm nay tiến triển rất tốt",
    "hãy kiểm tra kỹ trước khi gửi cho khách hàng",
    "mình vừa mới về đến nhà xong",
    "lát nữa mình gọi lại cho bạn nhé",
    "tuần sau chúng ta sẽ bắt đầu giai đoạn mới",
    "trong trường hợp này ta nên giữ nguyên",
    "đúng rồi đó chính là chỗ cần sửa",
    "phần này viết rất rõ ràng và dễ hiểu",
    "tủ đựng hộc bàn làm việc",
    "con cò bay lả bay la",
    "nối dây điện cẩn thận",
    "ống thép không gỉ rất bền",
    "nhà nước ban hành chính sách mới",
    "chính phủ tập trung phát triển kinh tế",
    "thời tiết hôm nay nắng nóng",
    "cuối tuần này đi uống cà phê không",
    "uống cà phê sữa đá buổi sáng",
    # Realistic Vietnamese + English code-switching (macOS users & developers)
    "mình vừa fix bug này xong rồi",
    "anh check file mới em vừa gửi nhé",
    "em vừa gửi file qua mail cho anh rồi",
    "gửi file thiết kế lên slack giúp mình",
    "check mail giúp mình với nhé",
    "đẩy code lên git rồi tạo pull request nhé",
    "nhờ anh review pull request này giúp em",
    "merge code vào nhánh main rồi deploy lên staging",
    "server prod đang bị lỗi memory leak",
    "mình đang debug phần event tap trên macos",
    "cần refactor lại đoạn code này cho sạch hơn",
    "chạy unit test trên xcode trước khi build release",
    "build bản mới rồi test thử trên máy thật",
    "tạo một branch mới để làm feature này",
    "cập nhật file config rồi restart server lại",
    "kiểm tra log xem api trả về error gì",
    "cái issue này đã được fix ở bản update trước",
    "mở terminal chạy script build nhé",
    "gửi link figma và tài liệu notion cho team",
    "họp online qua google meet lúc ba giờ chiều",
    "đang tối ưu performance và giảm latency xuống dưới một mili giây",
    "dùng cache redis để giảm tải cho database",
    "hệ thống hỗ trợ đồng bộ dữ liệu tự động",
    "check this file before merging",
    "this is a great feature for users",
    "that was not what we expected",
    "fix the bug in the main branch",
    "what is the status of this issue",
    "please check the build log for errors",
    "it was working fine yesterday",
    "this is ready for review and merge",
    "thanks for the quick fix and update",
    "we need to test this on macos first",
    "run the test suite before push",
    "the server was down for five minutes",
    "this feature is enabled by default",
    "use this option for better performance",
    "there is no error in the log file",
    "here is the link to the latest release",
    "make sure all unit tests pass",
    "take a look at this pull request",
    "if this fails please check the config",
    "we are working on a new version",
    "more details are in the issue comment",
    "core engine handles all typing methods",
    "you can use either telex or vni",
    "for more information please check the docs",
    "the quick brown fox jumps over the lazy dog",
    "it is far better than the old version",
]

TOKEN_RE = re.compile(r"[a-zA-ZÀ-ỹĐđ]+")


def tokenize_sentence(text: str, tone_map: dict[str, str]) -> list[str]:
    nfc = unicodedata.normalize("NFC", text).lower()
    raw_tokens = TOKEN_RE.findall(nfc)
    out = []
    for tok in raw_tokens:
        if len(tok) > 20:
            continue
        out.append(tone_map.get(tok, tok))
    return out


def iter_leipzig_sentences(path: str):
    """Leipzig *-sentences.txt lines have format: <id>\\t<sentence>."""
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            tab = line.find("\t")
            yield line[tab + 1 :].strip() if tab != -1 else line.strip()


def load_preset_replacements(repo_root: Path) -> set[str]:
    words = set()
    for p in (repo_root / "presets").glob("caffee-rules-*.json"):
        try:
            data = json.loads(p.read_text(encoding="utf-8"))
            for r in data.get("rules", []):
                rep = unicodedata.normalize("NFC", r.get("replacement", "")).lower().strip()
                if rep and " " not in rep:
                    words.add(rep)
        except Exception:
            pass
    return words


def main():
    parser = argparse.ArgumentParser(description="Build Caffee .cflm 3-gram LM")
    parser.add_argument("--corpora-dir", required=True, help="Directory with extracted Leipzig *-sentences.txt")
    parser.add_argument("--output", required=True, help="Output .cflm path")
    parser.add_argument("--max-bigrams", type=int, default=200000)
    parser.add_argument("--max-trigrams", type=int, default=480000)
    parser.add_argument("--max-english", type=int, default=15500)
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    corpora_dir = Path(args.corpora_dir)

    print("[build_cflm] Building Vietnamese syllable orthography & tone map...", file=sys.stderr)
    valid_vi, tone_map = build_vietnamese_syllables_and_tone_map()
    preset_reps = load_preset_replacements(repo_root)
    print(f"[build_cflm] Orthography valid VI syllables: {len(valid_vi)}, tone variants mapped: {len(tone_map)}", file=sys.stderr)

    # Locate corpus files (weight=1 preserves authentic Zipfian n1..n4 counts for MKN discounting)
    sources = []
    for pattern, weight, lang in [
        ("*vie_news*sentences.txt", 1, "vi"),
        ("*vie_mixed*sentences.txt", 1, "vi"),
        ("*vie_wikipedia*sentences.txt", 1, "vi"),
        ("*eng_news*sentences.txt", 1, "en"),
    ]:
        matches = sorted(glob.glob(str(corpora_dir / "**" / pattern), recursive=True))
        if not matches:
            matches = sorted(glob.glob(str(corpora_dir / pattern)))
        for m in matches:
            sources.append((m, weight, lang))

    if not sources:
        print(f"ERROR: No Leipzig *-sentences.txt files found under {corpora_dir}", file=sys.stderr)
        sys.exit(1)

    for m, w, lang in sources:
        print(f"[build_cflm] Corpus ({lang}, weight={w}): {m}", file=sys.stderr)

    # Pass 1: Tokenize all corpora into a clean weighted sentence file & collect vocabulary counts
    vi_counts = Counter()
    en_counts = Counter()

    with tempfile.TemporaryDirectory(prefix="cflm_build_") as tmpdir:
        tmp = Path(tmpdir)
        sentences_path = tmp / "weighted_sentences.txt"
        vocab_path = tmp / "vocab.tsv"
        builder_bin = tmp / "cflm_builder"

        print("[build_cflm] Compiling C++ builder...", file=sys.stderr)
        subprocess.run(
            [
                "clang++", "-O3", "-std=c++20",
                str(repo_root / "scripts" / "cflm_builder.cpp"),
                "-o", str(builder_bin),
            ],
            check=True,
        )

        print("[build_cflm] Pass 1: Tokenizing & normalizing sentences...", file=sys.stderr)
        sent_written = 0
        with open(sentences_path, "w", encoding="utf-8") as out_s:
            for src_path, weight, lang in sources:
                src_sents = 0
                for sent in iter_leipzig_sentences(src_path):
                    toks = tokenize_sentence(sent, tone_map)
                    if len(toks) < 2:
                        continue
                    out_s.write(f"{weight}\t{' '.join(toks)}\n")
                    sent_written += 1
                    src_sents += 1
                    if lang == "vi":
                        for t in toks:
                            if t in valid_vi:
                                vi_counts[t] += weight
                    else:
                        for t in toks:
                            if t.isascii() and t.isalpha():
                                en_counts[t] += weight
                print(f"  -> {os.path.basename(src_path)}: {src_sents:,} sentences", file=sys.stderr)

            # Write curated conversational & bilingual booster sentences (weight 10)
            for sent in CURATED_BILINGUAL_SENTENCES:
                toks = tokenize_sentence(sent, tone_map)
                if len(toks) >= 2:
                    out_s.write(f"10\t{' '.join(toks)}\n")
                    sent_written += 1
                    for t in toks:
                        if t in valid_vi:
                            vi_counts[t] += 10
                        elif t.isascii() and t.isalpha():
                            en_counts[t] += 10

        print(f"[build_cflm] Total weighted sentences: {sent_written:,}", file=sys.stderr)

        # Build final bilingual vocabulary with bitmask flags
        vocab_flags: dict[str, int] = {}

        # 1. Real Vietnamese syllables (observed >= 15 times across 2.3M sentences, plus all preset VI targets)
        for tok, cnt in vi_counts.items():
            if cnt >= 15:
                vocab_flags[tok] = vocab_flags.get(tok, 0) | FLAG_VIETNAMESE
        for rep in preset_reps:
            rep_canon = tone_map.get(rep, rep)
            if rep_canon in valid_vi:
                vocab_flags[rep_canon] = vocab_flags.get(rep_canon, 0) | FLAG_VIETNAMESE

        # 2. Top English words from eng_news + curated tech/dev/common English
        # Exclude 1-letter English words except "a" and "i"
        top_en = [
            tok for tok, cnt in en_counts.most_common(args.max_english + 2000)
            if cnt >= 10 and (len(tok) >= 2 or tok in ("a", "i"))
        ][: args.max_english]
        for tok in top_en:
            vocab_flags[tok] = vocab_flags.get(tok, 0) | FLAG_ENGLISH
        for tok in CURATED_TECH_ENGLISH:
            if tok.isascii() and tok.isalpha():
                vocab_flags[tok] = vocab_flags.get(tok, 0) | FLAG_ENGLISH
        for rep in preset_reps:
            if rep.isascii() and rep.isalpha() and len(rep) >= 2 and rep not in valid_vi:
                vocab_flags[rep] = vocab_flags.get(rep, 0) | FLAG_ENGLISH

        # 3. Tag protected abbreviations
        for tok in PROTECTED_ABBREVS:
            t_nfc = unicodedata.normalize("NFC", tok).lower()
            vocab_flags[t_nfc] = vocab_flags.get(t_nfc, 0) | FLAG_PROTECTED_ABBREV

        vi_only = sum(1 for f in vocab_flags.values() if (f & FLAG_VIETNAMESE) and not (f & FLAG_ENGLISH))
        en_only = sum(1 for f in vocab_flags.values() if (f & FLAG_ENGLISH) and not (f & FLAG_VIETNAMESE))
        both = sum(1 for f in vocab_flags.values() if (f & FLAG_VIETNAMESE) and (f & FLAG_ENGLISH))
        prot = sum(1 for f in vocab_flags.values() if (f & FLAG_PROTECTED_ABBREV))
        print(
            f"[build_cflm] Final vocab: {len(vocab_flags):,} tokens "
            f"(VI-only={vi_only:,}, EN-only={en_only:,}, VI+EN={both:,}, protected={prot:,})",
            file=sys.stderr,
        )

        with open(vocab_path, "w", encoding="utf-8") as vf:
            for tok, fl in sorted(vocab_flags.items()):
                vf.write(f"{tok}\t{fl}\n")

        # Run C++ MKN + Stolcke pruning + .cflm writer
        out_path = Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        print("[build_cflm] Pass 2: Training Modified Kneser-Ney 3-gram & writing .cflm...", file=sys.stderr)
        subprocess.run(
            [
                str(builder_bin),
                str(vocab_path),
                str(sentences_path),
                str(out_path),
                str(args.max_bigrams),
                str(args.max_trigrams),
            ],
            check=True,
        )

    print(f"[build_cflm] Done! Output: {args.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
