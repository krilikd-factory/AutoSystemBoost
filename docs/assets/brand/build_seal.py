#!/usr/bin/env python3
"""The seal of KRILIKD FACTORY: seal.svg, and seal.png for the avatars (GitHub, Telegram: set by hand).
seal_bot.png is the same seal for the profile of the Telegram bot: BOT and AI in place of FACTORY and KF.

usage: python3 build_seal.py          (run from anywhere)

A stepped emerald pyramid on the chequered floor of the lodge; its capstone is a cut emerald in gold with
the point within a circle, the sign of the older seal. No eye: that is the mark of KriSUSFS. The ring names
the five layers clockwise from the kernel up, with ASB, the top layer, at the very top. All words are
outlines, so the picture needs no fonts where it is shown.
build_brand.py takes seal.svg into the factory banner and the profile header; ASB-logs bot/banners/emblem.svg
is a copy. Needs fontTools, the fonts Inter Display and JetBrains Mono, node with playwright (Chromium).
"""
import math
import pathlib
import random
import subprocess
import tempfile

from fontTools.ttLib import TTFont
from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
INTER="/usr/share/fonts/opentype/inter/"; JBM="/usr/share/fonts/truetype/jetbrains-mono/"
class Face:
    def __init__(s,p): s.f=TTFont(p); s.g=s.f.getGlyphSet(); s.c=s.f.getBestCmap(); s.u=s.f["head"].unitsPerEm
    def adv(s,ch,size): return s.f["hmtx"][s.c[ord(ch)]][0]*size/s.u
    def path(s,ch,size,x=0,y=0):
        k=size/s.u; pen=SVGPathPen(s.g,ntos=lambda v:f"{v:.1f}".rstrip("0").rstrip(".")); s.g[s.c[ord(ch)]].draw(TransformPen(pen,(k,0,0,-k,x,y))); return pen.getCommands()
    def width(s,t,size,sp): return sum(s.adv(c,size)+sp for c in t)-sp
    def line(s,t,size,cx,y,sp=0):
        x=cx-s.width(t,size,sp)/2; o=""
        for c in t: o+=s.path(c,size,x,y); x+=s.adv(c,size)+sp
        return o
black,bold,mono=Face(INTER+"InterDisplay-Black.otf"),Face(INTER+"InterDisplay-ExtraBold.otf"),Face(JBM+"JetBrainsMono-Bold.ttf")
C=512; INK="#010d09"
JADE=("#021f17","#07503c","#0f9a72","#4fe9b9","#d6fff1")
def jade(v):
    v=max(0,min(.999,v))*(len(JADE)-1); a,b,t=JADE[int(v)],JADE[int(v)+1],v-int(v)
    return "#"+"".join(f"{round(int(a[i:i+2],16)*(1-t)+int(b[i:i+2],16)*t):02x}" for i in (1,3,5))
