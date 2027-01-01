#!/usr/bin/env python3
"""被动读取仪表端口（不发任何数据）。

用法：
  python3 probe_gauge.py --host 192.168.13.1 --port 11113 --seconds 15
  python3 probe_gauge.py --host 192.168.13.1 --port 11111 --seconds 10 --hex

只连接、只读；用于观察车机主动下发的 OK 参数 / 心跳 / JSON 指令。
"""
from __future__ import annotations
import argparse, socket, time, json, sys
from datetime import datetime

MAGIC = b"\xaa\xbb\xcc"
FUNC = {0:"VIDEO",1:"AUDIO",2:"SSID",3:"PWD",4:"MIRROR_START",5:"MIRROR_STOP",6:"WIDTH_HEIGHT",7:"JPEG",15:"ACK"}

def log(*a): print(datetime.now().strftime("%H:%M:%S.%f")[:-3], *a, flush=True)

def dump(b, limit=48):
    return b[:limit].hex(" ") + (" …" if len(b) > limit else "")

def parse_buf(buf: bytearray, hexdump: bool):
    while True:
        if len(buf) < 2:
            return
        if buf[:2] == b"OK":
            if len(buf) < 13: return
            p = bytes(buf[:13]); del buf[:13]
            import struct
            vals = struct.unpack_from("<4H", p, 2)
            fps = p[10]; br = struct.unpack_from("<H", p, 11)[0]
            log(f"OK params: portrait={vals[0]}x{vals[1]} landscape={vals[2]}x{vals[3]} fpsMode={fps} bitrate={br}kbps")
            continue
        if buf[:3] == MAGIC:
            if len(buf) < 12: return
            func = buf[3]; seq = int.from_bytes(buf[4:6],"little"); cks = int.from_bytes(buf[6:8],"little")
            ln = int.from_bytes(buf[8:12],"little")
            if len(buf) < 12 + ln: return
            payload = bytes(buf[12:12+ln]); del buf[:12+ln]
            name = FUNC.get(func, f"0x{func:02x}")
            extra = ""
            if func == 0x0F and payload:
                try:
                    j = json.loads(payload.decode("utf-8","replace")); extra = " " + json.dumps(j, ensure_ascii=False)
                except Exception:
                    extra = " " + payload.decode("utf-8","replace")[:160]
            log(f"<AA BB CC> {name} seq={seq} len={ln} cks=0x{cks:04x}{extra}")
            if hexdump and payload and func != 0x0F:
                log("   payload:", dump(payload))
            continue
        if buf[:2] == b"EY":
            if len(buf) < 10: return
            jl = int.from_bytes(buf[2:6],"big"); bl = int.from_bytes(buf[6:10],"big")
            if len(buf) < 10 + jl + bl: return
            j = bytes(buf[10:10+jl]); b = bytes(buf[10+jl:10+jl+bl]); del buf[:10+jl+bl]
            try:
                text = json.dumps(json.loads(j.decode("utf-8","replace")), ensure_ascii=False)
            except Exception:
                text = j.decode("utf-8","replace")
            log(f"<EY> json={text[:400]} bin={bl}B")
            continue
        # 未知前缀：找下一个已知头，避免卡住
        idxs = [i for i in (buf.find(b"OK",1), buf.find(MAGIC,1), buf.find(b"EY",1)) if i > 0]
        if not idxs:
            if len(buf) > 4096: del buf[:-16]
            return
        nxt = min(idxs); junk = bytes(buf[:nxt]); del buf[:nxt]
        if junk:
            log("raw:", dump(junk))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", required=True)
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--seconds", type=float, default=15)
    ap.add_argument("--hex", action="store_true", help="打印载荷 hex")
    args = ap.parse_args()

    log(f"connecting {args.host}:{args.port} (passive, no data sent)")
    s = socket.create_connection((args.host, args.port), timeout=5)
    s.settimeout(1.0)
    buf = bytearray(); deadline = time.time() + args.seconds
    try:
        while time.time() < deadline:
            try:
                chunk = s.recv(65536)
                if not chunk:
                    log("peer closed"); break
                buf.extend(chunk)
                parse_buf(buf, args.hex)
            except socket.timeout:
                continue
    finally:
        s.close()
        if buf:
            log(f"leftover {len(buf)}B:", dump(buf))

if __name__ == "__main__":
    main()
