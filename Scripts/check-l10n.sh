#!/bin/bash
# 本地化检查：
#   1) L10n.swift 的 en 字典是否存在重复 key（重复 key 会让 Swift 字典字面量运行时 SIGTRAP）
#   2) App 层 Swift 文件里是否存在未包 L10n.t 的中文字符串字面量
#
# 用法：
#   Scripts/check-l10n.sh              # 只报告，不阻断
#   Scripts/check-l10n.sh --strict     # 有未允许项时退出码 1（发布闸门）
#
# 允许清单：Scripts/l10n-allowlist.txt，每行一个正则，匹配 "相对路径:行号:字符串" 或字符串本身。
set -uo pipefail
cd "$(dirname "$0")/.."

STRICT=0
[ "${1:-}" = "--strict" ] && STRICT=1

python3 -I - "$STRICT" <<'PY'
import os
import re
import sys

strict = sys.argv[1] == "1"
root = os.getcwd()
app_dir = os.path.join(root, "Sources", "PicBench")
l10n_path = os.path.join(app_dir, "Support", "L10n.swift")
allow_path = os.path.join(root, "Scripts", "l10n-allowlist.txt")

CJK = re.compile(r"[㐀-鿿]")

def strip_comments(text: str) -> str:
    """把 // 与 /* */ 注释替换为空格，保留字符串与换行。"""
    out = []
    i = 0
    n = len(text)
    state = "code"
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if state == "code":
            if c == "/" and nxt == "/":
                state = "line"
                out.append("  ")
                i += 2
                continue
            if c == "/" and nxt == "*":
                state = "block"
                out.append("  ")
                i += 2
                continue
            if c == '"':
                state = "string"
            out.append(c)
            i += 1
        elif state == "line":
            if c == "\n":
                state = "code"
                out.append("\n")
            else:
                out.append(" ")
            i += 1
        elif state == "block":
            if c == "*" and nxt == "/":
                state = "code"
                out.append("  ")
                i += 2
            else:
                out.append("\n" if c == "\n" else " ")
                i += 1
        else:  # string
            if c == "\\" and i + 1 < n:
                out.append(c)
                out.append(text[i + 1])
                i += 2
                continue
            if c == '"':
                state = "code"
            out.append(c)
            i += 1
    return "".join(out)

def string_literals(masked: str):
    """返回 (start_index, literal_text)。忽略 \"\"\" 多行字符串的简化处理。"""
    i = 0
    n = len(masked)
    while i < n:
        if masked[i] != '"':
            i += 1
            continue
        # 跳过 \"\"\" 多行字符串的起始三引号
        if masked.startswith('"""', i):
            i += 3
            continue
        j = i + 1
        buf = []
        while j < n:
            c = masked[j]
            if c == "\\" and j + 1 < n:
                buf.append(masked[j + 1])
                j += 2
                continue
            if c == '"':
                break
            buf.append(c)
            j += 1
        yield i, "".join(buf)
        i = j + 1

# ---------- 1. 重复 key ----------
duplicates = []
if os.path.exists(l10n_path):
    raw = open(l10n_path, encoding="utf-8").read()
    masked = strip_comments(raw)
    dup_keys = {}
    # 只匹配 "key":（字符串字面量后紧跟冒号）
    for m in re.finditer(r'"((?:[^"\\]|\\.)*)"\s*:', masked):
        key = m.group(1)
        dup_keys[key] = dup_keys.get(key, 0) + 1
    duplicates = sorted(k for k, v in dup_keys.items() if v > 1)
    if duplicates:
        print(f"✘ L10n 重复 key：{len(duplicates)} 个")
        for k in duplicates:
            print(f"   - {k!r}")
    else:
        print("✔ L10n 无重复 key")

# ---------- 2. 裸中文 ----------
allow = []
if os.path.exists(allow_path):
    for line in open(allow_path, encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith("#"):
            try:
                allow.append(re.compile(line))
            except re.error as exc:
                print(f"⚠ 允许清单正则无效，已忽略：{line} ({exc})")

findings = []
for dirpath, _dirs, files in os.walk(app_dir):
    for name in sorted(files):
        if not name.endswith(".swift"):
            continue
        path = os.path.join(dirpath, name)
        if os.path.abspath(path) == os.path.abspath(l10n_path):
            continue
        rel = os.path.relpath(path, root)
        raw = open(path, encoding="utf-8").read()
        masked = strip_comments(raw)
        line_starts = [0]
        for idx, ch in enumerate(masked):
            if ch == "\n":
                line_starts.append(idx + 1)
        for start, lit in string_literals(masked):
            if not CJK.search(lit):
                continue
            # 是否为 L10n.t("...") 的 key：向前找最近的 L10n.t(
            prefix = masked[max(0, start - 160):start]
            if re.search(r"L10n\.t\(\s*$", prefix):
                continue
            line_no = 1
            lo, hi = 0, len(line_starts) - 1
            while lo <= hi:
                mid = (lo + hi) // 2
                if line_starts[mid] <= start:
                    line_no = mid + 1
                    lo = mid + 1
                else:
                    hi = mid - 1
            entry = f"{rel}:{line_no}:{lit}"
            if any(r.search(entry) or r.search(lit) for r in allow):
                continue
            findings.append(entry)

if findings:
    print(f"✘ 未接入 L10n.t 的中文字符串：{len(findings)} 处")
    for entry in findings:
        print(f"   {entry}")
else:
    print("✔ 白名单外无裸中文")

if strict and (duplicates or findings):
    sys.exit(1)
PY
