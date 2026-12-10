# -*- coding: utf-8 -*-
import re
h = open("dir-1.html", encoding="utf-8").read()
print("dot-slash refs:", len(re.findall(r"\./img/", h)))
pat = r'(?<=["\'(= ])(\.{0,2}img/[^"\'<>\s)]+\.(?:jpe?g|png|webp|gif))'
print("new pat:", len(re.findall(pat, h)))
pat2 = r'(\.{1,2}/img/[^"\'<>\s)]+\.(?:jpe?g|png|webp|gif))'
print("old pat:", len(re.findall(pat2, h)))
m = re.findall(r'"[^"]*img/[^"]*"', h)[:6]
for x in m:
    print(repr(x[:90]))