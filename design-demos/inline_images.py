# -*- coding: utf-8 -*-
"""把 dir-*.html 里引用的 ./img/... 图片内联成 base64 data URL，产出单文件交付版。
用法: python inline_images.py dir-1.html [dir-2.html dir-3.html]
产物: <name>-final.html（原文件保留为可编辑源）。"""
import base64, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))

def inline(path):
    name = os.path.splitext(os.path.basename(path))[0]
    html = open(path, encoding="utf-8").read()
    missing = []

    cache = {}

    def repl(m):
        rel = m.group(1).strip()
        if rel in cache:
            return cache[rel]
        p = os.path.normpath(os.path.join(HERE, os.path.dirname(path), rel))
        if not os.path.exists(p):
            missing.append(rel)
            return m.group(0)
        ext = os.path.splitext(p)[1].lower()
        mime = {".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png",
                ".webp": "image/webp", ".gif": "image/gif"}.get(ext, "image/jpeg")
        data = "data:%s;base64,%s" % (mime, base64.b64encode(open(p, "rb").read()).decode())
        cache[rel] = data
        return data

    out = re.sub(r'(?<=["\'(= ])(\.{0,2}/?img/[^"\'<>\s)]+\.(?:jpe?g|png|webp|gif))', repl, html)
    dst = os.path.join(HERE, name + "-final.html")
    open(dst, "w", encoding="utf-8").write(out)
    kb = os.path.getsize(dst) // 1024
    print(dst, "%dKB" % kb, "missing:" + str(missing) if missing else "all inlined")

for a in sys.argv[1:]:
    inline(a)