def poly(p): return "M"+"L".join(f"{x:.1f} {y:.1f}" for x,y in p)+"Z"
def lin(i,x1,y1,x2,y2,*st,extra=""): return f'<linearGradient id="{i}" x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}"{extra}>'+"".join(f'<stop offset="{o}" stop-color="{c}"/>' for o,c in st)+"</linearGradient>"
def rad(i,cx,cy,r,*st,extra=""): return f'<radialGradient id="{i}" cx="{cx}" cy="{cy}" r="{r}"{extra}>'+"".join(f'<stop offset="{o}" stop-color="{c}"'+(f' stop-opacity="{a[0]}"' if a else "")+"/>" for o,c,*a in st)+"</radialGradient>"
DEFS="<defs>"+"".join((
 rad("bg","50%","42%","62%",(0,"#0e2c23"),(.5,"#061410"),(1,"#010302")),
 rad("field","50%","36%","62%",(0,"#1c8f6d"),(.35,"#0b4a38"),(.75,"#04211a"),(1,"#020f0b")),
 rad("glory","50%","50%","50%",(0,"#fff6d0",.95),(.35,"#ffd977",.45),(1,"#ffd977",0)),
 lin("rim",0,0,1,1,(0,"#fff6d6"),(.22,"#e9c370"),(.45,"#a87426"),(.6,"#e2b45c"),(.8,"#8a5d1d"),(1,"#5b390d")),
 lin("rimi",1,1,0,0,(0,"#fff1c4"),(.3,"#d6a64c"),(.65,"#80561a"),(1,"#4d300a")),
 lin("gold",0,0,1,1,(0,"#fff1c4"),(.4,"#e4b75f"),(1,"#9a6a22")),
 lin("goldv",0,0,0,1,(0,"#fffbe6"),(.3,"#f3d183"),(.52,"#c98f35"),(.56,"#e9bf69"),(1,"#8a5d1d")),
 lin("pearl",0,0,0,1,(0,"#ffffff"),(.45,"#eafff7"),(.55,"#a9f1d8"),(1,"#4fd3a8")),
 lin("enamel",0,0,0,1,(0,"#0d5a45"),(.12,"#07382b"),(1,"#02130e")),
 lin("dark",0,0,0,1,(0,"#0c5a45"),(1,"#021a13")),
 lin("shade",0,0,0,1,(0,"#010f0b"),(1,"#010f0b")).replace('"/><stop offset="1" stop-color="#010f0b"','" stop-opacity="0"/><stop offset="1" stop-color="#010f0b" stop-opacity=".85"'),
 rad("rayg",506,300,420,(0,"#ffe9a8",.95),(.45,"#f1cd7d",.7),(1,"#c98f35",.12),extra=' gradientUnits="userSpaceOnUse"'),
 rad("sun","38%","34%","70%",(0,"#fffbe6"),(.5,"#f0c466"),(1,"#8a5d1d")),
))+'''<filter id="drop" x="-20%" y="-20%" width="140%" height="150%"><feDropShadow dx="4" dy="10" stdDeviation="9" flood-color="#000c08" flood-opacity=".75"/></filter>
<filter id="soft" x="-60%" y="-60%" width="220%" height="220%"><feGaussianBlur stdDeviation="16"/></filter>
<clipPath id="inner"><circle cx="512" cy="512" r="424"/></clipPath>'''
# ---------- rims and inscription
def ring(r,w,g): return f'<circle cx="512" cy="512" r="{r}" fill="none" stroke="{g}" stroke-width="{w}"/>'
def bevel(r,w): return ring(r,w+5,INK)+ring(r,w,"url(#rim)")+ring(r,w*.42,"url(#rimi)")+ring(r+w/2-1.2,1.8,"#fff3cf")[:-2]+' stroke-opacity=".55"/>'
def inscription():
    words="KERNEL ✶ SUSFS ✶ ZYGISK ✶ INTEGRITY ✶ ASB ✶ "; size,r=35,447
    text=words*2; step=2*math.pi/len(text); start=-math.pi/2-step*(len("KERNEL")+0)/2+0
    # AutoSystemBoost, the top layer, stands at the very top (and at the very bottom)
    at=text.index("ASB")+1; glyphs={}; out=""
    for i,ch in enumerate(text):
        a=(i-at)*step
        if ch==" ": continue
        if ch=="✶":
            x,y=C+(r+13)*math.sin(a),C-(r+13)*math.cos(a)
            out+=f'<use href="#star" transform="translate({x:.1f} {y:.1f}) rotate({math.degrees(a):.1f})"/>'; continue
        g=glyphs.setdefault(ch,f"g{ord(ch)}")
        x,y=C+r*math.sin(a),C-r*math.cos(a)
        out+=f'<use href="#{g}" transform="translate({x:.1f} {y:.1f}) rotate({math.degrees(a):.2f})"/>'
    star="M"+"L".join(f"{(10 if k%2==0 else 3.6)*math.sin(math.pi*k/6):.1f} {-(10 if k%2==0 else 3.6)*math.cos(math.pi*k/6):.1f}" for k in range(12))+"Z"
    d="".join(f'<path id="{g}" d="{mono.path(c,size,-mono.adv(c,size)/2,0)}"/>' for c,g in glyphs.items())+f'<path id="star" d="{star}"/>'
    return d, f'<g fill="#010d09" transform="translate(1.5 2.5)">{out}</g><g fill="#f1cd7d">{out}</g>'
