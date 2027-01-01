#!/usr/bin/env python3
"""用真实抓包的 H.264 流维持投屏会话，同时逐个切换天气码，观察投屏页图标。

为什么需要它：车机收到 MIRROR_START 后若 15 秒内没有视频帧，会主动关闭 11111 与 11113
（实测），所以纯发天气无法让投屏页停留在可观察状态。用一段真实 592×800 流喂进去，
会话就能一直保持，天气码可以慢慢换。

前提：
  - Mac 连车机热点（192.168.13.x），iPhone 已断开
  - 仪表按 ESC 进入投屏页
  - 抓包流：archive/captures/h264/kove-mirror-800.h264（592×800）

用法：
  python3 Tools/kove/code_sweep_with_video.py                    # 默认序列，每码 8 秒
  python3 Tools/kove/code_sweep_with_video.py --codes 32,4,26    # 指定码
  python3 Tools/kove/code_sweep_with_video.py --hold 4           # 固定一个码
  python3 Tools/kove/code_sweep_with_video.py --fps 30 --seconds 12
"""
import argparse
import json
import socket
import struct
import sys
import threading
import time
from datetime import datetime
from pathlib import Path

HOST = "192.168.13.1"
VIDEO_PORT = 11111
CTRL_PORT = 11113
REPO = Path(__file__).resolve().parents[2]
WORKSPACE = REPO.parent
_candidates = [
    WORKSPACE / "archive/captures/h264/kove-mirror-800.h264",
    REPO / "archive/captures/h264/kove-mirror-800.h264",
]
DEFAULT_STREAM = next((p for p in _candidates if p.exists()), _candidates[0])

TEXT = {
    32: "晴", 31: "晴（夜）", 34: "晴间多云", 33: "晴间多云（夜）",
    30: "多云", 29: "多云（夜）", 26: "阴", 20: "雾",
    9: "毛毛雨", 8: "冻毛毛雨", 11: "小雨", 12: "中雨", 40: "大雨",
    10: "冻雨", 14: "小雪", 16: "中雪", 42: "大雪", 13: "米雪",
    39: "阵雨", 41: "阵雪", 4: "雷阵雨", 35: "雷阵雨伴冰雹",
    24: "大风", 44: "未知",
}
SWEEP = [32, 4, 26, 30, 12, 39, 16, 44]


def split_access_units(data: bytes) -> list[bytes]:
    """按 H.264 起始码切分，并把 NAL 聚合成访问单元（VCL 边界）。"""
    starts = []
    i = 0
    n = len(data)
    while i < n - 3:
        if data[i] == 0 and data[i + 1] == 0:
            if data[i + 2] == 1:
                starts.append((i, 3))
                i += 3
                continue
            if i + 3 < n and data[i + 2] == 0 and data[i + 3] == 1:
                starts.append((i, 4))
                i += 4
                continue
        i += 1
    if not starts:
        return []
    units: list[bytes] = []
    current = b""
    has_vcl = False
    for idx, (off, sc) in enumerate(starts):
        end = starts[idx + 1][0] if idx + 1 < len(starts) else n
        nal = data[off:end]
        nal_type = nal[sc] & 0x1F if len(nal) > sc else 0
        is_vcl = nal_type in (1, 5)
        # 新的访问单元：遇到 VCL 且当前单元已经有 VCL，或遇到 SPS/PPS/AUD
        if (is_vcl and has_vcl) or nal_type in (7, 8, 9):
            if current:
                units.append(current)
            current = b""
            has_vcl = False
        current += nal
        if is_vcl:
            has_vcl = True
    if current:
        units.append(current)
    return units


def ey(obj) -> bytes:
    payload = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    return b"EY" + struct.pack(">II", len(payload), 0) + payload


