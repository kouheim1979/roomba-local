#!/usr/bin/env python3
"""試験専用の疑似ルンバ（Roomba 960 / ファームウェア 2.4.17-138 の挙動を模したもの）。

これは「模擬」です。実機の動作を保証するものではありません。
次の公開情報に合わせて作っています。

* TLS 1.2・RSA鍵交換だけを受け付け、再ネゴシエーション情報の拡張を返さない
    dorita980 の既定暗号（AES128-SHA256）、および同プロジェクトの issue #191
    （詳しくは legacy_tls.py）
* 証明書は自前の認証局が署名し、本体のBLIDがCNに入る
* MQTT 3.1.1。ユーザー名とクライアントIDはBLID
* 同時接続は1台だけ。2台目のTCP接続は拒否する
    切断の直後も数秒は拒否することがある（asnowfix/home-automation による i7 の実測）
* 状態は wifistat と $aws/things/<BLID>/shadow/update に、数秒おきに分割して届く
    home-assistant/core issue #195874 に掲載された 960 の通信記録の順序と項目
* 認証情報の読み出しは HOME ボタン長押し後だけ応答する
    roombapy / dorita980 のパスワード取得手順

使っている識別子・名前・アドレスは、すべて架空の値です。

例:
    python3 fake_roomba.py --home-pressed
    python3 fake_roomba.py --bind 127.0.0.2 --cert expired
"""

from __future__ import annotations

import argparse
import asyncio
import contextlib
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

from legacy_tls import SUITES, Identity, LegacyTLSStream, TLSError

DUMMY_BLID = "0123456789ABCDEF"
DUMMY_PASSWORD = ":1:1700000000:DummyPassword000"
PASSWORD_REQUEST = bytes.fromhex("f005efcc3b2900")
PASSWORD_UNAVAILABLE = bytes.fromhex("f005efcc3b2903")
DISCOVERY_QUERY = b"irobotmcs"


# ---------------------------------------------------------------------------
# 証明書
# ---------------------------------------------------------------------------

def _run_openssl(*arguments: str) -> None:
    openssl = os.environ.get("FAKE_ROOMBA_OPENSSL") or shutil.which("openssl")
    if not openssl:
        raise SystemExit("openssl が見つかりません")
    completed = subprocess.run(
        [openssl, *arguments], capture_output=True, text=True, check=False
    )
    if completed.returncode != 0:
        raise SystemExit(f"openssl {arguments[0]} に失敗: {completed.stderr.strip()}")


VALIDITY = {
    # (notBefore, notAfter)。形式は YYMMDDHHMMSSZ
    "valid": ("200101000000Z", "400101000000Z"),
    "expired": ("150601000000Z", "250601000000Z"),
    "future": ("390101000000Z", "490101000000Z"),
}


def make_certificates(directory: Path, blid: str, kind: str) -> tuple[Path, Path]:
    """試験用の認証局と、本体用サーバー証明書を作る。"""
    not_before, not_after = VALIDITY[kind]
    ca_key, ca_cert = directory / "ca.key", directory / "ca.crt"
    key, request, cert = (
        directory / "robot.key",
        directory / "robot.csr",
        directory / "robot.crt",
    )
    config = directory / "ca.cnf"
    config.write_text(
        "\n".join(
            [
                "[ca]",
                "default_ca = test_ca",
                "[test_ca]",
                f"dir = {directory}",
                f"database = {directory}/index.txt",
                f"serial = {directory}/serial",
                f"new_certs_dir = {directory}",
                "default_md = sha256",
                "policy = policy_any",
                "x509_extensions = robot_ext",
                "unique_subject = no",
                "[policy_any]",
                "commonName = supplied",
                "organizationName = optional",
                "[robot_ext]",
                "basicConstraints = CA:FALSE",
                "[req]",
                "distinguished_name = req_dn",
                "prompt = no",
                "[req_dn]",
                "CN = placeholder",
                "",
            ]
        ),
        encoding="utf-8",
    )
    (directory / "index.txt").write_text("", encoding="utf-8")
    (directory / "serial").write_text("01\n", encoding="utf-8")

    _run_openssl(
        "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
        "-days", "3650", "-config", str(config),
        "-subj", "/O=Fake Roomba Test/CN=Fake Roomba CA",
        "-keyout", str(ca_key), "-out", str(ca_cert),
    )
    _run_openssl(
        "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
        "-config", str(config),
        "-subj", f"/O=Fake Roomba Test/CN=Roomba-{blid}",
        "-keyout", str(key), "-out", str(request),
    )
    _run_openssl(
        "ca", "-batch", "-notext", "-config", str(config),
        "-cert", str(ca_cert), "-keyfile", str(ca_key),
        "-startdate", not_before, "-enddate", not_after,
        "-in", str(request), "-out", str(cert),
    )
    chain = directory / "chain.crt"
    chain.write_text(cert.read_text() + ca_cert.read_text(), encoding="utf-8")
    return chain, key


