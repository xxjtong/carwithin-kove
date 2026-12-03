#!/usr/bin/env python3
"""向车机 11113 发送 mirror 切换命令，验证是否存在"自动进镜像页"指令。

用法（Mac 连车机热点时；车机只允许 1 个 Wi-Fi 客户端，iPhone 需先断开）：

    python3 Tools/kove/try_mirror_switch.py                 # 依次试 type=1、2、3
    python3 Tools/kove/try_mirror_switch.py --type 1        # 只试一个
    python3 Tools/kove/try_mirror_switch.py --host 192.168.13.1 --port 11113

观察：每发一条后看仪表是否自动跳到镜像/导航页。若都不跳，说明 ESC 是仪表本地行为，
协议层没有切页指令。脚本只发控制 JSON，不推视频流。
"""
import argparse
import json
import socket
import struct
import sys
import time


def ey_frame(obj: dict) -> bytes:
    """EY 帧：b"EY" + jsonLen(u32 BE) + binLen(u32 BE) + JSON"""
    payload = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    return b"EY" + struct.pack(">II", len(payload), 0) + payload


def drain(sock: socket.socket, seconds: float) -> list[str]:
    """读一会儿，按 EY 帧切出 JSON 文本。"""
    sock.settimeout(0.4)
    buf = b""
    out = []
    end = time.time() + seconds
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
            text = buf[10:10 + jl].decode("utf-8", "replace")
            out.append(text)
            buf = buf[10 + jl + bl:]
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="192.168.13.1")
    ap.add_argument("--port", type=int, default=11113)
    ap.add_argument("--type", default="1,2,3", help="要尝试的 mirror type，逗号分隔")
    ap.add_argument("--no-activate", action="store_true", help="不发 activate")
    args = ap.parse_args()

    types = [t.strip() for t in args.type.split(",") if t.strip()]

    print(f"→ 连接 {args.host}:{args.port}")
    try:
        s = socket.create_connection((args.host, args.port), timeout=4)
    except OSError as e:
        print(f"连接失败：{e}")
        print("检查：是否连着车机热点（本机应为 192.168.13.x）、车机是否已上电、")
        print("      iPhone 是否已断开该热点（车机只允许 1 个客户端）。")
        return 1

    with s:
        if not args.no_activate:
            s.sendall(ey_frame({"fun": "activate", "type": "1"}))
            print("← activate 已发送")
            for line in drain(s, 1.2):
                print(f"   RX {line}")

        for t in types:
            cmd = {"fun": "mirror", "type": t}
            s.sendall(ey_frame(cmd))
            print(f"→ 发送 {json.dumps(cmd, ensure_ascii=False)}   （现在看仪表是否自动切页）")
            for line in drain(s, 2.5):
                print(f"   RX {line}")
            time.sleep(0.5)

    print("\n完成。若三条都没让仪表切页，可判定协议层没有自动切页指令；")
    print("ESC 属仪表本地交互，若要自动进页只能靠固件或车把按键映射。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
