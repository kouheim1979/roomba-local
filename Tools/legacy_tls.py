"""疑似ルンバ用の、古い TLS 1.2 サーバー（試験専用）。

実機の900シリーズには、いまの暗号ライブラリでは再現できない古さがある。

* 鍵交換はRSA方式だけで、ECDHEに対応しない
* 挨拶の返事（ServerHello）に、再ネゴシエーション情報の拡張を付けない
  そのため OpenSSL 3 は「unsafe legacy renegotiation disabled」で接続を断る
  （ルンバ960での報告：koalazak/dorita980 issue #191）

アプリがこの相手と通信できることを確かめるため、必要な部分だけを
Pythonの標準ライブラリで書いた。仕様は RFC 5246 による。
速さも安全性も考えていないので、試験以外には使わないこと。
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import os
import re
import struct
from dataclasses import dataclass
from pathlib import Path


class TLSError(ConnectionError):
    """挨拶や暗号の取り決めに失敗した。"""


# --------------------------------------------------------------------------
# 暗号方式
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Suite:
    code: int
    name: str
    key_size: int
    digest: str


SUITES = {
    suite.name: suite
    for suite in (
        Suite(0x003C, "AES128-SHA256", 16, "sha256"),
        Suite(0x003D, "AES256-SHA256", 32, "sha256"),
        Suite(0x002F, "AES128-SHA", 16, "sha1"),
        Suite(0x0035, "AES256-SHA", 32, "sha1"),
    )
}


# --------------------------------------------------------------------------
# AES（FIPS 197）。CBCモードだけを使う
# --------------------------------------------------------------------------


def _make_sbox() -> tuple[bytes, bytes]:
    forward = bytearray(256)
    p = q = 1
    while True:
        p = p ^ ((p << 1) & 0xFF) ^ (0x1B if p & 0x80 else 0)
        q ^= q << 1
        q ^= q << 2
        q ^= q << 4
        q &= 0xFF
        if q & 0x80:
            q ^= 0x09
        rotated = [((q << n) | (q >> (8 - n))) & 0xFF for n in range(1, 5)]
        forward[p] = q ^ rotated[0] ^ rotated[1] ^ rotated[2] ^ rotated[3] ^ 0x63
        if p == 1:
            break
    forward[0] = 0x63
    backward = bytearray(256)
    for index, value in enumerate(forward):
        backward[value] = index
    return bytes(forward), bytes(backward)


_SBOX, _INVERSE_SBOX = _make_sbox()


def _multiply(a: int, b: int) -> int:
    result = 0
    while b:
        if b & 1:
            result ^= a
        a = (a << 1) ^ (0x11B if a & 0x80 else 0)
        b >>= 1
    return result


_TIMES = {factor: bytes(_multiply(value, factor) for value in range(256)) for factor in (2, 3, 9, 11, 13, 14)}


class AES:
    def __init__(self, key: bytes) -> None:
        words = [list(key[i:i + 4]) for i in range(0, len(key), 4)]
        size = len(words)
        self.rounds = size + 6
        constant = 1
        for index in range(size, 4 * (self.rounds + 1)):
            word = list(words[-1])
            if index % size == 0:
                word = [_SBOX[value] for value in word[1:] + word[:1]]
                word[0] ^= constant
                constant = _multiply(constant, 2)
            elif size > 6 and index % size == 4:
                word = [_SBOX[value] for value in word]
            words.append([a ^ b for a, b in zip(word, words[-size])])
        self.keys = [
            bytes(value for word in words[i:i + 4] for value in word)
            for i in range(0, len(words), 4)
        ]

    def encrypt_block(self, block: bytes) -> bytes:
        two, three = _TIMES[2], _TIMES[3]
        state = [a ^ b for a, b in zip(block, self.keys[0])]
        for number in range(1, self.rounds + 1):
            state = [_SBOX[state[(i + 4 * (i % 4)) % 16]] for i in range(16)]
            if number < self.rounds:
                mixed = []
                for column in range(0, 16, 4):
                    a, b, c, d = state[column:column + 4]
                    mixed += [
                        two[a] ^ three[b] ^ c ^ d,
                        a ^ two[b] ^ three[c] ^ d,
                        a ^ b ^ two[c] ^ three[d],
                        three[a] ^ b ^ c ^ two[d],
                    ]
                state = mixed
            state = [a ^ b for a, b in zip(state, self.keys[number])]
        return bytes(state)

    def decrypt_block(self, block: bytes) -> bytes:
        nine, eleven, thirteen, fourteen = _TIMES[9], _TIMES[11], _TIMES[13], _TIMES[14]
        state = [a ^ b for a, b in zip(block, self.keys[self.rounds])]
        for number in range(self.rounds - 1, -1, -1):
            state = [_INVERSE_SBOX[state[(i - 4 * (i % 4)) % 16]] for i in range(16)]
            state = [a ^ b for a, b in zip(state, self.keys[number])]
            if number:
                mixed = []
                for column in range(0, 16, 4):
                    a, b, c, d = state[column:column + 4]
                    mixed += [
                        fourteen[a] ^ eleven[b] ^ thirteen[c] ^ nine[d],
                        nine[a] ^ fourteen[b] ^ eleven[c] ^ thirteen[d],
                        thirteen[a] ^ nine[b] ^ fourteen[c] ^ eleven[d],
                        eleven[a] ^ thirteen[b] ^ nine[c] ^ fourteen[d],
                    ]
                state = mixed
        return bytes(state)

    def encrypt_cbc(self, iv: bytes, plain: bytes) -> bytes:
        output = bytearray()
        for start in range(0, len(plain), 16):
            iv = self.encrypt_block(bytes(a ^ b for a, b in zip(plain[start:start + 16], iv)))
            output += iv
        return bytes(output)

    def decrypt_cbc(self, iv: bytes, cipher: bytes) -> bytes:
        output = bytearray()
        for start in range(0, len(cipher), 16):
            block = cipher[start:start + 16]
            output += bytes(a ^ b for a, b in zip(self.decrypt_block(block), iv))
            iv = block
        return bytes(output)


# --------------------------------------------------------------------------
# 証明書と秘密鍵の読み込み
# --------------------------------------------------------------------------


def _pem_blocks(path: Path, label: str) -> list[bytes]:
    pattern = rf"-----BEGIN {label}-----(.+?)-----END {label}-----"
    return [base64.b64decode(body) for body in re.findall(pattern, path.read_text(), re.S)]


def _der(data: bytes) -> list[tuple[int, bytes]]:
    """DERの列を (種別, 中身) に分ける。"""
    items = []
    while data:
        tag, length, offset = data[0], data[1], 2
        if length & 0x80:
            offset += length & 0x7F
            length = int.from_bytes(data[2:offset], "big")
        items.append((tag, data[offset:offset + length]))
        data = data[offset + length:]
    return items


@dataclass(frozen=True)
class Identity:
    """本体の身分証明（証明書の列とRSA秘密鍵）。"""

    chain: list[bytes]
    modulus: int
    exponent: int

    @classmethod
    def load(cls, chain_path: Path, key_path: Path) -> "Identity":
        chain = _pem_blocks(chain_path, "CERTIFICATE")
        wrapped = _pem_blocks(key_path, "PRIVATE KEY")
        if wrapped:  # PKCS#8 の中に PKCS#1 が入っている
            fields = _der(_der(wrapped[0])[0][1])
            raw = fields[2][1]
        else:
            raw = _pem_blocks(key_path, "RSA PRIVATE KEY")[0]
        numbers = [int.from_bytes(value, "big") for _, value in _der(_der(raw)[0][1])]
        return cls(chain=chain, modulus=numbers[1], exponent=numbers[3])

    def decrypt(self, cipher: bytes) -> bytes:
        size = (self.modulus.bit_length() + 7) // 8
        number = pow(int.from_bytes(cipher, "big"), self.exponent, self.modulus)
        padded = number.to_bytes(size, "big")
        if padded[:2] != b"\x00\x02" or b"\x00" not in padded[2:]:
            raise TLSError("鍵の受け渡しに失敗")
        return padded[padded.index(b"\x00", 2) + 1:]


# --------------------------------------------------------------------------
# TLS 1.2 サーバー
# --------------------------------------------------------------------------

_VERSION = b"\x03\x03"
_CHANGE_CIPHER, _ALERT, _HANDSHAKE, _DATA = 20, 21, 22, 23


def _prf(secret: bytes, label: bytes, seed: bytes, length: int) -> bytes:
    seed = label + seed
    output, chained = b"", seed
    while len(output) < length:
        chained = hmac.digest(secret, chained, "sha256")
        output += hmac.digest(secret, chained + seed, "sha256")
    return output[:length]


class _Direction:
    """片方向の暗号化の状態。"""

    def __init__(self, suite: Suite, mac_key: bytes, key: bytes) -> None:
        self.suite, self.mac_key, self.cipher, self.sequence = suite, mac_key, AES(key), 0

    def _mac(self, kind: int, content: bytes) -> bytes:
        header = struct.pack("!QB2sH", self.sequence, kind, _VERSION, len(content))
        self.sequence += 1
        return hmac.digest(self.mac_key, header + content, self.suite.digest)

    def seal(self, kind: int, content: bytes) -> bytes:
        body = content + self._mac(kind, content)
        padding = 15 - len(body) % 16
        iv = os.urandom(16)
        return iv + self.cipher.encrypt_cbc(iv, body + bytes([padding]) * (padding + 1))

    def open(self, kind: int, sealed: bytes) -> bytes:
        if len(sealed) < 32 or len(sealed) % 16:
            raise TLSError("暗号文の長さが不正")
        body = self.cipher.decrypt_cbc(sealed[:16], sealed[16:])
        size = hashlib.new(self.suite.digest).digest_size
        end = len(body) - body[-1] - 1 - size
        if end < 0:
            raise TLSError("暗号文が壊れている")
        content, received = body[:end], body[end:end + size]
        if not hmac.compare_digest(received, self._mac(kind, content)):
            raise TLSError("改ざんを検出")
        return content


class LegacyTLSStream:
    """暗号化した接続1本。asyncio の reader と writer の、試験に必要な部分だけを持つ。"""

    def __init__(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        identity: Identity,
        suites: list[Suite],
        silent_on_mismatch: bool = False,
    ) -> None:
        self._reader, self._writer = reader, writer
        self._identity, self._suites = identity, suites
        self._is_silent_on_mismatch = silent_on_mismatch
        self._incoming: _Direction | None = None
        self._outgoing: _Direction | None = None
        self._messages = b""
        self._pending = b""
        self._plain = bytearray()
        self._transcript = hashlib.sha256()
        self.suite: Suite | None = None

    @classmethod
    async def accept(
        cls,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        identity: Identity,
        suites: list[Suite],
        silent_on_mismatch: bool = False,
    ) -> "LegacyTLSStream":
        stream = cls(reader, writer, identity, suites, silent_on_mismatch)
        await stream._handshake()
        return stream

    # -- レコード -------------------------------------------------------------

    def _send_record(self, kind: int, content: bytes) -> None:
        for start in range(0, len(content), 16_000):
            piece = content[start:start + 16_000]
            if self._outgoing:
                piece = self._outgoing.seal(kind, piece)
            self._writer.write(struct.pack("!B2sH", kind, _VERSION, len(piece)) + piece)

    async def _read_record(self) -> tuple[int, bytes]:
        kind, _, length = struct.unpack("!BHH", await self._reader.readexactly(5))
        content = await self._reader.readexactly(length)
        if self._incoming:
            content = self._incoming.open(kind, content)
        return kind, content

    # -- 挨拶 -----------------------------------------------------------------

    def _send_message(self, kind: int, body: bytes) -> None:
        message = bytes([kind]) + len(body).to_bytes(3, "big") + body
        self._transcript.update(message)
        self._send_record(_HANDSHAKE, message)

    async def _read_message(self, expected: int, *, count: bool = True) -> bytes:
        while len(self._messages) < 4 or len(self._messages) < 4 + int.from_bytes(self._messages[1:4], "big"):
            kind, content = await self._read_record()
            if kind == _ALERT:
                raise TLSError(f"相手が断った（警告 {content[1] if len(content) > 1 else '?'}）")
            if kind != _HANDSHAKE:
                raise TLSError("挨拶の途中に別の電文が届いた")
            self._messages += content
        size = 4 + int.from_bytes(self._messages[1:4], "big")
        message, self._messages = self._messages[:size], self._messages[size:]
        if message[0] != expected:
            raise TLSError(f"想定外の電文（種別 {message[0]}）")
        if count:
            self._transcript.update(message)
        return message[4:]

    async def _refuse(self, reason: str) -> None:
        if self._is_silent_on_mismatch:
            await self._reader.read()  # 相手が切るまで、何も答えない
            raise TLSError(reason)
        # 警告40は「共通の暗号方式がない」
        self._send_record(_ALERT, b"\x02\x28")
        await self._writer.drain()
        raise TLSError(reason)

    async def _handshake(self) -> None:
        hello = await self._read_message(1)
        client_random, offset = hello[2:34], 34
        offset += 1 + hello[offset]
        size = int.from_bytes(hello[offset:offset + 2], "big")
        offered = {
            int.from_bytes(hello[offset + 2 + i:offset + 4 + i], "big"): i for i in range(0, size, 2)
        }
        common = [suite for suite in self._suites if suite.code in offered]
        if not common:
            await self._refuse("共通の暗号方式がない")
        # 相手の希望順を尊重する
        self.suite = suite = min(common, key=lambda item: offered[item.code])

        server_random = os.urandom(32)
        # 拡張の欄を付けない。実機と同じく、再ネゴシエーション情報も返さない。
        self._send_message(2, _VERSION + server_random + b"\x00" + struct.pack("!H", suite.code) + b"\x00")
        certificates = b"".join(len(item).to_bytes(3, "big") + item for item in self._identity.chain)
        self._send_message(11, len(certificates).to_bytes(3, "big") + certificates)
        self._send_message(14, b"")
        await self._writer.drain()

        exchange = await self._read_message(16)
        premaster = self._identity.decrypt(exchange[2:])
        if len(premaster) != 48:
            raise TLSError("鍵の長さが不正")
        master = _prf(premaster, b"master secret", client_random + server_random, 48)
        mac_size = hashlib.new(suite.digest).digest_size
        block = _prf(master, b"key expansion", server_random + client_random, 2 * (mac_size + suite.key_size))
        pieces, start = [], 0
        for length in (mac_size, mac_size, suite.key_size, suite.key_size):
            pieces.append(block[start:start + length])
            start += length

        kind, content = await self._read_record()
        if kind != _CHANGE_CIPHER or content != b"\x01":
            raise TLSError("暗号化への切り替えの合図がない")
        self._incoming = _Direction(suite, pieces[0], pieces[2])
        expected = _prf(master, b"client finished", self._transcript.digest(), 12)
        if not hmac.compare_digest(await self._read_message(20), expected):
            raise TLSError("挨拶の照合に失敗")

        self._send_record(_CHANGE_CIPHER, b"\x01")
        self._outgoing = _Direction(suite, pieces[1], pieces[3])
        self._send_message(20, _prf(master, b"server finished", self._transcript.digest(), 12))
        await self._writer.drain()

    # -- 平文の読み書き ---------------------------------------------------------

    async def readexactly(self, count: int) -> bytes:
        while len(self._plain) < count:
            kind, content = await self._read_record()
            if kind == _DATA:
                self._plain += content
            elif kind == _ALERT:
                raise asyncio.IncompleteReadError(bytes(self._plain), count)
            else:
                raise TLSError("やり直しの要求には応じない")
        result = bytes(self._plain[:count])
        del self._plain[:count]
        return result

    def write(self, data: bytes) -> None:
        if self._writer.is_closing():
            raise ConnectionResetError("すでに切れている")
        self._send_record(_DATA, data)

    async def drain(self) -> None:
        await self._writer.drain()

    def close(self) -> None:
        if self._outgoing and not self._writer.is_closing():
            self._send_record(_ALERT, b"\x01\x00")  # 正常に閉じる合図
        self._writer.close()

    def abort(self) -> None:
        self._writer.transport.abort()

    async def wait_closed(self) -> None:
        await self._writer.wait_closed()
