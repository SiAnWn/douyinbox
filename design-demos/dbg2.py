# -*- coding: utf-8 -*-
import re
s = 'x "./img/cover01.jpg" y img/_staging/rain5.jpg'
p1 = r'(?<=["\'(= ])(\.{0,2}img/[^"\'<>\s)]+\.(?:jpe?g|png|webp|gif))'
print("p1", len(re.findall(p1, s)))
p2 = r'(?<=["\x27(= ])(\.{0,2}img/[^"\x27<>\s)]+\.(?:jpe?g|png|webp|gif))'
print("p2", len(re.findall(p2, s)))
h = open("dir-1.html", encoding="utf-8").read()
print("p2 on file", len(re.findall(p2, h)))