gd,ins=inscription()
# ---------- pyramid
AX,AY,BY,K=506,122,768,.445
hw=lambda y:(y-AY)*K
SIDE=.1                                    # the right face recedes: extra width per unit of height, base rises
def right(y): return AX+hw(y)*(1+SIDE*2.0), y-hw(y)*.16
CUT=412
rnd=random.Random(5)
body=""
rows=8; ys=[CUT+20+(BY-CUT-20)*(i/rows)**.96 for i in range(rows+1)]
front=poly(((AX-hw(ys[0]),ys[0]),(AX+hw(ys[0]),ys[0]),(AX+hw(BY),BY),(AX-hw(BY),BY)))
sidep=poly(((AX+hw(ys[0]),ys[0]),right(ys[0]),right(BY),(AX+hw(BY),BY)))
topf=poly(((AX-hw(ys[0]),ys[0]),(AX-hw(ys[0])+30,ys[0]-14),right(ys[0]),(AX+hw(ys[0]),ys[0])))
body+=f'<path d="{front}" fill="{INK}" stroke="{INK}" stroke-width="10" stroke-linejoin="round"/><path d="{sidep}" fill="{INK}" stroke="{INK}" stroke-width="10" stroke-linejoin="round"/>'
for i in range(rows):
    y0,y1=ys[i]+1.6,ys[i+1]-1.6; n=4+i
    cuts=[-1]+[(-1+2*(j+(.5 if i%2 else 0)+rnd.uniform(-.1,.1))/n) for j in range(1,n) ]+[1]
    cuts=sorted(c for c in cuts if -1<=c<=1)
    for a,b in zip(cuts,cuts[1:]):
        m=(a+b)/2; v=.60-.17*(m+1)-.16*i/rows+rnd.uniform(-.055,.055)
        g0,g1=1.6,1.6
        p=((AX+a*hw(y0)+g0,y0),(AX+b*hw(y0)-g1,y0),(AX+b*hw(y1)-g1,y1),(AX+a*hw(y1)+g0,y1))
        body+=f'<path d="{poly(p)}" fill="{jade(v)}"/><path d="M{p[3][0]:.1f} {p[3][1]:.1f}L{p[0][0]:.1f} {p[0][1]+1:.1f}L{p[1][0]:.1f} {p[1][1]+1:.1f}" fill="none" stroke="{jade(v+.27)}" stroke-width="2.4"/><path d="M{p[1][0]:.1f} {p[1][1]:.1f}L{p[2][0]:.1f} {p[2][1]-1:.1f}L{p[3][0]:.1f} {p[3][1]-1:.1f}" fill="none" stroke="{jade(v-.22)}" stroke-width="2.2"/>'
    # side face: two stones a course
    L0,L1=(AX+hw(y0)+2,y0),(AX+hw(y1)+2,y1); R0,R1=right(y0),right(y1)
    t=.38 if i%2 else .62
    mid=lambda A,B:(A[0]+(B[0]-A[0])*t,A[1]+(B[1]-A[1])*t)
    for A0,B0,A1,B1 in ((L0,mid(L0,R0),L1,mid(L1,R1)),(mid(L0,R0),R0,mid(L1,R1),R1)):
        body+=f'<path d="{poly((A0,B0,B1,A1))}" fill="{jade(.14+rnd.uniform(-.03,.04))}" stroke="{INK}" stroke-width="2.4"/>'
body+=f'<path d="{topf}" fill="{jade(.72)}" stroke="#d6fff1" stroke-opacity=".5" stroke-width="1.5"/>'
body+=f'<path d="M{AX-hw(ys[0]):.1f} {ys[0]:.1f}L{AX-hw(BY):.1f} {BY}" stroke="#d6fff1" stroke-width="3" stroke-opacity=".7"/>'
plinth=lambda y,h,e:f'<path d="{poly(((AX-hw(BY)-e,y),(AX+hw(BY)+e,y),(AX+hw(BY)+e,y+h),(AX-hw(BY)-e,y+h)))}" fill="url(#goldv)" stroke="{INK}" stroke-width="4"/><path d="{poly(((AX+hw(BY)+e,y),(right(BY)[0]+e*.8,right(BY)[1]-2),(right(BY)[0]+e*.8,right(BY)[1]+h-4),(AX+hw(BY)+e,y+h)))}" fill="#6b4512" stroke="{INK}" stroke-width="4" stroke-linejoin="round"/>'
body+=plinth(BY,16,8)
floor=""
for i in range(6):
    f0,f1=(i/6)**1.7,((i+1)/6)**1.7; y0,y1=742+200*f0,742+200*f1
    w0,w1=58+70*f0,58+70*f1
    for j in range(-9,9):
        if (i+j)%2: floor+=poly(((512+j*w0,y0),(512+(j+1)*w0,y0),(512+(j+1)*w1,y1),(512+j*w1,y1)))
