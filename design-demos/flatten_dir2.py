# -*- coding: utf-8 -*-
import re
p = "dir-2.html"
h = open(p, encoding="utf-8").read()
pat = re.compile(r"IMG\+'([^']+)'")
n = len(pat.findall(h))
h = pat.sub(lambda m: "'img/_staging/%s'" % m.group(1), h)
open(p, "w", encoding="utf-8").write(h)
print("flattened", n)