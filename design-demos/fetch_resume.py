# -*- coding: utf-8 -*-
"""Range-resumable downloader: beats proxy mid-stream truncation. Pulls picsum seeds + commons portraits."""
import json, os, re, sys, time, urllib.parse, urllib.request, urllib.error

for _k in ("ALL_PROXY", "all_proxy", "HTTP_PROXY", "http_proxy", "HTTPS_PROXY", "https_proxy"):
    os.environ.pop(_k, None)

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "img")
ST = os.path.join(OUT, "_staging")
os.makedirs(ST, exist_ok=True)
UA = "goulan-ui-mock/0.1 (personal design mock)"

def fetch_resumable(url, tries=8):
    """Returns bytes or None. Resumes with Range when the connection dies mid-stream."""
    acc = bytearray()
    total = None
    for attempt in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            if acc:
                req.add_header("Range", "bytes=%d-" % len(acc))
            with urllib.request.urlopen(req, timeout=30) as r:
                status = r.status
                cl = r.headers.get("Content-Length")
                if cl:
                    cl = int(cl)
                if status == 200:
                    acc = bytearray()          # server replayed full body
                    if cl is not None:
                        total = cl
                elif cl is not None:
                    total = len(acc) + cl      # 206: remaining length
                while True:
                    chunk = r.read(65536)
                    if not chunk:
                        break
                    acc.extend(chunk)
            if total is None or len(acc) >= total:
                return bytes(acc) if total is None else bytes(acc[:total])
        except Exception:
            pass
        time.sleep(0.4)
    return None

def save(path, data):
    with open(path, "wb") as f:
        f.write(data)
    return os.path.getsize(path)

# ---- 1) picsum seeds (real Unsplash photos, portrait) ----
seeds = ["noir1", "neon2", "opera3", "hanfu4", "rain5", "shanghai6", "shadow7", "vintage8",
         "mask9", "lantern11", "alley12", "portrait13", "portrait14", "portrait15", "night16",
         "fog18", "mirror20", "costume22", "stage24", "window26", "umbrel28", "tear30",
         "glare32", "candle34", "veil36", "crowd37", "bridge38", "neon39", "opera40", "hanfu41"]
n = 0
for s in seeds:
    p = os.path.join(ST, s + ".jpg")
    if os.path.exists(p) and os.path.getsize(p) > 5000:
        n += 1
        continue
    d = fetch_resumable("https://picsum.photos/seed/%s/480/640" % s)
    if d and len(d) > 5000:
        save(p, d)
        n += 1
    else:
        print("[FAIL picsum]", s)
print("picsum staged", n, "/", len(seeds))

# ---- 2) commons portrait queries (resumable originals) ----
def commons(q):
    params = {"action": "query", "format": "json", "generator": "search",
              "gsrsearch": q, "gsrnamespace": 6, "gsrlimit": 8,
              "prop": "imageinfo", "iiprop": "url|extmetadata|size"}
    url = "https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode(params)
    for a in range(4):
        d = fetch_resumable(url)
        if d:
            try:
                return json.loads(d)
            except Exception:
                pass
        time.sleep(0.8)
    return None

QUERIES = ["peking opera face paint", "hanfu woman", "shanghai 1930s portrait",
           "chinese opera stage", "noir portrait woman"]
idx = 0
for q in QUERIES:
    data = commons(q)
    if not data:
        print("[EMPTY]", q)
        continue
    got = 0
    for p in ((data.get("query") or {}).get("pages") or {}).values():
        if got >= 2:
            break
        ii = (p.get("imageinfo") or [{}])[0]
        u = ii.get("url")
        w, h = ii.get("width") or 0, ii.get("height") or 0
        if not u or not re.search(r"\.(jpe?g|png)$", u.split("?")[0], re.I):
            continue
        if w and h and (h < w * 1.2 or w < 300):
            continue
        d = fetch_resumable(u)
        if not d or len(d) < 9000:
            continue
        idx += 1
        name = "cover%02d.jpg" % idx
        save(os.path.join(OUT, name), d)
        print("saved commons", name, len(d), p.get("title", "")[:60])
        got += 1
print("commons saved", idx)

# ---- 3) contact sheet of staging ----
from PIL import Image, ImageDraw
names = sorted(x for x in os.listdir(ST) if x.endswith(".jpg") and os.path.getsize(os.path.join(ST, x)) > 5000)
thumbs = []
for nm in names:
    try:
        im = Image.open(os.path.join(ST, nm)).convert("RGB")
        im.thumbnail((150, 200))
        thumbs.append((nm, im))
    except Exception:
        pass
if thumbs:
    cols = 10
    rows = (len(thumbs) + cols - 1) // cols
    sheet = Image.new("RGB", (cols * 160, rows * 235), (18, 18, 18))
    dr = ImageDraw.Draw(sheet)
    for i, (nm, im) in enumerate(thumbs):
        x, y = (i % cols) * 160 + 5, (i // cols) * 235 + 5
        sheet.paste(im, (x, y))
        dr.text((x, y + 206), nm.replace(".jpg", ""), fill=(255, 255, 255))
    sheet.save(os.path.join(ST, "_sheet.jpg"), quality=85)
    print("sheet", len(thumbs))