# ---------- capstone
B=398; h=hw(B)*1.06; cy=150
tri=f"M{AX} {AY} L{AX+h*1.12:.1f} {B} H{AX-h*1.12:.1f} Z"
cap=(f'<path d="M{AX+h*1.12:.1f} {B}L{AX+h*1.12+30:.1f} {B-20}L{AX+2} {AY-2}Z" fill="#6b4512" stroke="{INK}" stroke-width="7" stroke-linejoin="round"/>'
 f'<path d="{tri}" fill="url(#dark)" stroke="{INK}" stroke-width="30" stroke-linejoin="round"/><path d="{tri}" fill="none" stroke="url(#gold)" stroke-width="20" stroke-linejoin="round"/>'
 f'<path d="M{AX+6} {AY-3}L{AX+h*1.12+8:.1f} {B-2}" stroke="#7a5118" stroke-width="4.5" stroke-linecap="round"/><path d="M{AX-h*1.12-6:.1f} {B-1}L{AX-4} {AY-4}" stroke="#fffbea" stroke-width="4.5" stroke-linecap="round" stroke-opacity=".95"/><path d="M{AX-h*1.12+4:.1f} {B+7}H{AX+h*1.12-2:.1f}" stroke="#6b4512" stroke-width="4" stroke-linecap="round"/>')
# the capstone is one cut emerald: four facets meeting in a point, each in its own light
T=[(AX,AY+22),(AX+h*1.12-17,B-10),(AX-h*1.12+17,B-10)]
def gem(px,py,tones):
    m=lambda a,b,t:(a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t)
    o=(px,py); L,Rr=m(T[0],T[2],.52),m(T[0],T[1],.52); D=m(T[2],T[1],.5)
    fs=((T[0],o,L),(L,o,T[2]),(T[2],o,D),(D,o,T[1]),(T[1],o,Rr),(Rr,o,T[0]))
    return "".join(f'<path d="{poly(f)}" fill="{jade(v)}" stroke="#d6fff1" stroke-opacity=".38" stroke-width="1.6" stroke-linejoin="round"/>' for f,v in zip(fs,tones))
# the point within a circle
ey=324; R0=43
eye=gem(AX,ey,(.50,.40,.24,.17,.15,.32))
eye+=f'<circle cx="{AX}" cy="{ey}" r="{R0}" fill="{INK}" stroke="{INK}" stroke-width="22"/><circle cx="{AX}" cy="{ey}" r="{R0}" fill="url(#dark)" stroke="url(#rim)" stroke-width="13"/><circle cx="{AX}" cy="{ey}" r="{R0}" fill="none" stroke="#fffbea" stroke-opacity=".7" stroke-width="2.4" stroke-dasharray="{R0*1.5:.0f} 999" transform="rotate(195 {AX} {ey})"/>'
eye+=f'<circle cx="{AX}" cy="{ey}" r="30" fill="url(#glory)"/><circle cx="{AX}" cy="{ey}" r="13" fill="url(#sun)" stroke="{INK}" stroke-width="2.5"/><circle cx="{AX-4}" cy="{ey-5}" r="3.6" fill="#fff"/>'
# ---------- glory
rays=""
gx,gy=AX,300
for i in range(48):
    a=2*math.pi*i/48; R=(405 if i%2==0 else 330); w=.021 if i%2==0 else .012
    P=lambda s,d:(gx+s*math.sin(a+d),gy-s*math.cos(a+d))
    rays+=poly((P(150,-w*.8),P(R,-w),P(R+16,0),P(R,w),P(150,w*.8)))
