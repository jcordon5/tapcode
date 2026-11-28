"""Generates icon-180.png and icon-512.png (full background: iOS rounds the corners)."""
import math, struct, zlib, sys
def seg(px, py, ax, ay, bx, by):
    dx, dy = bx-ax, by-ay; t = max(0, min(1, ((px-ax)*dx+(py-ay)*dy)/(dx*dx+dy*dy)))
    return math.hypot(px-ax-t*dx, py-ay-t*dy)
SEGS = [(140,176,224,256),(224,256,140,336),(268,336,372,336)]
def png(n, path):
    bg, fg, r = (0xc9,0x64,0x42), (255,255,255), 20*n/512
    rows = []
    for y in range(n):
        row = bytearray([0])
        for x in range(n):
            px, py = (x+.5)*512/n, (y+.5)*512/n
            d = min(seg(px,py,*s) for s in SEGS) - 20
            a = max(0, min(1, .5 - d*n/512))
            row += bytes(round(bg[i]*(1-a)+fg[i]*a) for i in range(3))
        rows.append(bytes(row))
    raw = zlib.compress(b''.join(rows), 9)
    ch = lambda t, d: struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d) & 0xffffffff)
    open(path,'wb').write(b'\x89PNG\r\n\x1a\n' + ch(b'IHDR', struct.pack('>IIBBBBB', n, n, 8, 2, 0, 0, 0)) + ch(b'IDAT', raw) + ch(b'IEND', b''))
for n in (180, 512): png(n, f'{sys.argv[1]}/icon-{n}.png')
