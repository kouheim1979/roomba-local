#!/usr/bin/env python3
"""公開してはいけない情報が混ざっていないかを調べる。

調べる対象:
* Git に入っている（入れようとしている）すべてのファイル
* --history を付けると、過去の全コミットの内容・作成者・メッセージも

見つけても、値そのものは画面やログに出さない。場所と種類だけを示す。

使い方:
    python3 Tools/privacy_check.py
    python3 Tools/privacy_check.py --history
    python3 Tools/privacy_check.py --history --words ~/公開したくない言葉.txt

--words のファイルには、名前や機器名など、公開したくない言葉を1行に1つ書く。
このファイル自体は、リポジトリに入れないこと。
"""

from __future__ import annotations

import argparse
import ipaddress
import re
import struct
import subprocess
import sys
from pathlib import Path

# 説明や試験のために使ってよい、架空の値
ALLOWED_IDENTIFIERS = {"0123456789ABCDEF", "F" * 16, "0" * 16, "0" * 32}
ALLOWED_PASSWORDS = {":1:1700000000:DummyPassword000"}
ALLOWED_NETWORKS = [
    ipaddress.ip_network(block)
    for block in (
        "127.0.0.0/8",      # 自分自身
        "0.0.0.0/32",
        "255.255.255.255/32",
        "192.0.2.0/24",     # 文書用（RFC 5737）
        "198.18.0.0/15",    # 試験用（RFC 2544）
        "169.254.0.0/32",   # 「自動割り当て」を表すネットワーク番号
        "2.5.4.3/32",       # 証明書の「名前」を表す項目番号（IPアドレスではない）
    )
]
ALLOWED_MAC_PREFIX = "00:00:5E:00:53:"  # 文書用（RFC 7042）
ALLOWED_AUTHOR_EMAILS = re.compile(
    r"^(noreply@anthropic\.com|noreply@github\.com|[^@\s]+@users\.noreply\.github\.com)$"
)
FORBIDDEN_FILES = re.compile(
    r"(\.(mobileprovision|p12|pfx|cer|pem|key|ipa|keychain|xcuserstate)|(^|/)\.env[^/]*|(^|/)xcuserdata/.*)$",
    re.IGNORECASE,
)

EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
IPV4 = re.compile(r"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?![\d.])")
MAC = re.compile(r"\b[0-9A-Fa-f]{2}(?::[0-9A-Fa-f]{2}){5}\b")
IDENTIFIER = re.compile(r"(?<![0-9A-Za-z])(?:[0-9A-Fa-f]{16}|[0-9A-Fa-f]{32})(?![0-9A-Za-z])")
ROBOT_PASSWORD = re.compile(r":\d:\d{9,11}:[A-Za-z0-9]{8,}")
SERIAL = re.compile(r"\b[A-Z]{3}\d{10,}\b")
WIFI = re.compile(r"""(?i)\b(?:ssid|psk|wi-?fi[_ ]?(?:password|key))\b["']?\s*[:=]\s*["'][^"']+["']""")
PRIVATE_KEY = re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")
TOKEN = re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9-]{20,})\b")

SAFE_EMAIL_DOMAINS = ("anthropic.com", "users.noreply.github.com", "github.com")


def git(*arguments: str) -> bytes:
    return subprocess.run(["git", *arguments], check=True, capture_output=True).stdout


def problems_in_text(text: str, words: list[str]) -> list[tuple[int, str]]:
    found: list[tuple[int, str]] = []
    for number, line in enumerate(text.splitlines(), 1):
        for match in EMAIL.finditer(line):
            if not match.group().lower().endswith(SAFE_EMAIL_DOMAINS):
                found.append((number, "メールアドレスらしき文字列"))
        for match in IPV4.finditer(line):
            try:
                address = ipaddress.ip_address(match.group(1))
            except ValueError:
                continue
            if not any(address in network for network in ALLOWED_NETWORKS):
                found.append((number, "IPアドレスらしき数字"))
        for match in MAC.finditer(line):
            if not match.group().upper().startswith(ALLOWED_MAC_PREFIX):
                found.append((number, "機器のMACアドレスらしき文字列"))
        for match in IDENTIFIER.finditer(line):
            if match.group().upper() not in ALLOWED_IDENTIFIERS:
                found.append((number, "BLIDらしき16進数"))
        for match in ROBOT_PASSWORD.finditer(line):
            if match.group() not in ALLOWED_PASSWORDS:
                found.append((number, "ルンバのパスワードらしき文字列"))
        for pattern, label in (
            (SERIAL, "シリアル番号らしき文字列"),
            (WIFI, "Wi-Fiの名前かパスワードらしき記述"),
            (PRIVATE_KEY, "秘密鍵"),
            (TOKEN, "アクセストークンらしき文字列"),
        ):
            if pattern.search(line):
                found.append((number, label))
        for word in words:
            if word.lower() in line.lower():
                found.append((number, "公開しないと決めた言葉"))
    return found