# ---------- ribbon and name
Y0,Y1=452,592
def band(d,dark=False): return f'<path d="{d}" fill="{"#03231a" if dark else "url(#enamel)"}" stroke="{INK}" stroke-width="15" stroke-linejoin="round"/><path d="{d}" fill="{"#03231a" if dark else "url(#enamel)"}" stroke="url(#goldv)" stroke-width="7" stroke-linejoin="round"/>'
tails="".join(band(d,True) for d in ("M190 488H96L128 556L96 624H232V592Z","M834 488H928L896 556L928 624H792V592Z"))
folds=f'<path d="M160 {Y1}L232 624V{Y1}Z M864 {Y1}L792 624V{Y1}Z" fill="#5b390d" stroke="{INK}" stroke-width="4" stroke-linejoin="round"/>'
main=band(f"M160 {Y0}H864V{Y1}H160Z")+f'<path d="M172 {Y0+13}H852M172 {Y1-13}H852" stroke="#e4b75f" stroke-opacity=".5" stroke-width="2"/>'
size=138; name=black.line("KRILIKD",size,C,Y0+119,6)
word=f'<path d="{name}" transform="translate(5 7)" fill="{INK}" opacity=".85"/>'+"".join(f'<path d="{name}" transform="translate({k*.8:.1f} {k})" fill="#7a5118"/>' for k in (4,3,2,1))+f'<path d="{name}" fill="url(#pearl)" stroke="url(#gold)" stroke-width="5" stroke-linejoin="round" paint-order="stroke"/>'
def pill(text,size,sp,w):
    y,hh=(618,64) if size<50 else (612,86)
    return (f'<rect x="{C-w/2:.0f}" y="{y}" width="{w}" height="{hh}" rx="{hh//2}" fill="{INK}" stroke="{INK}" stroke-width="14"/><rect x="{C-w/2:.0f}" y="{y}" width="{w}" height="{hh}" rx="{hh//2}" fill="url(#enamel)" stroke="url(#goldv)" stroke-width="5.5"/>'
            f'<path d="{bold.line(text,size,C,round(y+hh/2+size*.333),sp)}" fill="#fff6da"/>')
def key(text,dy=0):
    d=poly(((458,704+dy),(566,704+dy),(548,776+dy),(476,776+dy)))
    return f'<path d="{d}" fill="{INK}" stroke="{INK}" stroke-width="14" stroke-linejoin="round"/><path d="{d}" fill="url(#goldv)" stroke="#fff3cf" stroke-width="2" stroke-linejoin="round"/><path d="{mono.line(text,44,C,756+dy,1)}" fill="#3a2207"/>'
def seal(plate,stone): return f'''<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
{DEFS}{gd}</defs>
<rect width="1024" height="1024" fill="url(#bg)"/>
<circle cx="512" cy="512" r="490" fill="#03130e"/>
<circle cx="512" cy="512" r="424" fill="url(#field)"/>
<g clip-path="url(#inner)"><path d="{rays}" fill="url(#rayg)"/><circle cx="{gx}" cy="{gy}" r="250" fill="url(#glory)" opacity=".6"/>
<rect x="80" y="742" width="864" height="200" fill="#04251c"/><path d="{floor}" fill="#14996f" opacity=".62"/><path d="M80 742H944" stroke="#4fe9b9" stroke-opacity=".35" stroke-width="2"/><rect x="80" y="742" width="864" height="200" fill="url(#shade)"/><ellipse cx="530" cy="796" rx="360" ry="22" fill="#000" opacity=".6" filter="url(#soft)"/></g>
{bevel(493,18)}{bevel(428,14)}
{ins}
<g filter="url(#drop)">{body}</g>
<g filter="url(#drop)">{cap}</g>
<g filter="url(#drop)">{eye}</g>
<g filter="url(#drop)">{tails}{folds}</g><g filter="url(#drop)">{main}</g>{word}
<g filter="url(#drop)">{plate}</g><g filter="url(#drop)">{stone}</g>
</svg>
'''
HERE = pathlib.Path(__file__).resolve().parent
SHOT = """const { chromium } = require('playwright'); (async () => { const [src, out, size] = process.argv.slice(1);
  const b = await chromium.launch(); const p = await b.newPage({ viewport: { width: 1024, height: 1024 }, deviceScaleFactor: size / 1024 });
  await p.goto('file://' + src); await p.screenshot({ path: out }); await b.close(); })();"""
svg = seal(pill("FACTORY", 42, 15, 388), key("KF"))
(HERE / "seal.svg").write_text(svg, encoding="utf-8")
with tempfile.TemporaryDirectory() as tmp:
    bot = pathlib.Path(tmp) / "seal_bot.svg"
    bot.write_text(seal(pill("BOT", 66, 30, 330), key("AI", 14)), encoding="utf-8")
    for src, out, px in ((HERE / "seal.svg", "seal.png", 1024), (bot, "seal_bot.png", 1280)):
        subprocess.run(["node", "-e", SHOT, str(src), str(HERE / out), str(px)], check=True)
        print(out, f"{px}x{px}")
