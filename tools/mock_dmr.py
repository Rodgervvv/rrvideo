#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Mock DLNA MediaRenderer（开发联调用）
- SSDP 组播响应 M-SEARCH（ST=MediaRenderer:1）
- 提供 description.xml / AVTransport SOAP / RenderingControl SOAP
- 模拟播放状态机（位置随真实时间推进、可 Seek/暂停）
- SetAVTransportURI 时主动探测媒体 URL（Range 请求）→ 用于验证手机端投屏代理

用法：python3 tools/mock_dmr.py [port]   （默认 8300）
"""
import re
import socket
import sys
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8300
UDN = 'uuid:mock-dmr-tvbox-0001'
AVT = 'urn:schemas-upnp-org:service:AVTransport:1'
RCS = 'urn:schemas-upnp-org:service:RenderingControl:1'
MEDIA_DURATION_S = 5400.0  # 模拟时长 1:30:00


def log(msg):
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(('8.8.8.8', 80))
        return s.getsockname()[0]
    finally:
        s.close()


IP = lan_ip()


def fmt_time(sec):
    sec = max(0, int(sec))
    return f"{sec // 3600:02d}:{sec % 3600 // 60:02d}:{sec % 60:02d}"


def parse_time(s):
    parts = s.strip().split(':')
    try:
        if len(parts) == 3:
            return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
        if len(parts) == 2:
            return int(parts[0]) * 60 + float(parts[1])
    except ValueError:
        return -1
    return -1


class Renderer:
    """AVTransport 状态机"""

    def __init__(self):
        self.lock = threading.Lock()
        self.state = 'NO_MEDIA_PRESENT'
        self.uri = ''
        self.metadata = ''
        self.base = 0.0          # 基准位置（秒）
        self.base_at = time.time()
        self.volume = 40
        self.playing_since = None

    def position(self):
        with self.lock:
            if self.state == 'PLAYING':
                pos = self.base + (time.time() - self.base_at)
            else:
                pos = self.base
            return min(pos, MEDIA_DURATION_S)

    def set_uri(self, uri, meta):
        with self.lock:
            self.uri = uri
            self.metadata = meta
            self.state = 'STOPPED'
            self.base = 0.0
            self.base_at = time.time()
        log(f"SetAVTransportURI: {uri[:120]}")
        if meta:
            m = re.search(r'<dc:title>(.*?)</dc:title>', meta, re.S)
            if m:
                log(f"  标题: {m.group(1)[:80]}")
        threading.Thread(target=self._probe, args=(uri,), daemon=True).start()

    def _probe(self, uri):
        """按电视的行为拉一小段（Range），验证手机侧代理是否可用"""
        try:
            req = urllib.request.Request(uri, headers={
                'Range': 'bytes=0-1023',
                'User-Agent': 'MockDMR/1.0 UPnP/1.0',
            })
            with urllib.request.urlopen(req, timeout=10) as r:
                data = r.read(64)
                log(f"  拉流探测: HTTP {r.status} type={r.headers.get('Content-Type')} "
                    f"len={r.headers.get('Content-Length')} cr={r.headers.get('Content-Range')} "
                    f"首字节={data[:16]!r}")
        except Exception as e:
            log(f"  拉流探测失败: {e!r}")

    def play(self):
        with self.lock:
            if self.state == 'PAUSED_PLAYBACK':
                self.state = 'PLAYING'
                self.base_at = time.time()
            elif self.state in ('STOPPED',):
                self.state = 'PLAYING'
                self.base = self.base  # 从当前位置继续
                self.base_at = time.time()
        log(f"Play (pos={fmt_time(self.position())})")

    def pause(self):
        with self.lock:
            if self.state == 'PLAYING':
                self.base = min(self.base + (time.time() - self.base_at), MEDIA_DURATION_S)
                self.state = 'PAUSED_PLAYBACK'
        log(f"Pause (pos={fmt_time(self.position())})")

    def stop(self):
        with self.lock:
            self.state = 'STOPPED'
            self.base = 0.0
            self.base_at = time.time()
        log("Stop")

    def seek(self, target_s):
        with self.lock:
            self.base = max(0.0, min(target_s, MEDIA_DURATION_S))
            self.base_at = time.time()
        log(f"Seek -> {fmt_time(target_s)}")


R = Renderer()


def soap_response(action, service, inner):
    return f'''<?xml version="1.0" encoding="utf-8"?>
<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
<s:Body><u:{action}Response xmlns:u="{service}">{inner}</u:{action}Response></s:Body>
</s:Envelope>'''


def val(body, tag):
    m = re.search(rf'<{tag}>(.*?)</{tag}>', body, re.S)
    return m.group(1) if m else ''


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, fmt, *args):
        pass  # 用自定义日志

    def _send(self, code, body, ctype='text/xml; charset="utf-8"'):
        data = body.encode('utf-8')
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Connection', 'close')
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == '/description.xml':
            xml = f'''<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
<specVersion><major>1</major><minor>0</minor></specVersion>
<device>
<deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
<friendlyName>Mock TV (TVBox 联调)</friendlyName>
<manufacturer>tvbox-dev</manufacturer>
<modelName>MockDMR</modelName>
<UDN>{UDN}</UDN>
<serviceList>
<service>
<serviceType>{AVT}</serviceType>
<serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
<SCPDURL>/AVTransport/scpd.xml</SCPDURL>
<controlURL>/AVTransport/control</controlURL>
<eventSubURL>/AVTransport/event</eventSubURL>
</service>
<service>
<serviceType>{RCS}</serviceType>
<serviceId>urn:upnp-org:serviceId:RenderingControl</serviceId>
<SCPDURL>/RenderingControl/scpd.xml</SCPDURL>
<controlURL>/RenderingControl/control</controlURL>
<eventSubURL>/RenderingControl/event</eventSubURL>
</service>
</serviceList>
</device>
</root>'''
            log("GET /description.xml")
            self._send(200, xml)
        else:
            self._send(404, 'not found', 'text/plain')

    def do_POST(self):
        length = int(self.headers.get('Content-Length', '0'))
        body = self.rfile.read(length).decode('utf-8', 'ignore')
        soap_action = self.headers.get('SOAPACTION', '').strip('"')
        action = soap_action.split('#')[-1] if '#' in soap_action else ''
        with R.lock:
            state = R.state
            pos = R.position()
        if self.path == '/AVTransport/control':
            if action == 'SetAVTransportURI':
                R.set_uri(val(body, 'CurrentURI'), val(body, 'CurrentURIMetaData'))
                self._send(200, soap_response(action, AVT, ''))
            elif action == 'Play':
                R.play()
                self._send(200, soap_response(action, AVT, ''))
            elif action == 'Pause':
                R.pause()
                self._send(200, soap_response(action, AVT, ''))
            elif action == 'Stop':
                R.stop()
                self._send(200, soap_response(action, AVT, ''))
            elif action == 'Seek':
                t = parse_time(val(body, 'Target'))
                if t >= 0:
                    R.seek(t)
                    self._send(200, soap_response(action, AVT, ''))
                else:
                    self._send(500, soap_response('Fault', AVT, '<errorCode>711</errorCode>'))
            elif action == 'GetPositionInfo':
                inner = (f'<Track>0</Track><TrackDuration>{fmt_time(MEDIA_DURATION_S)}</TrackDuration>'
                         f'<TrackURI>{R.uri}</TrackURI><RelTime>{fmt_time(pos)}</RelTime>'
                         f'<AbsTime>{fmt_time(pos)}</AbsTime>')
                self._send(200, soap_response(action, AVT, inner))
            elif action == 'GetMediaInfo':
                inner = (f'<NrTracks>1</NrTracks><MediaDuration>{fmt_time(MEDIA_DURATION_S)}</MediaDuration>'
                         f'<CurrentURI>{R.uri}</CurrentURI>')
                self._send(200, soap_response(action, AVT, inner))
            elif action == 'GetTransportInfo':
                self._send(200, soap_response(action, AVT,
                                              f'<CurrentTransportState>{state}</CurrentTransportState>'
                                              f'<CurrentTransportStatus>OK</CurrentTransportStatus>'))
            elif action == 'GetTransportSettings':
                self._send(200, soap_response(action, AVT, '<PlayMode>NORMAL</PlayMode>'))
            else:
                log(f"AVTransport 未知动作: {action}")
                self._send(500, soap_response('Fault', AVT, '<errorCode>401</errorCode>'))
        elif self.path == '/RenderingControl/control':
            if action == 'GetVolume':
                self._send(200, soap_response(action, RCS, f'<CurrentVolume>{R.volume}</CurrentVolume>'))
            elif action == 'SetVolume':
                v = val(body, 'DesiredVolume')
                if v.isdigit():
                    R.volume = int(v)
                    log(f"SetVolume -> {R.volume}")
                self._send(200, soap_response(action, RCS, ''))
            elif action == 'GetMute':
                self._send(200, soap_response(action, RCS, '<CurrentMute>0</CurrentMute>'))
            else:
                self._send(500, soap_response('Fault', RCS, '<errorCode>401</errorCode>'))
        else:
            log(f"未知 POST 路径: {self.path} action={action}")
            self._send(404, 'not found', 'text/plain')


def ssdp_thread():
    """SSDP 组播监听 + M-SEARCH 响应"""
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
    except (AttributeError, OSError):
        pass
    sock.bind(('', 1900))
    mreq = socket.inet_aton('239.255.255.250') + socket.inet_aton(IP)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
    log(f"SSDP 监听中（{IP}:1900，组播 239.255.255.250）")
    while True:
        try:
            data, addr = sock.recvfrom(4096)
            text = data.decode('utf-8', 'ignore')
            if not text.startswith('M-SEARCH'):
                continue
            st = ''
            m = re.search(r'ST:\s*(.+)', text, re.I)
            if m:
                st = m.group(1).strip()
            log(f"M-SEARCH from {addr[0]} st={st}")
            if 'ssdp:all' in st or 'MediaRenderer' in st or st == 'upnp:rootdevice':
                resp = (
                    'HTTP/1.1 200 OK\r\n'
                    'CACHE-CONTROL: max-age=1800\r\n'
                    'EXT:\r\n'
                    f'LOCATION: http://{IP}:{PORT}/description.xml\r\n'
                    'SERVER: MockDMR/1.0 UPnP/1.0\r\n'
                    f'ST: {st if st else "urn:schemas-upnp-org:device:MediaRenderer:1"}\r\n'
                    f'USN: {UDN}::{st if st else "urn:schemas-upnp-org:device:MediaRenderer:1"}\r\n'
                    '\r\n'
                )
                sock.sendto(resp.encode('utf-8'), addr)
        except Exception as e:
            log(f"SSDP 错误: {e!r}")


def main():
    log(f"Mock DLNA 渲染器启动: http://{IP}:{PORT}/description.xml")
    log(f"提示：确保手机与本机在同一 Wi-Fi；防火墙需放行 Python 的入站连接")
    t = threading.Thread(target=ssdp_thread, daemon=True)
    t.start()
    srv = ThreadingHTTPServer(('0.0.0.0', PORT), Handler)
    srv.serve_forever()


if __name__ == '__main__':
    main()
