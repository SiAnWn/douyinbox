# -*- coding: utf-8 -*-
"""Openverse-first cover fetch (portrait cinematic photos), commons fallback, then contact sheet."""
import io, json, os, re, sys, time, urllib.parse, urllib.request

for _k in ("ALL_PROXY", "all_proxy", "HTTP_PROXY", "http_proxy", "HTTPS_PROXY", "https_proxy"):
    os.environ.pop(_k, None)

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "img")
os.makedirs(OUT, exist_ok=True)
UA = "goulan-ui-mock/0.1 (personal design mock)"

def get(url, tries=2, timeout=25):
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read()
        except Exception as e:
            last = e
            time.sleep(1.0)
    print("[FAIL]", url[:100], type(last).__name__, str(last)[:70])
    return None

def openverse(q):
    url = "https://api.openverse.org/v1/images/?q=" + urllib.parse.quote(q) + "&page_size=12&mature=false"
    body = get(url)
    if not body:
        return []
    try:
        data = json.loads(body)
    except Exception:
        return []
    out = []
    for it in data.get("results", []):
        w, h = it.get("width") or 0, it.get("height") or 0
        if w and h and h < w * 1.2:
            continue
        if w and w < 350:
            continue
        u = it.get("url")
        if u:
            out.append({"title": (it.get("title") or "").strip(), "url": u,
                        "lic": it.get("license") or "?", "src": it.get("source") or "?"})
    return out

def commons(q):
    params = {"action": "query", "format": "json", "generator": "search",
              "gsrsearch": q, "gsrnamespace": 6, "gsrlimit": 8,
              "prop": "imageinfo", "iiprop": "url|extmetadata|size"}
    url = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(params)
    body = get(url)
    if not body:
        return []
    try:
        data = json.loads(body)
    except Exception:
        return []
    out = []
    for p in ((data.get("query") or {}).get("pages") or {}).values():
        ii = (p.get("imageinfo") or [{}])[0]
        u = ii.get("url")
        if not u or not re.search(r"\.(jpe?g|png|webp)$", u.split("?")[0], re.I):
            continue
        w, h = ii.get("width") or 0, ii.get("height") or 0
        if w and h and h < w * 1.2:
            continue
        out.append({"title": p.get("title", ""), "url": u,
                    "lic": ((ii.get("extmetadata") or {}).get("LicenseShortName") or {}).get("value", "?"), "src": "commons"})
    return out

QUERIES = [
    "woman portrait neon night",
    "film noir shadow portrait",
    "peking opera face",
    "hanfu portrait",
    "dramatic portrait light woman",
    "shanghai street night",
    "man portrait shadow noir",
    "vintage portrait 1930s",
]

saved = []
used_titles = set()
idx = 0
for q in QUERIES:
    items = openverse(q)
    if not items:
        items = commons(q)
    got = 0
    for it in items:
        if got >= 2 or idx >= 14:
            break
        key = it["title"][:60]
        if key in used_titles:
            continue
        used_titles.add(key)
        ext = ".jpg"
        m = re.search(r"\.(jpe?g|png|webp)", it["url"], re.I)
        if m:
            ext = "." + m.group(1).lower().replace("jpeg", "jpg")
        name = "cover%02d%s" % (idx + 1, ext)
        data = get(it["url"], tries=3, timeout=40)
        if not data or len(data) < 9000:
            continue
        with open(os.path.join(OUT, name), "wb") as f:
            f.write(data)
        saved.append(name)
        print("saved", name, len(data), it["lic"], it["src"], it["title"][:60])
        idx += 1
        got += 1
    if got == 0:
        print("[EMPTY]", q)
print("TOTAL", len(saved))

# contact sheet
try:
    from PIL import Image
    paths = [os.path.join(OUT, n) for n in saved]
    if paths:
        thumbs = []
        for p in paths:
            try:
                im = Image.open(p).convert("RGB")
                im.thumbnail((220, 300))
                thumbs.append(im)
            except Exception as e:
                print("[BADIMG]", os.path.basename(p), e)
        cols = 5
        rows = (len(thumbs) + cols - 1) // cols
        cw, ch = 230, 310
        sheet = Image.new("RGB", (cols * cw, rows * ch), (24, 24, 24))
        for i, im in enumerate(thumbs):
            x, y = (i % cols) * cw + 5, (i // cols) * ch + 5
            sheet.paste(im, (x, y))
        sheet.save(os.path.join(HERE, "img", "_contact.jpg"), quality=82)
        print("contact sheet written")
except Exception as e:
    print("[SHEET FAIL]", e)