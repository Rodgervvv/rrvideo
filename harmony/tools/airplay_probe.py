#!/usr/bin/env python3
"""
AirPlay 可行性探测（开发机运行，不参与 App 构建）

目的：回答一个具体问题——**能不能把视频"推"到这台 Apple TV？**
（注意：这是 AirPlay 1 的「视频推送」路径，不是屏幕镜像；镜像需要 FairPlay 密钥，另说。）

它做三件事：
  1. mDNS 发现局域网里的 _airplay._tcp 设备，解出 features / pk / pi / port
  2. GET /info 拿完整设备画像（binary plist），确认协议版本
  3. POST /play 带 Content-Location 推送一个公开测试流，看设备接不接受

用法：
    python3 tools/airplay_probe.py                 # 自动发现并探测第一台 Apple TV
    python3 tools/airplay_probe.py --host 192.168.31.33
    python3 tools/airplay_probe.py --url <m3u8/mp4 直链>   # 换测试流
    python3 tools/airplay_probe.py --no-play       # 只采集参数，不推送

依赖：zeroconf（pip install zeroconf）
"""

import argparse
import plistlib
import socket
import struct
import sys
import time
import uuid

try:
    from zeroconf import ServiceBrowser, Zeroconf, IPVersion
except ImportError:
    print("缺少依赖：pip install zeroconf")
    sys.exit(1)

# 公开测试流（Apple 自家示例，Apple TV 一定能拉到；用自家流也避免内容争议）
DEFAULT_URL = ("https://devstreaming-cdn.apple.com/videos/streaming/examples/"
               "img_bipbop_adv_example_ts/master.m3u8")

# pyatv AirPlayFlags 里与「能不能推视频」直接相关的位
KEY_BITS = [
    (0, "SupportsAirPlayVideoV1", "★ AirPlay 1 视频推送"),
    (49, "SupportsAirPlayVideoV2", "AirPlay 2 视频推送"),
    (33, "SupportsAirPlayVideoPlayQueue", "播放队列"),
    (34, "SupportsAirPlayFromCloud", "云端内容"),
    (27, "SupportsLegacyPairing", "传统配对"),
    (35, "SupportsTLS_PSK", "TLS-PSK"),
    (43, "SupportsSystemPairing", "System Pairing"),
    (46, "SupportsHKPairingAndAccessControl", "HomeKit 配对"),
    (48, "SupportsCoreUtilsPairingAndEncryption", "CoreUtils 配对"),
    (7, "SupportsAirPlayScreen", "屏幕镜像（需 FairPlay）"),
    (14, "Authentication_4", "认证位 4"),
]


class Found:
    def __init__(self):
        self.name = ""
        self.host = ""
        self.port = 0
        self.txt = {}


def _txt_to_dict(props):
    out = {}
    for k, v in props.items():
        if isinstance(k, bytes):
            k = k.decode("utf-8", "ignore")
        if isinstance(v, bytes):
            v = v.decode("utf-8", "ignore")
        out[k] = v
    return out


def discover(timeout=4.0):
    """返回局域网内所有 _airplay._tcp 设备"""
    found = []

    class Handler:
        def add_service(self, zc, type_, name):
            info = zc.get_service_info(type_, name, timeout=3000)
            if info is None:
                return
            f = Found()
            f.name = name.replace("._airplay._tcp.local.", "")
            addrs = info.parsed_addresses(IPVersion.V4Only)
            f.host = addrs[0] if addrs else ""
            f.port = info.port
            f.txt = _txt_to_dict(info.properties)
            found.append(f)

        def update_service(self, *a):
            pass

        def remove_service(self, *a):
            pass

    zc = Zeroconf()
    ServiceBrowser(zc, "_airplay._tcp.local.", Handler())
    time.sleep(timeout)
    zc.close()
    return found


def decode_features(features_hex):
    """features 是 64 位掩码；mDNS 里常写作 '0x4A7FDFD5,0x3C175FDE'（低32,高32）"""
    s = features_hex.strip().replace(" ", "")
    if "," in s:
        lo_s, hi_s = s.split(",")[0], s.split(",")[1]
        val = (int(hi_s, 16) << 32) | int(lo_s, 16)
    else:
        val = int(s, 16)
    return val


def show_key_bits(val):
    print("  关键能力位：")
    for bit, name, desc in KEY_BITS:
        mark = "✅" if (val >> bit) & 1 else "❌"
        print(f"    {mark} bit {bit:>2}  {name:<38} {desc}")


def rtsp_get_info(host, port, timeout=6.0):
    """GET /info —— 最全的设备画像（binary plist）"""
    req = (
        "GET /info RTSP/1.0\r\n"
        "Content-Type: application/x-apple-binary-plist\r\n"
        "User-Agent: AirPlay/980.77.2\r\n"
        "X-Apple-Device-ID: 0x000000000000\r\n"
        "\r\n"
    ).encode()
    with socket.create_connection((host, port), timeout=timeout) as s:
        s.sendall(req)
        s.settimeout(timeout)
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = s.recv(4096)
            if not chunk:
                break
            buf += chunk
        head, _, rest = buf.partition(b"\r\n\r\n")
        headers = head.decode("utf-8", "ignore")
        clen = 0
        for line in headers.split("\r\n"):
            if line.lower().startswith("content-length:"):
                clen = int(line.split(":", 1)[1].strip())
        body = rest
        while len(body) < clen:
            chunk = s.recv(4096)
            if not chunk:
                break
            body += chunk
    return headers, body