def weather_frame(code: int) -> bytes:
    now = datetime.now()
    data = {
        "code": str(code), "weather": TEXT.get(code, "未知"),
        "currentTemp": "8", "highTemp": "12", "lowTemp": "3",
        "humidity": "45", "pressure": "1013", "visibility": "10",
        "wind": "南风 1级", "uv": "弱", "aqi": "良",
        "sunrise": "07:28", "sunset": "17:35", "altitude": "420",
        "pubDate": {"week": "星期四", "time": now.strftime("%H:%M"), "date": now.strftime("%Y-%m-%d")},
    }
    return ey({"fun": "weather", "data": data})


def video_frame(au: bytes, elapsed_ms: int) -> bytes:
    ts = struct.pack("<I", elapsed_ms & 0xFFFFFFFF)
    payload = ts + au
    return b"\xaa\xbb\xcc\x00" + struct.pack("<HH", 0, 0) + struct.pack("<I", len(payload)) + payload


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--stream", default=str(DEFAULT_STREAM))
    ap.add_argument("--codes", help="逗号分隔，如 32,4,26")
    ap.add_argument("--hold", type=int)
    ap.add_argument("--seconds", type=float, default=8.0, help="每个码停留秒数")
    ap.add_argument("--fps", type=float, default=30.0)
    ap.add_argument("--loop-stream", action="store_true", default=True)
    args = ap.parse_args()

    path = Path(args.stream)
    if not path.exists():
        print(f"找不到视频流：{path}")
        return 2
    units = split_access_units(path.read_bytes())
    if not units:
        print("未能从文件中切分出访问单元")
        return 2
    print(f"视频流：{path.name}  访问单元 {len(units)} 个  {args.fps:g}fps")

    codes = [args.hold] if args.hold is not None else (
        [int(x) for x in args.codes.split(",")] if args.codes else SWEEP)

    vid = socket.create_connection((HOST, VIDEO_PORT), timeout=4)
    payload = struct.pack("<HH", 592, 800)
    vid.sendall(b"\xaa\xbb\xcc\x04" + struct.pack("<HH", 0, 0) + struct.pack("<I", len(payload)) + payload)
    vid.settimeout(0.5)
    t0 = time.time()
    deadline = t0 + 3
    while time.time() < deadline:
        try:
            if b"OK" in vid.recv(4096):
                print("← 车机 OK，开始推流")
                break
        except socket.timeout:
            continue
    vid.settimeout(2.0)

    ctl = socket.create_connection((HOST, CTRL_PORT), timeout=4)
    ctl.sendall(ey({"fun": "activate", "type": "1"}))

    stop = threading.Event()
    errors: list[str] = []

    def stream() -> None:
        interval = 1.0 / max(1.0, args.fps)
        idx = 0
        start = time.time()
        while not stop.is_set():
            au = units[idx % len(units)]
            elapsed = int((time.time() - start) * 1000)
            try:
                vid.sendall(video_frame(au, elapsed))
            except OSError as e:
                errors.append(f"视频发送失败：{e}")
                stop.set()
                return
            idx += 1
            # 简单节流：按累计时间对齐，避免漂移
            target = start + idx * interval
            delay = target - time.time()
            if delay > 0:
                time.sleep(delay)

    th = threading.Thread(target=stream, daemon=True)
    th.start()

    print(f"\n开始遍历 {len(codes)} 个码，每码 {args.seconds:g}s —— 请记录两个界面各自画什么\n")
    try:
        round_no = 0
        while True:
            for code in codes:
                round_no += 1
                print(f"#{round_no:02d} code={code:<3} {TEXT.get(code,'未知')}", flush=True)
                end = time.time() + args.seconds
                while time.time() < end and not stop.is_set():
                    try:
                        ctl.sendall(weather_frame(code))
                    except OSError as e:
                        print(f"  天气发送失败：{e}")
                        stop.set()
                        break
                    time.sleep(3)
            if args.hold is None:
                break
    except KeyboardInterrupt:
        print("\n已中断")
    finally:
        stop.set()
        th.join(timeout=2)
        for s in (vid, ctl):
            try:
                s.close()
            except OSError:
                pass

    if errors:
        print("错误：", errors[0])
        return 1
    print("\n完成。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
