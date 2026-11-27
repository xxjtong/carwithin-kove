#!/usr/bin/env python3
"""
Mac 端「假车机」：Eryanet（易连）投屏协议验证 / 抓包工具

监听：
  11111  视频通道（AA BB CC 帧，H.264/JPEG）
  11113  JSON 控制通道（EY 帧）

行为：
  1) 视频连接建立后发送 "OK" + 编码参数（13 字节，按 ClientDataHandler 解析）
  2) 收到 MIRROR_START(0x04) 回 0x0F ACK（JSON）
  3) 每 3 秒发一次 ACK 心跳（version/ack/timestamp），避免手机 12s 超时
  4) 把收到的 H.264 NAL 落盘（可选），可直接用 ffplay 验证

用法：
  python3 fake_headunit.py
  python3 fake_headunit.py --width 1024 --height 480 --bitrate 4000 --h264-out out.h264
  python3 fake_headunit.py --video-port 21111 --control-port 21113   # 非特权端口自测

说明：仅用于自有设备的协议验证；所有收到的字节都会打印，便于抓包比对。
"""

from __future__ import annotations

import argparse
import asyncio
import json
import struct
import sys
import time
from datetime import datetime

MAGIC = b"\xaa\xbb\xcc"
FUNC_NAMES = {
    0x00: "VIDEO_DATA",
    0x01: "AUDIO_DATA",
    0x02: "WIFI_SSID",
    0x03: "WIFI_PASSWORD",
    0x04: "MIRROR_START",
    0x05: "MIRROR_STOP",
    0x06: "WIDTH_HEIGHT",
    0x07: "JPEG",
    0x0F: "ACK",
}
MAX_PAYLOAD = 32 * 1024 * 1024  # 防御性上限


def log(*parts: object) -> None:
    ts = datetime.now().strftime("%H:%M:%S.%f")[:-3]
    print(f"[{ts}]", *parts, flush=True)


def hexdump(data: bytes, limit: int = 32) -> str:
    if not data:
        return "(empty)"
    head = data[:limit].hex(" ")
    return head + (" …" if len(data) > limit else "")


def checksum16(data: bytes) -> int:
    """与 APK 内 ChecksumUtils.calculateChecksum16Fast 同构：32 位小端字累加后折叠。"""
    total = 0
    i = 0
    n = len(data)
    while i + 4 <= n:
        total += int.from_bytes(data[i:i + 4], "little")
        i += 4
    while i < n:
        total += data[i]
        i += 1
    folded = (total & 0xFFFF) + (total >> 16)
    if folded > 0xFFFF:
        folded -= 0x10000
    return folded & 0xFFFF


def pack_frame(func: int, payload: bytes = b"", seq: int = 0, with_seq: bool = False) -> bytes:
    """AA BB CC 帧。with_seq=False 时 seq/checksum 置 0（等价 makePackage2）。"""
    header = bytearray(12)
    header[0:3] = MAGIC
    header[3] = func & 0xFF
    if with_seq:
        header[4:6] = struct.pack("<H", seq & 0xFFFF)
        header[6:8] = struct.pack("<H", checksum16(payload[4:]) if len(payload) > 4 else 0)
    header[8:12] = struct.pack("<I", len(payload))
    return bytes(header) + payload


def ok_params(args: argparse.Namespace) -> bytes:
    """13 字节：'OK' + portraitW(u16) portraitH(u16) landscapeW(u16) landscapeH(u16) fpsMode(u8) bitrate(u16)。"""
    body = b"OK" + struct.pack(
        "<4H",
        args.portrait_width,
        args.portrait_height,
        args.width,
        args.height,
    ) + bytes([args.fps_mode & 0xFF]) + struct.pack("<H", args.bitrate & 0xFFFF)
    assert len(body) == 13
    return body


async def read_exact(reader: asyncio.StreamReader, n: int) -> bytes:
    if n <= 0:
        return b""
    return await reader.readexactly(n)