def airplay_play(host, port, url, start=0.0, timeout=8.0):
    """
    POST /play —— AirPlay 1 的视频推送核心。
    只发 Content-Location：接收端自己按这个地址去拉流（这正是"推送"而非"镜像"）。
    返回 (状态行, 响应头, 响应体)
    """
    session_id = str(uuid.uuid4()).upper()
    req = (
        "POST /play HTTP/1.1\r\n"
        f"X-Apple-Session-ID: {session_id}\r\n"
        "Content-Length: 0\r\n"
        "Content-Type: text/parameters\r\n"
        "User-Agent: AirPlay/980.77.2\r\n"
        f"Content-Location: {url}\r\n"
        f"Start-Position: {start:.6f}\r\n"
        "X-Apple-Device-ID: 0x000000000000\r\n"
        "\r\n"
    ).encode()
    with socket.create_connection((host, port), timeout=timeout) as s:
        s.sendall(req)
        s.settimeout(timeout)
        buf = b""
        try:
            while b"\r\n\r\n" not in buf:
                chunk = s.recv(4096)
                if not chunk:
                    break
                buf += chunk
        except socket.timeout:
            pass
    head, _, body = buf.partition(b"\r\n\r\n")
    lines = head.decode("utf-8", "ignore").split("\r\n")
    return lines[0] if lines else "(无响应)", lines[1:], body


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="", help="目标 IP；留空则自动 mDNS 发现")
    ap.add_argument("--url", default=DEFAULT_URL, help="测试流地址")
    ap.add_argument("--no-play", action="store_true", help="只采集参数，不做推送测试")
    args = ap.parse_args()

    host, port = args.host, 7000
    target_name = "(指定)"

    if not host:
        print("① mDNS 发现 _airplay._tcp …")
        devices = discover()
        if not devices:
            print("  未发现任何 AirPlay 设备。确认与本机同网段、且未开启客户端隔离。")
            return 1
        for d in devices:
            model = d.txt.get("model", "?")
            mark = "  ← 目标" if model.startswith("AppleTV") else ""
            print(f"  · {d.name:<20} {model:<14} {d.host:<16} :{d.port}{mark}")
        apples = [d for d in devices if d.txt.get("model", "").startswith("AppleTV")]
        if not apples:
            print("  没找到 model 以 AppleTV 开头的设备。")
            return 1
        t = apples[0]
        host, port, target_name = t.host, t.port, t.name
        print(f"\n  选中：{target_name} @ {host}:{port}")
        if t.txt.get("features"):
            print(f"  features = {t.txt['features']}")
            show_key_bits(decode_features(t.txt["features"]))
        print()

    print(f"② GET /info @ {host}:{port}")
    try:
        headers, body = rtsp_get_info(host, port)
        for line in headers.split("\r\n")[:6]:
            print(f"  {line}")
        if body:
            try:
                info = plistlib.loads(body)
                print(f"  画像字段 {len(info)} 项：")
                for k in ("name", "model", "osBuildVersion", "protocolVersion",
                          "sourceVersion", "deviceID"):
                    if k in info:
                        print(f"    {k:<18} = {info[k]}")
                if "features" in info:
                    fv = info["features"]
                    if isinstance(fv, int):
                        print(f"    features           = 0x{fv:016X}")
                        show_key_bits(fv)
                if "statusFlags" in info:
                    sf = info["statusFlags"]
                    print(f"    statusFlags        = 0x{sf:X}")
                    print(f"      LEGACY_PAIRING_BIT(0x200) = {'置位' if sf & 0x200 else '未置位'}")
                    print(f"      PIN_REQUIRED(0x8)         = {'置位' if sf & 0x8 else '未置位'}")
                    print(f"      PASSWORD_BIT(0x80)        = {'置位' if sf & 0x80 else '未置位'}")
            except Exception as e:
                print(f"  plist 解析失败：{e}（原始 {len(body)} 字节）")
    except Exception as e:
        print(f"  ✗ 失败：{e}")

    if args.no_play:
        print("\n（--no-play：跳过推送测试）")
        return 0

    print(f"\n③ POST /play 推送测试")
    print(f"  测试流：{args.url}")
    try:
        status, hdrs, body = airplay_play(host, port, args.url)
        print(f"  状态行：{status}")
        for h in hdrs[:8]:
            if h:
                print(f"    {h}")
        if body:
            print(f"  响应体：{body[:400]!r}")
        print()
        if "200" in status:
            print("  ✅ 设备接受了推送请求 —— 请立刻看 Apple TV 屏幕是否开始播放。")
            print("     若确实播了：AirPlay 视频推送路径可行，可以进入实现阶段。")
            print("     若没播：设备收下了请求但拒绝该流（可能是 URL 不可达/编码不支持）。")
        elif "4" in status or "5" in status:
            print("  ⚠️ 设备明确拒绝。看上面的响应头/响应体，通常会带原因。")
            print("     常见原因：需要先完成配对认证 / 只接受 AirPlay 2 / 需要 HLS 而非 mp4。")
        else:
            print("  响应不明确，把上面完整输出发我判断。")
    except Exception as e:
        print(f"  ✗ 请求失败：{e}")
        print("  可能是端口未开放（老设备 /play 在 7000 但需先 SETUP 会话）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
