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

def distance(x,y,a,b):
    vx,vy = b[0]-a[0], b[1]-a[1]
    t=max(0,min(1,((x-a[0])*vx+(y-a[1])*vy)/(vx*vx+vy*vy)))
    return math.hypot(x-a[0]-t*vx,y-a[1]-t*vy)

def mark(x,y):
    # Caja compacta, asa y cierres. Los tres puntos menta enlazan con iNexoTTY.
    outline=[((.20,.38),(.80,.38)),((.80,.38),(.80,.70)),
             ((.80,.70),(.20,.70)),((.20,.70),(.20,.38)),
             ((.40,.38),(.40,.27)),((.40,.27),(.60,.27)),((.60,.27),(.60,.38)),
             ((.20,.48),(.34,.48)),((.66,.48),(.80,.48))]
    d=min(distance(x,y,a,b) for a,b in outline)
    dd=min(math.hypot(x-z,y-.55) for z in (.40,.50,.60))
    edge=max(0,min(1,(.032-d)*75))
    dot=max(0,min(1,(.035-dd)*75))
    return (2,dot) if dot>edge else (1,edge) if edge else (0,0)

def app(x,y):
    # Esquinas transparentes; el fondo oscuro forma parte del icono de la aplicación.
    d=math.hypot(max(abs(x-.5)-.27,0), max(abs(y-.5)-.27,0))
    bg=max(0,min(1,(.20-d)*250))
    m,a=mark(x,y)
    base=(12,15,19)
    fg=(130,255,207) if m==2 else (246,248,255) if m==1 else base
    return (*[round(b+(f-b)*a) for b,f in zip(base,fg)],round(bg*255))

def tray(x,y):
    # Plantilla monocroma; macOS escoge el color de la barra.
    m,a=mark((x-.5)*.8+.5,(y-.5)*.8+.5)
    return (0,0,0,round(a*255) if m else 0)

root.mkdir(exist_ok=True)
png(root/"app.png",256,app)
png(root/"tray.png",44,tray)
payload=(root/"app.png").read_bytes()
(root/"icon.ico").write_bytes(struct.pack("<HHHBBBBHHII",0,1,1,0,0,0,0,1,32,len(payload),22)+payload)