def problems_in_png(data: bytes) -> list[str]:
    """画像に、撮影場所や作成者などの付加情報が残っていないか。"""
    found, offset = [], 8
    while offset + 8 <= len(data):
        length, kind = struct.unpack_from("!I4s", data, offset)
        if kind in {b"tEXt", b"iTXt", b"zTXt", b"eXIf"}:
            found.append(f"画像の付加情報（{kind.decode()}）")
        offset += 12 + length
    return found


def problems_in_content(name: str, data: bytes, words: list[str]) -> list[str]:
    if FORBIDDEN_FILES.search(name):
        return [f"{name}: 公開しない種類のファイル"]
    if data.startswith(b"\x89PNG"):
        return [f"{name}: {label}" for label in problems_in_png(data)]
    if b"\0" in data[:8000]:
        return [f"{name}: 中身を確認できない形式のファイル"]
    text = data.decode("utf-8", errors="replace")
    return [f"{name}:{line}: {label}" for line, label in problems_in_text(text, words)]


def check_files(words: list[str]) -> tuple[int, list[str]]:
    root = Path(git("rev-parse", "--show-toplevel").decode().strip())
    listing = git(
        "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"
    )
    names = sorted({name for name in listing.decode().split("\0") if name})
    problems: list[str] = []
    for name in names:
        path = root / name
        problems += [f"{name}: ファイル名に、公開しないと決めた言葉" for word in words if word.lower() in name.lower()]
        if path.is_file():
            problems += problems_in_content(name, path.read_bytes(), words)
    return len(names), problems


def check_history(words: list[str]) -> tuple[int, int, list[str]]:
    problems: list[str] = []
    commits = git("log", "--all", "-z", "--format=%H%n%an%n%ae%n%cn%n%ce%n%B").decode(errors="replace")
    entries = [entry for entry in commits.split("\0") if entry.strip()]
    for entry in entries:
        sha, author, author_email, committer, committer_email, *body = entry.split("\n")
        short = sha.strip()[:10]
        for email in (author_email, committer_email):
            if not ALLOWED_AUTHOR_EMAILS.match(email):
                problems.append(f"コミット {short}: 作成者のメールアドレスが公開用ではない")
        for line, label in problems_in_text("\n".join([author, committer, *body]), words):
            problems.append(f"コミット {short} の{line}行目: {label}")

    blobs = 0
    for line in git("rev-list", "--objects", "--all").decode(errors="replace").splitlines():
        sha, _, name = line.partition(" ")
        if not name or git("cat-file", "-t", sha).strip() != b"blob":
            continue
        blobs += 1
        data = git("cat-file", "blob", sha)
        problems += [f"履歴 {sha[:10]} {text}" for text in problems_in_content(name, data, words)]
    return len(entries), blobs, problems


def main() -> int:
    parser = argparse.ArgumentParser(description="公開前の機密情報の検査")
    parser.add_argument("--history", action="store_true", help="過去の全コミットも調べる")
    parser.add_argument("--words", type=Path, help="公開しない言葉の一覧（リポジトリの外に置く）")
    options = parser.parse_args()
    words = []
    if options.words:
        words = [w.strip() for w in options.words.read_text(encoding="utf-8").splitlines() if w.strip()]

    files, problems = check_files(words)
    print(f"ファイル {files}件を確認しました")
    if options.history:
        commits, blobs, more = check_history(words)
        problems += more
        print(f"コミット {commits}件と、その中の内容 {blobs}件を確認しました")
    if problems:
        print(f"\n確認が必要な箇所が {len(problems)}件あります（値は表示しません）")
        for problem in dict.fromkeys(problems):
            print(f"  - {problem}")
        return 1
    print("公開してはいけない情報は見つかりませんでした")
    return 0


if __name__ == "__main__":
    sys.exit(main())
