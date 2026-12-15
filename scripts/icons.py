#!/usr/bin/env python3
"""Genera los iconos en PNG sin descargar fuentes ni paquetes."""
from pathlib import Path
import math, struct, zlib
root = Path(__file__).resolve().parents[1] / "icons"

def png(path, size, pixel):
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t+d))
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        for x in range(size):
            rows.extend(pixel((x+.5)/size, (y+.5)/size))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size,size,8,6,0,0,0)) +
                     chunk(b"IDAT", zlib.compress(rows,9)) + chunk(b"IEND",b""))

def glyph():
    # Matriz de los controles; tres ajustes con tiradores de color menta.
    cells={}
    for y,k in [(-6,-4),(0,3),(6,-1)]:
        for x in range(-9,10): cells[(x,y)]=1
        for dy in (-2,-1,0,1,2):
            for dx in (-1,0,1):
                if abs(dy)==2 and abs(dx)==1: continue
                cells[(k+dx,y+dy)]=2
    return cells

CELLS = glyph()

def raster(x,y,step,bar=False):
    gx,gy=(x-.5)/step,(y-.5)/step
    ix,iy=round(gx),round(gy)
    mark=CELLS.get((ix,iy),0)
    distance=math.hypot(gx-ix,gy-iy)
    if bar:
        return (0,0,0,round(max(0,min(1,(.47-distance)*4))*255) if mark else 0)
    if mark:
        radius=.43 if (ix+iy)%5 else .36
        a=max(0,min(1,(radius-distance)*7))
        color=(154,229,202) if mark==2 else (248,249,249)
        return (*[round(c*a) for c in color],255)
    haze = max(0,1-math.hypot(gx/13,gy/13))
    faint=round(34*haze*max(0,min(1,(.20-distance)*8)))
    return (faint,faint,faint,255)

def app(x,y):
    # Negro puro y trama de puntos tenue, como iNexoTTY e iNexoKey.
    d=math.hypot(max(abs(x-.5)-.30,0), max(abs(y-.5)-.30,0))
    alpha=max(0,min(1,(.192-d)*256))
    r,g,b,_=raster(x,y,.032)
    return (r,g,b,round(alpha*255))

def tray(x,y):
    # Silueta de alto contraste para la barra, sin usar la trama a escala pequeña.
    coverage = 0.0
    for row, knob in ((.215, .35), (.50, .67), (.785, .46)):
        bar = math.hypot(x - min(max(x, .12), .88), y - row) - .044
        handle = math.hypot(x - knob, y - row) - .104
        coverage = max(coverage, max(0, min(1, .5 - min(bar, handle) * 55)))
    return (0, 0, 0, round(coverage * 255))

root.mkdir(exist_ok=True)
png(root/"app.png",256,app)
png(root/"tray.png",44,tray)
payload=(root/"app.png").read_bytes()
(root/"icon.ico").write_bytes(struct.pack("<HHHBBBBHHII",0,1,1,0,0,0,0,1,32,len(payload),22)+payload)