class HeadUnit:
    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.video_peer: str | None = None
        self.h264 = open(args.h264_out, "ab", buffering=0) if args.h264_out else None
        self.frames = 0
        self.bytes_video = 0
        self.start_at = time.time()
        self.last_keyframe = False

    # ---------- 视频通道 ----------
    async def handle_video(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        peer = writer.get_extra_info("peername")
        self.video_peer = f"{peer[0]}:{peer[1]}" if peer else "?"
        log("VIDEO  connected from", self.video_peer)
        hb = asyncio.create_task(self.heartbeat(writer))
        try:
            if not self.args.no_ok:
                params = ok_params(self.args)
                writer.write(params)
                await writer.drain()
                log("VIDEO  -> OK params", hexdump(params, 32))
            while True:
                header = await read_exact(reader, 12)
                if header[0:3] != MAGIC:
                    log("VIDEO  !! bad magic", hexdump(header, 12))
                    continue
                func = header[3]
                seq = int.from_bytes(header[4:6], "little")
                cks = int.from_bytes(header[6:8], "little")
                length = int.from_bytes(header[8:12], "little")
                if length > MAX_PAYLOAD:
                    log(f"VIDEO  !! payload too large ({length}), abort")
                    break
                payload = await read_exact(reader, length)
                name = FUNC_NAMES.get(func, f"0x{func:02x}")
                if func == 0x00 and payload:
                    ts = int.from_bytes(payload[0:4], "little") if len(payload) >= 4 else 0
                    nal = payload[4:]
                    self.frames += 1
                    self.bytes_video += len(nal)
                    is_key = nal[:5] in (b"\x00\x00\x00\x01\x65", b"\x00\x00\x01\x65") or b"\x00\x00\x00\x01\x65" in nal[:16]
                    self.last_keyframe = is_key
                    if self.h264 is not None:
                        self.h264.write(nal)
                    if self.args.verbose or is_key or self.frames <= 3 or self.frames % 30 == 0:
                        log(f"VIDEO  <- {name} seq={seq} len={len(nal)} ts={ts} key={is_key} "
                            f"frames={self.frames} total={self.bytes_video}B cks=0x{cks:04x}")
                else:
                    log(f"VIDEO  <- {name} seq={seq} len={length} cks=0x{cks:04x} {hexdump(payload)}")
                if func == 0x04 and len(payload) >= 4:
                    w = int.from_bytes(payload[0:2], "little")
                    h = int.from_bytes(payload[2:4], "little")
                    log(f"VIDEO  MIRROR_START {w}x{h} -> ACK")
                    await self.send_ack(writer, {"ack": 1, "width": w, "height": h,
                                                 "timestamp": int(time.time() * 1000)})
                elif func == 0x06 and len(payload) >= 4:
                    w = int.from_bytes(payload[0:2], "little")
                    h = int.from_bytes(payload[2:4], "little")
                    log(f"VIDEO  WIDTH_HEIGHT {w}x{h}")
                elif func == 0x05:
                    log("VIDEO  MIRROR_STOP")
                elif func == 0x07:
                    log(f"VIDEO  JPEG frame {len(payload)}B")
                if cks and len(payload) > 4:
                    got = checksum16(payload[4:])
                    if got != cks:
                        log(f"VIDEO  !! checksum mismatch got=0x{got:04x} want=0x{cks:04x}")
        except asyncio.IncompleteReadError:
            log("VIDEO  disconnected")
        except ConnectionResetError:
            log("VIDEO  reset by peer")
        finally:
            hb.cancel()
            if self.h264 is not None:
                self.h264.close()
                self.h264 = None
            writer.close()
            try:
                await writer.wait_closed()
            except Exception:
                pass

    async def heartbeat(self, writer: asyncio.StreamWriter) -> None:
        seq = 0
        while True:
            await asyncio.sleep(3)
            # 真实车机心跳：{"ver":"2.0"}；旧版假车机用的是 version/ack/timestamp
            payload = json.dumps({"ver": "2.0"}, separators=(",", ":")).encode()
            writer.write(pack_frame(0x0F, payload))
            await writer.drain()
            log(f"VIDEO  -> heartbeat ACK seq={seq}")
            seq += 1

    async def send_ack(self, writer: asyncio.StreamWriter, obj: dict) -> None:
        payload = json.dumps(obj, separators=(",", ":")).encode()
        writer.write(pack_frame(0x0F, payload))
        await writer.drain()
        log("VIDEO  -> ACK", payload.decode())

    # ---------- 控制通道 ----------
    async def handle_control(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        peer = writer.get_extra_info("peername")
        log("CTRL   connected from", f"{peer[0]}:{peer[1]}" if peer else "?")
        try:
            while True:
                magic = await read_exact(reader, 2)
                if magic != b"EY":
                    log("CTRL   !! bad magic", magic.hex())
                    continue
                json_len = int.from_bytes(await read_exact(reader, 4), "big")
                bin_len = int.from_bytes(await read_exact(reader, 4), "big")
                if json_len > MAX_PAYLOAD or bin_len > MAX_PAYLOAD:
                    log("CTRL   !! frame too large, abort")
                    break
                raw = await read_exact(reader, json_len)
                extra = await read_exact(reader, bin_len) if bin_len else b""
                text = raw.decode("utf-8", "replace")
                try:
                    parsed = json.loads(text)
                    pretty = json.dumps(parsed, ensure_ascii=False)[:500]
                except Exception:
                    pretty = text[:500]
                log(f"CTRL   <- json={pretty} bin={len(extra)}B")
                if self.args.control_reply and text:
                    reply = json.dumps({"ack": 1, "timestamp": int(time.time() * 1000)},
                                       separators=(",", ":")).encode()
                    writer.write(b"EY" + struct.pack(">I", len(reply)) + struct.pack(">I", 0) + reply)
                    await writer.drain()
                    log("CTRL   -> ack")
        except asyncio.IncompleteReadError:
            log("CTRL   disconnected")
        except ConnectionResetError:
            log("CTRL   reset by peer")
        finally:
            writer.close()
            try:
                await writer.wait_closed()
            except Exception:
                pass


async def main(args: argparse.Namespace) -> None:
    hu = HeadUnit(args)
    log(f"fake head unit: video={args.video_port} control={args.control_port} "
        f"size={args.width}x{args.height} bitrate={args.bitrate}kbps")
    log("等待手机连接……（Ctrl-C 退出）")
    v = await asyncio.start_server(hu.handle_video, "0.0.0.0", args.video_port)
    c = await asyncio.start_server(hu.handle_control, "0.0.0.0", args.control_port)
    async with v, c:
        await asyncio.gather(v.serve_forever(), c.serve_forever())


def parse_args(argv: list[str]) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Eryanet fake head unit (TCP 11111/11113)")
    p.add_argument("--video-port", type=int, default=11111)
    p.add_argument("--control-port", type=int, default=11113)
    p.add_argument("--width", type=int, default=592)
    p.add_argument("--height", type=int, default=800)
    p.add_argument("--portrait-width", type=int, default=592)
    p.add_argument("--portrait-height", type=int, default=800)
    p.add_argument("--fps-mode", type=int, default=30, help="<=100 为帧率；100+n 表示 30fps + JPEG 质量 n")
    p.add_argument("--bitrate", type=int, default=2000, help="kbps，手机会 ×1000 作为 MediaFormat bitrate")
    p.add_argument("--h264-out", type=str, default="", help="把收到的 Annex-B 码流写入该文件")
    p.add_argument("--no-ok", action="store_true", help="不主动发送 OK 参数包（观察手机行为）")
    p.add_argument("--control-reply", action="store_true", default=True)
    p.add_argument("--verbose", action="store_true", help="打印每一帧（默认只打印关键帧/心跳采样）")
    return p.parse_args(argv)


if __name__ == "__main__":
    try:
        asyncio.run(main(parse_args(sys.argv[1:])))
    except KeyboardInterrupt:
        print("\nbye")
