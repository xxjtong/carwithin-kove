#!/usr/bin/env python3
"""逐个下发天气图标码，观察车机主界面与投屏界面各画什么。

背景：车机两个界面对天气图标的取数方式不同（主界面只认连接后首帧，投屏界面随后续帧更新），
靠猜无法确定 code 与图标的对应关系，必须让车机实际画出来。

前提：
  - Mac 连车机热点（DIRECT-KOVE-…，本机 IP 应为 192.168.13.x）
  - **iPhone 必须先断开该热点**（车机只允许 1 个 Wi-Fi 客户端）
  - 仪表通电，并长按 ESC 进入投屏页，这样两个界面都能看到

用法：
  python3 Tools/kove/weather_code_sweep.py                    # 遍历 10 个码，每个 5 秒
  python3 Tools/kove/weather_code_sweep.py --gap 8            # 每码停 8 秒，方便记录
  python3 Tools/kove/weather_code_sweep.py --hold 32          # 只发 code=32，一直重复
  python3 Tools/kove/weather_code_sweep.py --pair 32,12       # 先 32 后 12，验证主界面会不会跟着变
  python3 Tools/kove/weather_code_sweep.py --forecast         # 附带 forecastList（官方报文里有）

记录方式：脚本每换一个码会打印一行 `#N code=XX 天气`，
请对应记下「主界面画什么 / 投屏界面画什么」，跑完发回来即可。
"""
import argparse
import json
import socket
import struct
import sys
import time
from datetime import datetime

HOST = "192.168.13.1"
PORT = 11113

# TWC 码 → 中文（仅用于显示与 weather 文本字段）
TEXT = {
    32: "晴", 31: "晴（夜）", 34: "晴间多云", 33: "晴间多云（夜）",
    30: "多云", 29: "多云（夜）", 26: "阴", 20: "雾",
    9: "毛毛雨", 8: "冻毛毛雨", 11: "小雨", 12: "中雨", 40: "大雨",
    10: "冻雨", 14: "小雪", 16: "中雪", 42: "大雪", 13: "米雪",
    39: "阵雨", 41: "阵雪", 4: "雷阵雨", 35: "雷阵雨伴冰雹",
    24: "大风", 44: "未知",
}

SWEEP = [32, 31, 30, 26, 12, 39, 4, 16, 20, 44]


def ey_frame(obj) -> bytes:
    payload = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    return b"EY" + struct.pack(">II", len(payload), 0) + payload


def build_payload(code: int, with_forecast: bool, temp: str = "8") -> dict:
    now = datetime.now()
    data = {
        "code": str(code),
        "weather": TEXT.get(code, "未知"),
        "currentTemp": temp,
        "highTemp": "12",
        "lowTemp": "3",
        "humidity": "45",
        "pressure": "1013",
        "visibility": "10",
        "wind": "南风 1级",
        "uv": "弱",
        "aqi": "良",
        "sunrise": "07:28",
        "sunset": "17:35",
        "altitude": "420",
        "pubDate": {
            "week": "星期" + "日一二三四五六"[int(now.strftime("%w"))],
            "time": now.strftime("%H:%M"),
            "date": now.strftime("%Y-%m-%d"),
        },
    }
    if with_forecast:
        data["forecastList"] = [{
            "code": str(code),
            "day": "星期" + "日一二三四五六"[int(now.strftime("%w"))],
            "date": now.strftime("%Y-%m-%d"),
            "text": "Test",
            "weather": TEXT.get(code, "未知"),
            "low": "3",
            "high": "12",
        }]
    return {"fun": "weather", "data": data}


def drain(sock: socket.socket, seconds: float) -> None:
    sock.settimeout(0.3)
    end = time.time() + seconds
    while time.time() < end:
        try:
            chunk = sock.recv(65536)
        except socket.timeout:
            continue
        except OSError:
            return
        if not chunk:
            return


def push_for(sock: socket.socket, payload: dict, seconds: float) -> bool:
    """在 seconds 秒内反复下发同一帧（模拟 App 每 10 秒推送），返回是否仍然连接。"""
    end = time.time() + seconds
    while time.time() < end:
        try:
            sock.sendall(ey_frame(payload))
        except OSError:
            return False
        drain(sock, min(3.0, max(0.2, end - time.time())))
    return True


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default=HOST)
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--gap", type=float, default=6.0, help="每个码停留秒数")
    ap.add_argument("--hold", type=int, help="只发这一个码，循环直到 Ctrl-C")
    ap.add_argument("--pair", help="两个码，形如 32,12，验证界面是否跟随更新")
    ap.add_argument("--forecast", action="store_true", help="附带 forecastList")
    ap.add_argument("--temp", default="8", help="同时下发的温度值")
    args = ap.parse_args()

    if args.pair:
        try:
            codes = [int(x) for x in args.pair.split(",")]
        except ValueError:
            print("--pair 需要形如 32,12")
            return 2
    elif args.hold is not None:
        codes = [args.hold]
    else:
        codes = SWEEP

    mode = "循环" if args.hold is not None else ("两点对比" if args.pair else "遍历")
    print(f"目标 {args.host}:{args.port}，{mode}，共 {len(codes)} 个码，每个 {args.gap:g}s")
    print("请盯着仪表记录：主界面画什么 / 投屏界面画什么\n")

    try:
        sock = socket.create_connection((args.host, args.port), timeout=4)
    except OSError as e:
        print(f"连接失败：{e}")
        print("检查：Mac 是否连着车机热点（192.168.13.x）、iPhone 是否已断开、车机是否通电。")
        return 1

    index = 0
    with sock:
        sock.sendall(ey_frame({"fun": "activate", "type": "1"}))
        drain(sock, 0.6)
        try:
            while True:
                for code in codes:
                    index += 1
                    payload = build_payload(code, args.forecast, args.temp)
                    label = TEXT.get(code, "未知")
                    print(f"#{index:02d} code={code:<3} {label}", flush=True)
                    if not push_for(sock, payload, args.gap):
                        print("连接已断开")
                        return 1
                if args.hold is None:
                    break
        except KeyboardInterrupt:
            print("\n已中断")

    print("\n完成。把每个码对应的两个界面图标发回来即可。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