# ---------------------------------------------------------------------------
# MQTT 3.1.1 の最小実装（サーバー側）
# ---------------------------------------------------------------------------

def encode_length(value: int) -> bytes:
    out = bytearray()
    while True:
        byte = value % 128
        value //= 128
        out.append(byte | 0x80 if value else byte)
        if not value:
            return bytes(out)


def mqtt_string(text: str) -> bytes:
    raw = text.encode()
    return struct.pack("!H", len(raw)) + raw


def publish_packet(topic: str, payload: bytes) -> bytes:
    body = mqtt_string(topic) + payload
    return b"\x30" + encode_length(len(body)) + body


async def read_packet(reader: asyncio.StreamReader) -> tuple[int, bytes]:
    first = (await reader.readexactly(1))[0]
    length, multiplier = 0, 1
    for _ in range(4):
        byte = (await reader.readexactly(1))[0]
        length += (byte & 0x7F) * multiplier
        if not byte & 0x80:
            break
        multiplier *= 128
    else:
        raise ValueError("remaining length が不正です")
    return first, await reader.readexactly(length)


def take_string(body: bytes, offset: int) -> tuple[bytes, int]:
    (length,) = struct.unpack_from("!H", body, offset)
    offset += 2
    return body[offset : offset + length], offset + length


# ---------------------------------------------------------------------------
# 本体の状態
# ---------------------------------------------------------------------------

