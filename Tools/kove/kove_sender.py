#!/usr/bin/env python3
"""Kove (EY) 发送端原型：模拟凯越 App 向仪表推 H.264。

用途：验证“非凯越 App 的客户端”能否直接让仪表出画。
用法：
  python3 kove_sender.py --host 192.168.13.1 --h264 /tmp/kove_real.h264 --seconds 20
"""
from __future__ import annotations
import argparse, socket, struct, time, json, threading, sys

MAGIC=b"\xaa\xbb\xcc"
FUNC_VIDEO=0x00; FUNC_WH=0x06; FUNC_START=0x04; FUNC_STOP=0x05

def frame(func, payload=b"", seq=0):
    return MAGIC+bytes([func])+struct.pack("<H",seq&0xffff)+struct.pack("<H",0)+struct.pack("<I",len(payload))+payload

def ey(obj):
    j=json.dumps(obj,separators=(",",":")).encode()
    return b"EY"+struct.pack(">I",len(j))+struct.pack(">I",0)+j

def read_exact(s,n,timeout=3.0):
    s.settimeout(timeout); buf=b""
    while len(buf)<n:
        c=s.recv(n-len(buf))
        if not c: raise ConnectionError("closed")
        buf+=c
    return buf

def nals(path):
    data=open(path,"rb").read(); starts=[]; pos=0
    while True:
        j=data.find(b"\x00\x00\x01",pos)
        if j<0: break
        s=j-1 if j>0 and data[j-1]==0 else j
        starts.append(s); pos=j+3
    out=[]
    for i,s in enumerate(starts):
        e=starts[i+1] if i+1<len(starts) else len(data)
        out.append(data[s:e])
    return out

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--host",default="192.168.13.1")
    ap.add_argument("--h264",required=True)
    ap.add_argument("--seconds",type=float,default=20)
    ap.add_argument("--width",type=int,default=1179)
    ap.add_argument("--height",type=int,default=2556)
    ap.add_argument("--no-activate",action="store_true")
    ap.add_argument("--seq-zero",action="store_true")
    ap.add_argument("--ts-base",type=lambda x:int(x,0),default=0)
    ap.add_argument("--mirror-w",type=int,default=1179)
    ap.add_argument("--mirror-h",type=int,default=2556)
    ap.add_argument("--send-mirror-json",action="store_true")
    ap.add_argument("--close-ctrl",action="store_true")
    ap.add_argument("--no-weather",action="store_true")
    args=ap.parse_args()

    ns=nals(args.h264)
    print(f"NALs: {len(ns)} total, first types {[n[n.find(b'\x00\x00\x01')+3]&0x1f for n in ns[:5]]}",flush=True)

    # 11113 control
    ctrl=socket.create_connection((args.host,11113),3); ctrl.settimeout(1)
    print("11113 connected",flush=True)
    ctrl.sendall(ey({"fun":"time","data":{"timeZone":"8","timestamp":str(int(time.time()))}}))
    ctrl.sendall(ey({"fun":"curLocation","info":"测试位置"}))
    if not args.no_weather:
        ctrl.sendall(ey({"fun":"weather","data":{"currentTemp":"20","highTemp":"20","lowTemp":"10","humidity":"50","code":"32","weather":"晴","forecastList":[]}}))
        time.sleep(0.1)
    if not args.no_activate:
        ctrl.sendall(ey({"fun":"activate","type":"1"}))
        time.sleep(0.1)
    if args.send_mirror_json:
        ctrl.sendall(ey({"fun":"mirror","type":"1"}))
        print("sent mirror type=1",flush=True)
        time.sleep(0.1)
    # read whatever comes for 1s
    def ctrl_read():
        end=time.time()+1.5
        while time.time()<end:
            try:
                d=ctrl.recv(4096)
                if not d: break
                print("CTRL<-",d[:200],flush=True)
            except socket.timeout: pass
            except Exception: break
    threading.Thread(target=ctrl_read,daemon=True).start()

    if args.close_ctrl:
        def close_later():
            time.sleep(1.2)
            try: ctrl.close(); print("closed 11113 after 1.2s",flush=True)
            except Exception: pass
        threading.Thread(target=close_later,daemon=True).start()
    # 11111 video
    v=socket.create_connection((args.host,11111),3)
    print("11111 connected",flush=True)
    # 先发 MIRROR_START，车机收到后才会回 OK 参数
    v.sendall(frame(FUNC_START,struct.pack("<HH",args.mirror_w,args.mirror_h)))
    print("sent MIRROR_START",flush=True)
    # 车机收到 MIRROR_START 后回 OK（可能是裸 13 字节，也可能包在 AA BB CC 帧里）
    ok=None; deadline=time.time()+5
    while time.time()<deadline:
        first=read_exact(v,2,5)
        if first==b"OK":
            ok=b"OK"+read_exact(v,11,5); print("OK(raw):",ok.hex(' '),flush=True); break
        if first==b"\xaa\xbb":
            rest=read_exact(v,10,5); hdr=first+rest
            ln=int.from_bytes(hdr[8:12],"little")
            payload=read_exact(v,ln,5)
            print("VIDEO<-",hdr.hex(' '),payload[:60],flush=True)
            if payload[:2]==b"OK" and len(payload)>=10:
                ok=b"OK"+payload[2:13]; print("OK(frame):",ok.hex(' '),flush=True); break
            continue
        print("unexpected",first.hex(' '),flush=True); break
    if not ok:
        print("no OK params, abort",flush=True); return
    # WH frames
    wh=struct.pack("<HH",args.height,args.width)
    for _ in range(3): v.sendall(frame(FUNC_WH,wh))
    print("sent MIRROR_START + WH",flush=True)

    start=time.time(); seq=0; sent=0; i=0
    # reader thread for heartbeat
    def vread():
        while True:
            try:
                d=v.recv(4096)
                if not d: break
                print("VIDEO<-",d[:80].hex(' '),flush=True)
            except socket.timeout: continue
            except Exception: break
    v.settimeout(1.0)
    threading.Thread(target=vread,daemon=True).start()

    while time.time()-start < args.seconds:
        n=ns[i%len(ns)]; i+=1
        ts=(args.ts_base+int((time.time()-start)*1000))&0xffffffff
        payload=struct.pack("<I",ts)+n
        v.sendall(frame(FUNC_VIDEO,payload,0 if args.seq_zero else seq)); seq=(seq+1)&0xffff
        sent+=1
        if i%30==0:
            v.sendall(frame(FUNC_WH,wh))
        # pace ~30fps
        target=start+sent/30.0
        dt=target-time.time()
        if dt>0: time.sleep(dt)
    print(f"sent {sent} frames in {time.time()-start:.1f}s",flush=True)
    try: v.sendall(frame(FUNC_STOP)); ctrl.sendall(ey({"fun":"mirror","type":"0"}))
    except Exception: pass
    time.sleep(0.2); v.close(); ctrl.close()

if __name__=="__main__":
    main()
