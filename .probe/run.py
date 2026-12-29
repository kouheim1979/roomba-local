"""調査用：ClientHelloの暗号方式の一覧と、方式を1つに絞ったOpenSSLサーバーへの接続結果を表にする。"""
import json, os, socket, struct, subprocess, sys, tempfile, threading, ssl
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "Tools"))
import fake_roomba
from pathlib import Path

NAMES = {0x003C: "RSA_AES128_CBC_SHA256", 0x003D: "RSA_AES256_CBC_SHA256", 0x002F: "RSA_AES128_CBC_SHA", 0x0035: "RSA_AES256_CBC_SHA", 0x009C: "RSA_AES128_GCM_SHA256", 0x009D: "RSA_AES256_GCM_SHA384", 0x000A: "RSA_3DES_CBC_SHA"}
OPENSSL = {"AES128-SHA256": 0x003C, "AES256-SHA256": 0x003D, "AES128-SHA": 0x002F, "AES256-SHA": 0x0035, "AES128-GCM-SHA256": 0x009C, "AES256-GCM-SHA384": 0x009D}
MODES = os.environ.get("MODES", "default,rsa,legacy,compat").split(",")
command = sys.argv[1:]   # 例: ./probe  /  xcrun simctl spawn <udid> ./probe-sim


def run(mode, port):
    done = subprocess.run([*command, mode, str(port)], capture_output=True, text=True, timeout=40)
    return (done.stdout.strip().splitlines() or ["(出力なし) " + done.stderr.strip()[:200]])[-1]


def hello(mode):
    server = socket.create_server(("127.0.0.1", 0)); server.settimeout(30)
    result = {}
    def serve():
        try:
            peer, _ = server.accept(); peer.settimeout(5); data = b""
            while len(data) < 5 or len(data) < 5 + struct.unpack("!H", data[3:5])[0]:
                chunk = peer.recv(4096)
                if not chunk: break
                data += chunk
            peer.close(); body = data[9:]; offset = 2 + 32
            offset += 1 + body[offset]
            (n,) = struct.unpack_from("!H", body, offset); offset += 2
            result["suites"] = [struct.unpack_from("!H", body, offset + i)[0] for i in range(0, n, 2)]
            result["size"] = len(data)
        except Exception as error: result["error"] = repr(error)
    thread = threading.Thread(target=serve); thread.start(); run(mode, server.getsockname()[1]); thread.join(); server.close()
    return result


def handshake(chain, key, cipher, mode):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = context.maximum_version = ssl.TLSVersion.TLSv1_2
    context.set_ciphers(cipher + ":@SECLEVEL=0"); context.load_cert_chain(chain, key)
    server = socket.create_server(("127.0.0.1", 0)); server.settimeout(30)
    def serve():
        try:
            peer, _ = server.accept(); peer.settimeout(8)
            with context.wrap_socket(peer, server_side=True) as tls: tls.recv(1)
        except Exception: pass
    thread = threading.Thread(target=serve); thread.start(); result = run(mode, server.getsockname()[1]); thread.join(); server.close()
    return result


for mode in MODES:
    found = hello(mode)
    suites = found.get("suites", [])
    print(f"[ClientHello {mode}] {found.get('size')} bytes, {len(suites)}種:", " ".join(f"{s:04X}" for s in suites), found.get("error", ""))
    print("   RSA鍵交換:", ", ".join(NAMES[s] for s in suites if s in NAMES) or "なし")
with tempfile.TemporaryDirectory() as folder:
    chain, key = fake_roomba.make_certificates(Path(folder), fake_roomba.DUMMY_BLID, "valid")
    for cipher, number in OPENSSL.items():
        print(f"[接続 {cipher:18}]", " / ".join(f"{mode}: {handshake(chain, key, cipher, mode)}" for mode in (*MODES, *([] if os.environ.get("NO_ONLY") else [f"only-{number:04X}"]))))