@dataclass
class RobotModel:
    """960 が報告する項目を模した状態。数値はすべて架空。"""

    blid: str
    name: str
    speed: float
    battery: float = 87.0
    phase: str = "charge"
    cycle: str = "none"
    error: int = 0
    not_ready: int = 0
    bin_full: bool = False
    mission_minutes: float = 0.0
    mission_area: float = 0.0
    mission_number: int = 120
    initiator: str = "localApp"
    ignore_commands: bool = False
    completed: int = 100
    cancelled: int = 15
    failed: int = 5
    total_minutes: float = 97 * 60 + 12
    total_area_hundreds: float = 412.0
    last_command: dict = field(
        default_factory=lambda: {
            "command": "dock",
            "time": 1700000000,
            "initiator": "localApp",
        }
    )
    schedule: dict = field(
        default_factory=lambda: {
            "cycle": ["none", "start", "none", "start", "none", "start", "none"],
            "h": [10, 10, 10, 10, 10, 10, 10],
            "m": [0, 30, 0, 30, 0, 30, 0],
        }
    )

    # -- 報告用の断片 --------------------------------------------------------

    def mission(self) -> dict:
        return {
            "cycle": self.cycle,
            "phase": self.phase,
            "expireM": 0,
            "rechrgM": 0,
            "error": self.error,
            "notReady": self.not_ready,
            "mssnM": int(self.mission_minutes),
            "mssnStrtTm": 0,
            "expireTm": 0,
            "rechrgTm": 0,
            "sqft": int(self.mission_area),
            "initiator": self.initiator,
            "nMssn": self.mission_number,
        }

    def core(self) -> dict:
        return {
            "batPct": int(self.battery),
            "dock": {"known": self.phase == "charge"},
            "bin": {"present": True, "full": self.bin_full},
            "cleanMissionStatus": self.mission(),
            "language": 0,
            "noAutoPasses": False,
            "noPP": False,
            "ecoCharge": False,
            "vacHigh": False,
            "binPause": True,
            "carpetBoost": False,
            "openOnly": False,
            "twoPass": False,
            "schedHold": False,
        }

    def counters(self) -> dict:
        return {
            "lastCommand": self.last_command,
            "bbnav": {"aMtrack": 40, "nGoodLmrks": 12, "aGain": 9, "aExpo": 15},
            "bbpanic": {"panics": [8, 8, 8, 8, 8]},
            "bbpause": {"pauses": [0] * 10},
            "bbmssn": {
                "nMssn": self.completed + self.cancelled + self.failed,
                "nMssnOk": self.completed,
                "nMssnC": self.cancelled,
                "nMssnF": self.failed,
                "aMssnM": 45,
                "aCycleM": 44,
            },
            "bbrstinfo": {"nNavRst": 3, "nMobRst": 0, "causes": "0000"},
        }

    def identity(self) -> dict:
        return {
            "cap": {
                "pose": 1, "ota": 2, "multiPass": 2, "pp": 1,
                "binFullDetect": 1, "langOta": 1, "maps": 1, "edge": 1,
                "eco": 1, "svcConf": 1,
            },
            "hardwareRev": 2,
            "sku": "R960060",
            "batteryType": "lith",
            "soundVer": "31",
            "softwareVer": "v2.4.17-138",
            "timezone": "Asia/Tokyo",
            "name": self.name,
        }

    def stored(self) -> dict:
        return {
            "cleanSchedule": self.schedule,
            "bbchg3": {
                "avgMin": 158, "hOnDock": 6110, "nAvail": 1280,
                "estCap": 12311, "nLithChrg": 233, "nNimhChrg": 0,
                "nDocks": 98,
            },
            "bbchg": {"nChgOk": 226, "nLithF": 0, "aborts": [4, 4, 4]},
        }

    def totals(self) -> dict:
        return {
            "bbrun": {
                "hr": int(self.total_minutes // 60),
                "min": int(self.total_minutes % 60),
                "sqft": int(self.total_area_hundreds),
                "nStuck": 17, "nScrubs": 85, "nPicks": 59, "nPanics": 17,
                "nCliffsF": 153, "nCliffsR": 22, "nMBStll": 0, "nWStll": 1,
                "nCBump": 0,
            },
            "bbsys": {"hr": 6522, "min": 54},
        }


class FakeRoomba:
    """TLS + MQTT + UDP探索に応答する疑似ルンバ。"""

    def __init__(self, options: argparse.Namespace) -> None:
        self.options = options
        self.started_at = time.monotonic()
        self.model = RobotModel(
            blid=options.blid,
            name=options.name,
            speed=options.speed,
            battery=options.battery,
            bin_full=options.bin_full,
            not_ready=options.not_ready,
            error=options.error,
            ignore_commands=options.ignore_commands,
        )
        self.home_pressed = options.home_pressed
        self.client: LegacyTLSStream | None = None
        self.occupied = False
        self.server: asyncio.Server | None = None
        self.identity: Identity | None = None
        self.suites = [SUITES[name] for name in options.ciphers.split(":")]
        self.motion: asyncio.Task | None = None

    # -- 共通 ---------------------------------------------------------------

    def log(self, text: str) -> None:
        """試験ログ。識別子・パスワード・アドレスは出力しない。"""
        elapsed = time.monotonic() - self.started_at
        print(f"[fake-roomba:{self.options.label} {elapsed:7.2f}秒] {text}", flush=True)

    async def pause(self, seconds: float) -> None:
        await asyncio.sleep(seconds / self.model.speed)

    async def report(self, *fragments: dict) -> None:
        for fragment in fragments:
            await self.send(
                f"$aws/things/{self.model.blid}/shadow/update",
                {"state": {"reported": fragment}},
            )

    async def send(self, topic: str, message: dict) -> None:
        writer = self.client
        if writer is None:
            return
        payload = json.dumps(message, separators=(",", ":")).encode()
        try:
            writer.write(publish_packet(topic, payload))
            await writer.drain()
        except ConnectionError:
            self.client = None

    # -- 起動 ---------------------------------------------------------------

    async def run(self) -> None:
        with tempfile.TemporaryDirectory(prefix="fake-roomba-") as temporary:
            chain, key = make_certificates(
                Path(temporary), self.options.blid, self.options.cert
            )
            self.identity = Identity.load(chain, key)

            await self.listen()
            transport = await self.start_discovery()
            self.log(
                f"待受開始 cert={self.options.cert} "
                f"ciphers={self.options.ciphers} port={self.options.port}"
            )
            try:
                await asyncio.Event().wait()
            finally:
                if transport is not None:
                    transport.close()

    async def listen(self) -> None:
        if self.server is None:
            self.server = await asyncio.start_server(
                self.handle_client,
                self.options.bind,
                self.options.port,
                reuse_address=True,
                backlog=1,
            )

    async def stop_listening(self) -> None:
        """使用中は待受を閉じる。2台目は接続拒否（ECONNREFUSED）になる。"""
        server, self.server = self.server, None
        if server is not None:
            server.close()

    async def start_discovery(self) -> asyncio.DatagramTransport | None:
        if self.options.no_discovery:
            return None
        loop = asyncio.get_running_loop()
        robot = self

        class Responder(asyncio.DatagramProtocol):
            def connection_made(self, transport: asyncio.BaseTransport) -> None:
                self.transport = transport

            def datagram_received(self, data: bytes, address: tuple) -> None:
                if data != DISCOVERY_QUERY:
                    return
                reply = {
                    "ver": "3",
                    "hostname": f"Roomba-{robot.model.blid}",
                    "robotname": robot.model.name,
                    "ip": robot.options.bind,
                    "mac": "00:00:5E:00:53:01",
                    "sw": "v2.4.17-138",
                    "sku": "R960060",
                    "nc": 0,
                    "proto": "mqtt",
                    "cap": {"pose": 1, "binFullDetect": 1},
                }
                self.transport.sendto(json.dumps(reply).encode(), address)

        transport, _ = await loop.create_datagram_endpoint(
            Responder, local_addr=(self.options.bind, self.options.discovery_port)
        )
        return transport

    # -- 接続処理 -----------------------------------------------------------

    async def handle_client(
        self, raw_reader: asyncio.StreamReader, raw_writer: asyncio.StreamWriter
    ) -> None:
        if self.occupied:
            raw_writer.close()
            return
        self.occupied = True
        self.log("接続を受け付けました")
        await self.stop_listening()
        tasks: list[asyncio.Task] = []
        try:
            async with asyncio.timeout(30):
                reader = writer = await LegacyTLSStream.accept(
                    raw_reader, raw_writer, self.identity, self.suites,
                    self.options.silent_on_mismatch,
                )
            self.log(f"TLS確立 TLSv1.2 {reader.suite.name}")
            async with asyncio.timeout(15):
                first, body = await read_packet(reader)
            if first == 0xF0:
                await self.answer_password(writer, body)
                return
            if first >> 4 != 1:
                self.log("最初のパケットがCONNECTではありません")
                return
            if not await self.accept_connect(writer, body):
                return
            self.client = writer
            tasks.append(asyncio.create_task(self.announce()))
            tasks.append(asyncio.create_task(self.heartbeat()))
            await self.serve(reader, writer)
        except TLSError as error:
            self.log(f"暗号化を始められず切断（{error}）")
        except (asyncio.IncompleteReadError, ConnectionError, TimeoutError,
                ValueError) as error:
            self.log(f"切断 ({type(error).__name__})")
        finally:
            for task in tasks:
                task.cancel()
            if self.client is not None:
                self.client.close()
            self.client = None
            raw_writer.close()
            with contextlib.suppress(Exception):
                await asyncio.wait_for(raw_writer.wait_closed(), 2)
            await asyncio.sleep(self.options.refuse_after_close)
            self.occupied = False
            await self.listen()
            self.log("待受に戻りました")

    async def answer_password(
        self, writer: LegacyTLSStream, body: bytes
    ) -> None:
        if body != PASSWORD_REQUEST[2:]:
            self.log("認証情報の要求が不正です")
            return
        if not self.home_pressed:
            self.log("HOMEボタンが押されていないため認証情報を渡しません")
            if self.options.silent_when_not_pressed:
                await asyncio.sleep(12)
            else:
                writer.write(PASSWORD_UNAVAILABLE)
                await writer.drain()
            return
        secret = self.options.password.encode()
        magic = PASSWORD_REQUEST[2:]
        header = bytes([0xF0, len(magic) + len(secret)])
        if self.options.split_password_reply:
            # 実機はヘッダー2バイトだけ先に送ることがある（dorita980の分岐処理）
            writer.write(header)
            await writer.drain()
            await asyncio.sleep(0.2)
            writer.write(magic + secret)
        else:
            writer.write(header + magic + secret)
        await writer.drain()
        self.log("認証情報を渡しました（値は記録しません）")

    async def accept_connect(
        self, writer: LegacyTLSStream, body: bytes
    ) -> bool:
        protocol, offset = take_string(body, 0)
        level, flags = body[offset], body[offset + 1]
        offset += 4
        client_id, offset = take_string(body, offset)
        username = password = b""
        if flags & 0x80:
            username, offset = take_string(body, offset)
        if flags & 0x40:
            password, offset = take_string(body, offset)

        code = 0
        if protocol != b"MQTT" or level != 4:
            code = 1
        elif client_id != self.options.blid.encode():
            code = 2
        elif (
            username != self.options.blid.encode()
            or password != self.options.password.encode()
        ):
            code = 4
        code = code or self.options.reject_code
        if self.options.never_answer_connect:
            await asyncio.sleep(60)
            return False
        writer.write(bytes([0x20, 0x02, 0x00, code]))
        await writer.drain()
        self.log(f"CONNACK {code}")
        return code == 0

    async def serve(
        self, reader: LegacyTLSStream, writer: LegacyTLSStream
    ) -> None:
        deadline = (
            time.monotonic() + self.options.drop_after
            if self.options.drop_after
            else None
        )
        while True:
            if deadline is None:
                first, body = await read_packet(reader)
            else:
                async with asyncio.timeout(max(0.01, deadline - time.monotonic())):
                    first, body = await read_packet(reader)
            kind = first >> 4
            if kind == 8:  # SUBSCRIBE
                if not self.options.no_suback:
                    writer.write(b"\x90\x03" + body[:2] + b"\x00")
                    await writer.drain()
            elif kind == 12:  # PINGREQ
                writer.write(b"\xd0\x00")
                await writer.drain()
            elif kind == 14:  # DISCONNECT
                self.log("DISCONNECT を受信（正常終了）")
                return
            elif kind == 3:  # PUBLISH
                topic, offset = take_string(body, 0)
                if first & 0x06:
                    offset += 2
                await self.receive(topic.decode(), body[offset:])

    async def announce(self) -> None:
        """接続直後の報告。960の通信記録に合わせて数秒おきに分けて送る。"""
        await self.pause(3.0)
        await self.send(
            "wifistat",
            {"state": {"reported": {"wifistat": {"wifi": 1, "uap": False, "cloud": 1}}}},
        )
        await self.report({"svcEndpoints": {"svcDeplId": "v011"}},
                          {"mapUploadAllowed": True})
        await self.send(
            "wifistat",
            {"state": {"reported": {
                "localtimeoffset": 540,
                "utctime": int(time.time()),
                "pose": {"theta": -59, "point": {"x": 11, "y": 20}},
            }}},
        )
        await self.pause(3.5)
        await self.report(self.model.core())
        await self.pause(0.1)
        await self.report(self.model.counters())
        await self.pause(3.4)
        await self.report(self.model.identity())
        await self.report(self.model.stored())
        await self.report(self.model.totals())

    async def heartbeat(self) -> None:
        while True:
            await self.pause(22.0)
            await self.send(
                "wifistat",
                {"state": {"reported": {"signal": {"rssi": -52, "snr": 38}}}},
            )

    # -- 指令 ---------------------------------------------------------------

    async def receive(self, topic: str, payload: bytes) -> None:
        try:
            message = json.loads(payload)
        except ValueError:
            self.log(f"{topic}: JSONではありません")
            return
        if topic == "delta":
            await self.apply_settings(message)
            return
        if topic != "cmd":
            self.log(f"未知のトピック {topic}")
            return
        command = message.get("command")
        self.log(f"指令 {command}")
        if self.model.ignore_commands:
            return
        await self.pause(0.6)
        self.model.last_command = {
            "command": command,
            "time": message.get("time"),
            "initiator": message.get("initiator"),
        }
        await self.report({"lastCommand": self.model.last_command})
        await self.pause(0.9)
        await self.obey(str(command))

    async def apply_settings(self, message: dict) -> None:
        state = message.get("state", {})
        if "cleanSchedule" in state:
            self.model.schedule = state["cleanSchedule"]
            await self.pause(0.6)
            await self.report({"cleanSchedule": self.model.schedule})
            self.log("予定を保存しました")

    async def obey(self, command: str) -> None:
        model = self.model
        if command in {"start", "clean"}:
            if model.not_ready or model.error:
                await self.report({"cleanMissionStatus": model.mission()})
                return
            if model.phase != "run":
                model.mission_number += 1
                model.mission_minutes = model.mission_area = 0
                model.phase, model.cycle = "run", "clean"
                self.move(self.cleaning())
        elif command == "resume":
            if model.cycle != "none":
                model.phase = "run"
                self.move(self.cleaning())
        elif command == "pause":
            if model.phase == "run":
                self.move(None)
                model.phase = "stop"
        elif command == "stop":
            self.move(None)
            if model.cycle != "none":
                model.cancelled += 1
            model.phase, model.cycle = "stop", "none"
            await self.report({"cleanMissionStatus": model.mission()},
                              {"bbmssn": model.counters()["bbmssn"]})
            return
        elif command == "dock":
            if model.phase in {"stop", "pause"}:
                self.move(self.returning())
                return
        await self.report({"cleanMissionStatus": model.mission()})

    def move(self, motion) -> None:  # noqa: ANN001
        if self.motion is not None:
            self.motion.cancel()
        self.motion = asyncio.create_task(motion) if motion else None

    async def cleaning(self) -> None:
        """清掃中。模擬なので、経過時間と面積を一定割合で進めるだけ。"""
        while True:
            await self.pause(10)
            self.model.mission_minutes += 1
            self.model.mission_area += 8
            self.model.total_minutes += 1
            self.model.total_area_hundreds += 0.08
            self.model.battery = max(5.0, self.model.battery - 1)
            await self.report(
                {"batPct": int(self.model.battery)},
                {"cleanMissionStatus": self.model.mission()},
            )

    async def returning(self) -> None:
        model = self.model
        model.phase = "hmUsrDock"
        await self.report({"cleanMissionStatus": model.mission()})
        await self.pause(8)
        if model.cycle != "none":
            model.cancelled += 1
        model.phase, model.cycle = "charge", "none"
        await self.report(
            {"cleanMissionStatus": model.mission()},
            {"bbmssn": model.counters()["bbmssn"]},
            self.model.totals(),
        )


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="試験専用の疑似ルンバ")
    parser.add_argument("--label", default="main", help="ログに出す区別名")
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8883)
    parser.add_argument("--discovery-port", type=int, default=5678)
    parser.add_argument("--no-discovery", action="store_true")
    parser.add_argument("--blid", default=DUMMY_BLID)
    parser.add_argument("--password", default=DUMMY_PASSWORD)
    parser.add_argument("--name", default="テスト用ルンバ")
    parser.add_argument("--cert", choices=sorted(VALIDITY), default="valid")
    parser.add_argument("--ciphers", default=":".join(SUITES),
                        help="受け付ける暗号方式（: 区切り）")
    parser.add_argument("--silent-on-mismatch", action="store_true",
                        help="暗号方式が合わない相手には、断る合図を送らずに黙り込む")
    parser.add_argument("--speed", type=float, default=1.0, help="時間の進み方の倍率")
    parser.add_argument("--battery", type=float, default=87.0)
    parser.add_argument("--bin-full", action="store_true")
    parser.add_argument("--not-ready", type=int, default=0)
    parser.add_argument("--error", type=int, default=0)
    parser.add_argument("--home-pressed", action="store_true",
                        help="HOMEボタン長押し済みとして扱う")
    parser.add_argument("--silent-when-not-pressed", action="store_true")
    parser.add_argument("--split-password-reply", action="store_true")
    parser.add_argument("--ignore-commands", action="store_true",
                        help="指令を受けても動かない（未確認状態の試験用）")
    parser.add_argument("--no-suback", action="store_true",
                        help="SUBACKを返さない個体の再現")
    parser.add_argument("--never-answer-connect", action="store_true")
    parser.add_argument("--drop-after", type=float, default=0.0,
                        help="接続からこの秒数で回線を切る")
    parser.add_argument("--refuse-after-close", type=float, default=0.0,
                        help="切断のあと、この秒数だけ次の接続を断る")
    parser.add_argument("--reject-code", type=int, default=0,
                        help="正しい認証情報でも、この番号でログインを断る")
    return parser.parse_args()


def main() -> int:
    try:
        asyncio.run(FakeRoomba(parse_arguments()).run())
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
