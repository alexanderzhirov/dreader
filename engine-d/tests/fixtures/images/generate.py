#!/usr/bin/env python3
"""Deterministic small local raster decoder fixtures; not deployable assets."""
import binascii
import random
import struct
import subprocess
import zlib
from pathlib import Path
root = Path(__file__).parent

def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", binascii.crc32(kind + data) & 0xffffffff)

def png(name, w, h, depth, col, scan, palette=None, transparency=None, interlace=0):
    info = struct.pack(">IIBBBBB", w,h,depth,col,0,0,interlace)
    encoded = b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",info)
    if palette is not None: encoded += chunk(b"PLTE",palette)
    if transparency is not None: encoded += chunk(b"tRNS",transparency)
    z = zlib.compress(scan, 9)
    encoded += chunk(b"IDAT",z[:len(z)//2])+chunk(b"IDAT",z[len(z)//2:])+chunk(b"IEND",b"")
    (root/name).write_bytes(encoded)

def paeth(a,b,c):
    p=a+b-c
    pa,pb,pc=abs(p-a),abs(p-b),abs(p-c)
    return a if pa<=pb and pa<=pc else b if pb<=pc else c

rows=[
 [0,0,0,255,255,0,0,255,0,255,0,128,0,0,255,0],
 [255,255,255,255,0,0,255,255,32,64,96,128,200,100,0,64],
 [10,20,30,255,40,50,60,200,70,80,90,100,100,110,120,0],
 [255,128,0,255,0,128,255,255,50,200,100,128,99,99,99,255],
 [5,250,125,128,128,5,250,200,250,128,5,150,11,22,33,255],
]
filtered=[]; previous=[0]*16
for filt,row in enumerate(rows):
    encoded=[]
    for i,v in enumerate(row):
        a=row[i-4] if i>=4 else 0
        b=previous[i]
        c=previous[i-4] if i>=4 else 0
        predictor=(0,a,b,(a+b)//2,paeth(a,b,c))[filt]
        encoded.append((v-predictor)&255)
    filtered.append(bytes([filt])+bytes(encoded))
    previous=row
png("rgba-filters.png",4,5,8,6,b"".join(filtered))
expected=[]
for row in rows:
    for i in range(0,16,4):
        r,g,b,a=row[i:i+4]
        gray=(299*r+587*g+114*b+500)//1000
        expected.append((gray*a+255*(255-a)+127)//255)
print("rgba expected:", expected)
png("palette.png",4,1,2,3,b"\0\x1b",bytes([0,0,0,255,0,0,0,255,0,0,0,255]),bytes([255,0,128]))
png("gray1.png",8,1,1,0,b"\0\x69")
png("gray16-alpha.png",2,1,16,4,b"\0"+struct.pack(">HHHH",32768,65535,0,32768))
png("rgb-transparent.png",2,1,8,2,b"\0"+bytes([255,0,0,0,255,0]),transparency=struct.pack(">HHH",255,0,0))
png("interlaced.png",1,1,8,0,b"\0\0",interlace=1)
png("huge-header.png",4096,4096,8,0,b"\0\0")
bad=bytearray((root/"rgba-filters.png").read_bytes());bad[40]^=1
(root/"crc-invalid.png").write_bytes(bad)
# Genuine libjpeg encoder source PPM (no dependency in deployed code).
ppm=b"P6\n32 32\n255\n"+bytes(channel for y in range(32) for x in range(32)
    for channel in ((255,0,0) if y<16 and x<16 else (0,255,0) if y<16 else (0,0,255) if x<16 else (255,255,255)))
for name,options in [("color.jpg",[]),("progressive.jpg",["-interlace","Plane"])]:
    subprocess.run(["convert","ppm:-","-sampling-factor","1x1","-quality","100",*options,str(root/name)],input=ppm,check=True)
rng=random.Random(740)
pgm=b"P5\n128 128\n255\n"+bytes(rng.randrange(256) for _ in range(128*128))
subprocess.run(["convert","pgm:-","-quality","93",str(root/"offscreen.jpg")],input=pgm,check=True)
(root/"truncated.jpg").write_bytes((root/"color.jpg").read_bytes()[:-12])
(root/"shape.svg").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 100 50"><rect width="50" height="50" fill="#000"/><circle cx="75" cy="25" r="10" fill="#999"/></svg>\n')
(root/"no-viewbox.svg").write_text('<svg width="100px" height="50px" xmlns="http://www.w3.org/2000/svg"><rect x="0" y="0" width="50" height="50" fill="black"/></svg>')
(root/"relative.svg").write_text('<svg width="100%" height="100%" viewBox="0 0 300 150" xmlns="http://www.w3.org/2000/svg"><rect width="300" height="150" fill="#ccc"/></svg>')
(root/"external-dtd.svg").write_text('<!DOCTYPE svg SYSTEM "file:///etc/passwd"><svg xmlns="http://www.w3.org/2000/svg" width="100" height="100"></svg>')

# Adam7 fixtures: full 9x9 includes every pass and uneven edge widths.
passes = [(0,0,8,8),(4,0,8,8),(0,4,4,8),(2,0,4,4),(0,2,2,4),(1,0,2,2),(0,1,1,2)]
def filter_rows(rows,bpp):
    result=[]
    if not rows: return b""
    previous=[0]*len(rows[0])
    for index,row in enumerate(rows):
        filt=index%5
        encoded=[]
        for i,v in enumerate(row):
            a=row[i-bpp] if i>=bpp else 0
            b=previous[i]
            c=previous[i-bpp] if i>=bpp else 0
            predicted=(0,a,b,(a+b)//2,paeth(a,b,c))[filt]
            encoded.append((v-predicted)&255)
        result.append(bytes([filt])+bytes(encoded));previous=row
    return b"".join(result)

def scans(matrix, mode, steps):
    result=b""
    for x0,y0,dx,dy in steps:
        rows=[]
        for y in range(y0,9,dy):
            values=[matrix[y][x] for x in range(x0,9,dx)]
            if not values: continue
            if mode=="rgba":
                row=[c for pixel in values for c in pixel]
            else:
                row=[0]*((2*len(values)+7)//8)
                for i,value in enumerate(values):row[i//4]|=value<<(6-2*(i%4))
            rows.append(row)
        result += filter_rows(rows,4 if mode=="rgba" else 1)
    return result

matrix = [[((x*51+y*7)%256,(x*19+y*47)%256,(x*13+y*71)%256,(x*41+y*23)%256)
           for x in range(9)] for y in range(9)]
indices=[[(x+2*y)%4 for x in range(9)] for y in range(9)]
for name,interlace,steps in [("adam7",1,passes),("adam7-reference",0,[(0,0,1,1)])]:
    png(name+"-rgba.png",9,9,8,6,scans(matrix,"rgba",steps),interlace=interlace)
    png(name+"-palette.png",9,9,2,3,scans(indices,"palette",steps),
        bytes([0,0,0,255,0,0,0,255,0,0,0,255]),bytes([255,0,128]),interlace=interlace)
