#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""勾栏 · 局域网视频服务(v1.10.226 配套件, 仅标准库, py3.8+)

用法:
    python lan_server.py --root D:\\Videos --port 8765
手机侧(同一局域网): 勾栏 → 场 → 书架 → 「网」段, 填电脑 IP 与端口连接。

接口:
    GET /api/list?path=相对路径   → {dirs:[], files:[{name,size}], path}
    GET /media/<相对路径>         → 文件流(支持 Range 206, 可拖动进度)
    GET /                         → {root} 自检

安全口径: 局域网同信任, 无鉴权; 路径越界(root 外)一律 404。
"""
import argparse
import json
import os
import socket
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VIDEO_EXTS = {".mp4", ".m4v", ".mov", ".mkv", ".avi", ".ts", ".flv", ".wmv", ".webm", ".m4a", ".mp3"}
CHUNK = 256 * 1024


def lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


class Handler(BaseHTTPRequestHandler):
    root = "."
    protocol_version = "HTTP/1.1"

    def _json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _safe(self, rel):
        """root 内解析; 越界返 None。"""
        rp = os.path.realpath(self.root)
        pp = os.path.realpath(os.path.join(self.root, rel))
        if pp != rp and not pp.startswith(rp + os.sep):
            return None
        return pp

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        if u.path == "/api/list":
            rel = urllib.parse.parse_qs(u.query).get("path", [""])[0]
            d = self._safe(rel)
            if not d or not os.path.isdir(d):
                return self._json(404, {"error": "no dir"})
            dirs, files = [], []
            for name in sorted(os.listdir(d), key=lambda s: s.lower()):
                p = os.path.join(d, name)
                if os.path.isdir(p):
                    dirs.append(name)
                elif os.path.splitext(name)[1].lower() in VIDEO_EXTS:
                    try:
                        sz = os.path.getsize(p)
                    except OSError:
                        sz = 0
                    files.append({"name": name, "size": sz})
            return self._json(200, {"dirs": dirs, "files": files, "path": rel})
        if u.path.startswith("/media/"):
            rel = urllib.parse.unquote(u.path[len("/media/"):])
            p = self._safe(rel)
            if not p or not os.path.isfile(p):
                return self._json(404, {"error": "no file"})
            size = os.path.getsize(p)
            ext = os.path.splitext(p)[1].lower()
            ctype = "video/mp4"
            if ext in (".mov",):
                ctype = "video/quicktime"
            elif ext in (".webm",):
                ctype = "video/webm"
            elif ext in (".m4a", ".mp3"):
                ctype = "audio/mp4" if ext == ".m4a" else "audio/mpeg"
            rng = self.headers.get("Range", "")
            start, end, partial = 0, size - 1, False
            if rng.startswith("bytes="):
                partial = True
                a, _, b = rng[6:].partition("-")
                try:
                    start = int(a) if a else 0
                    end = int(b) if b else size - 1
                except ValueError:
                    return self._json(400, {"error": "bad range"})
                end = min(end, size - 1)
            length = max(0, end - start + 1)
            self.send_response(206 if partial else 200)
            self.send_header("Content-Type", ctype)
            self.send_header("Accept-Ranges", "bytes")
            if partial:
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
            self.send_header("Content-Length", str(length))
            self.end_headers()
            with open(p, "rb") as f:
                f.seek(start)
                left = length
                while left > 0:
                    chunk = f.read(min(CHUNK, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
            return
        if u.path == "/":
            return self._json(200, {"root": os.path.basename(self.root) or "lan"})
        self._json(404, {"error": "no route"})

    def log_message(self, fmt, *args):
        pass  # 局域网自用, 日志从简


def main():
    ap = argparse.ArgumentParser(description="勾栏局域网视频服务")
    ap.add_argument("--root", default=os.getcwd(), help="视频根目录")
    ap.add_argument("--port", type=int, default=8765, help="端口")
    a = ap.parse_args()
    Handler.root = os.path.realpath(a.root)
    if not os.path.isdir(Handler.root):
        raise SystemExit("root 不是目录: " + a.root)
    srv = ThreadingHTTPServer(("0.0.0.0", a.port), Handler)
    ip = lan_ip()
    print("LAN root : " + Handler.root)
    print("LAN ip   : " + ip + "  (port " + str(a.port) + ")")
    print("phone url: http://" + ip + ":" + str(a.port))
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()