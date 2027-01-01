#!/usr/bin/env python3
"""在 Mac 上直接向车机 11113 / 11112 扫一遍可能的"切页"命令，找出能让仪表自动跳到投屏页的那条。

前提：Mac 已连上车机热点（`DIRECT-KOVE-…`，本机 IP 应为 192.168.13.x）。
车机只允许 1 个 Wi-Fi 客户端 —— **iPhone 必须先断开该热点**。

用法：
    python3 Tools/kove/probe_mirror_cmd.py                # 默认扫 11113
    python3 Tools/kove/probe_mirror_cmd.py --port 11112   # 扫 App 里那条 11112 通道
    python3 Tools/kove/probe_mirror_cmd.py --rounds 2     # 每条发两遍（有些固件只认重复）

仪表一跳页，就记下终端里最后一行的编号（#N），那是生效的命令。
"""
import argparse
import json
import socket
import struct
import sys
import time

# fun 名称候选：来自官方 App 字符串、固件符号与常见命名
FUNS = [
    "mirror", "page", "screen", "switch", "display", "navi", "show", "open",
    "enter", "front", "foreground", "focus", "wake", "wakeup", "screenOn",
    "mirrorPage", "mirrorMode", "mirrorState", "mirrorShow", "toMirror",
    "app", "appShow", "activity", "launch", "start", "mode", "ui", "view",
]

TYPES = ["1", "2"]


def ey_frame(obj) -> bytes:
    payload = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    return b"EY" + struct.pack(">II", len(payload), 0) + payload


def read_replies(sock: socket.socket, seconds: float) -> list[str]:
    sock.settimeout(0.3)
    buf, out, end = b"", [], time.time() + seconds
    while time.time() < end:
        try:
            chunk = sock.recv(65536)
        except socket.timeout:
            continue
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        while len(buf) >= 10 and buf[:2] == b"EY":
            jl, bl = struct.unpack(">II", buf[2:10])
            if len(buf) < 10 + jl + bl:
                break
            out.append(buf[10:10 + jl].decode("utf-8", "replace"))
            buf = buf[10 + jl + bl:]
        if buf and buf[:2] != b"EY":
            out.append(f"<raw {len(buf)}B> " + buf[:80].hex())
            buf = b""
    return out


def build_cases() -> list[dict]:
    cases: list[dict] = []
    # 1) mirror + 各种 type（字符串与数字都试）
    for t in ["1", "2", "3", "4", "5"]:
        cases.append({"fun": "mirror", "type": t})
    for t in [1, 2]:
        cases.append({"fun": "mirror", "type": t})
    # 2) 各种 fun 名 + type
    for fun in FUNS:
        if fun == "mirror":
            continue
        for t in TYPES:
            cases.append({"fun": fun, "type": t})
    # 3) data 形式（部分固件用 data 而非 type）
    for fun in ["mirror", "page", "screen", "switch"]:
        cases.append({"fun": fun, "data": "1"})
        cases.append({"fun": fun, "data": ["1"]})
    # 4) 按键/ESC 模拟
    for code in [27, "27"]:
        cases.append({"fun": "key", "code": code})
        cases.append({"fun": "keyEvent", "keyCode": code})
        cases.append({"fun": "keyevent", "keyCode": code})
    cases.append({"fun": "mirror", "type": "1", "auto": True})
    return cases


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="192.168.13.1")
    ap.add_argument("--port", type=int, default=11113)
    ap.add_argument("--rounds", type=int, default=1, help="每条命令重复发送次数")
    ap.add_argument("--gap", type=float, default=1.2, help="每条之间等待秒数")
    ap.add_argument("--dry-run", action="store_true", help="只打印不发送")
    args = ap.parse_args()

    cases = build_cases()
    print(f"目标 {args.host}:{args.port}，共 {len(cases)} 组命令，每组间隔 {args.gap}s")
    print("请盯着仪表：一旦跳进投屏页，记下最后一行 #编号\n")

    if args.dry_run:
        for i, c in enumerate(cases, 1):
            print(f"#{i:02d} {json.dumps(c, ensure_ascii=False)}")
        return 0

    try:
        s = socket.create_connection((args.host, args.port), timeout=4)
    except OSError as e:
        print(f"连接失败：{e}")
        print("检查：Mac 是否连着车机热点（本机 IP 192.168.13.x）、iPhone 是否已断开该热点。")
        return 1

    with s:
        s.sendall(ey_frame({"fun": "activate", "type": "1"}))
        print("← activate 已发送")
        for r in read_replies(s, 1.0):
            print(f"   RX {r}")

        for i, case in enumerate(cases, 1):
            text = json.dumps(case, ensure_ascii=False)
            print(f"#{i:02d} → {text}")
            for _ in range(max(1, args.rounds)):
                s.sendall(ey_frame(case))
                time.sleep(0.15)
            for r in read_replies(s, args.gap):
                print(f"      RX {r}")
            time.sleep(0.1)

    print("\n扫完。若全程没跳页，说明这一层（该端口 + JSON 命令）没有切页能力。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
