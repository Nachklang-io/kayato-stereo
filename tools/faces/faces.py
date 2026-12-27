# Bakes the type styles of the fronts (weight, outline, slant, letter spacing) into font files for the app.
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.fontBuilder import FontBuilder
import pathops,math,sys
# faces.py FONTS ASSETS: the folder with the Google fonts as woff2, and app/assets
S,O=(p.rstrip('/')+'/' for p in sys.argv[1:3])
def face(src):
    f=TTFont(S+src+'-latin.woff2'); f.flavor=None
    if 'fvar' in f: f=instancer.instantiateVariableFont(f,{'wght':int(src.split('-')[1])})
    return f
def shaped(gs,n,stroke,skew,sx=1,dx=0,em=1000):
    p=pathops.Path(); gs[n].draw(TransformPen(p.getPen(glyphSet=gs),(sx,0,skew,1,dx,0)))
    p.simplify(fix_winding=True)
    if stroke:
        q=pathops.Path(p); q.stroke(stroke*em,pathops.LineCap.BUTT_CAP,pathops.LineJoin.MITER_JOIN,4); q.convertConicsToQuads()
        r=pathops.Path(); pathops.union([c for c in (p,q)] and [p],r.getPen()) if 0 else None
        p=pathops.op(p,q,pathops.PathOp.UNION)
    p.convertConicsToQuads()
    t=TTGlyphPen(None); p.draw(Cu2QuPen(t,em/1000,reverse_direction=False)); g=t.glyph(); return g
def extra(f,em):
    # signs that the face lacks and the fronts take from another one
    def tri(pts,dy=0):
        t=TTGlyphPen(None); t.moveTo(pts[0]); [t.lineTo(q) for q in pts[1:]]; t.closePath(); return t.glyph()
    k=em/1000; c=[(round((300+230*math.cos(a*math.pi/12))*k),round((330-230*math.sin(a*math.pi/12))*k)) for a in range(24)]
    P=lambda l:[(round(x*k),round(y*k)) for x,y in l]
    return {0x25b2:(960,tri(P([(210,40),(480,630),(750,40)]))),0x25cf:(600,tri(c)),0x25c2:(560,tri(P([(480,60),(80,330),(480,600)]))),0x25b8:(560,tri(P([(80,60),(80,600),(480,330)]))),
      0x2665:(860,tri(P([(430,0),(60,360),(80,560),(210,650),(350,610),(430,510),(510,610),(650,650),(780,560),(800,360)])))}
def make(src,out,fam,stroke=0,skew=0,ls=0,sx=1,more=False):
    f=face(src); em=f['head'].unitsPerEm; gs=f.getGlyphSet(); hm=f['hmtx']; new={}
    for n in f.getGlyphOrder(): new[n]=shaped(gs,n,stroke,skew,sx,0,em) if n!='.notdef' else TTGlyphPen(None).glyph()
    adv={n:round(hm[n][0]*sx+ls*em*sx) for n in new}
    if more:
        cm=f.getBestCmap()
        for u,(w,g) in extra(f,em).items():
            n='x%04X'%u; f.setGlyphOrder(f.getGlyphOrder()+[n]) ; new[n]=g; adv[n]=round((w/1000+ls)*em)
            for t in f['cmap'].tables:
                if t.isUnicode(): t.cmap[u]=n
    gl=f['glyf']; gl.glyphOrder=f.getGlyphOrder()
    for n,g in new.items():
        g.recalcBounds(gl); gl.glyphs[n]=g; hm.metrics[n]=(adv[n],g.xMin if g.numberOfContours else 0)
    for t in ('fpgm','prep','cvt ','gasp','hdmx','VDMX','LTSH','DSIG','gvar','fvar','avar','STAT','HVAR','MVAR'):
        if t in f: del f[t]
    f['maxp'].numGlyphs=len(f.getGlyphOrder())
    for r in f['name'].names:
        if r.nameID in(1,4,16): r.string=fam
        if r.nameID==6: r.string=fam.replace(' ','')
    f.save(O+out+'.ttf'); print(out,len(new))
B=.0417
make('Michroma-400','Michroma','KAYATO Print',.025,0,.03,1,True)
make('Michroma-400','MichromaSlant','KAYATO Print Slant',.025+B,.25,.03)
make('Michroma-400','MichromaBold','KAYATO Print Bold',.025+B,0,.03)
make('Michroma-400','MichromaItalic','KAYATO Print Italic',.025,.25,.03)
make('Michroma-400','MichromaWide','KAYATO Print Wide',.025,0,.2,1.08)
make('Michroma-400','MichromaHead','KAYATO Print Head',.025+B,0,.2)
make('ArchivoNarrow-600','KeyFace','KAYATO Keys',0,0,.06)
make('ArchivoNarrow-400','LampThin','KAYATO Lamp Thin',0,0,.08)
make('ArchivoNarrow-700','LampBold','KAYATO Lamp Bold')
make('RussoOne-400','RussoOne','KAYATO Plate',.019,0,.02)
make('Marcellus-400','Marcellus','KAYATO Model',0,0,.02)
# ---- the symbols of the keys, all around the middle line y = 350
def poly(*cs):
    def d(p):
        for c in cs: p.moveTo(c[0]); [p.lineTo(q) for q in c[1:]]; p.closePath()
    return d
def circ(cx,cy,r): return [(round(cx+r*math.cos(-a*math.pi/24)),round(cy+r*math.sin(-a*math.pi/24))) for a in range(48)]
rect=lambda x,y,w,h:[(x,y),(x,y+h),(x+w,y+h),(x+w,y)]
def rr(x,y,w,h,r):
    o=[]
    for cx,cy,a0 in ((x+r,y+r,270),(x+r,y+h-r,180),(x+w-r,y+h-r,90),(x+w-r,y+r,0)):
        for i in range(7):
            a=math.radians(a0-i*15); o.append((round(cx+r*math.cos(a)),round(cy+r*math.sin(a))))
    return o
def glyphs(font,text,stroke,skew):
    f=face(font); em=f['head'].unitsPerEm; gs=f.getGlyphSet(); cm=f.getBestCmap(); x=0; ps=pathops.Path()
    for ch in text:
        n=cm[ord(ch)]; g=pathops.Path(); gs[n].draw(TransformPen(g.getPen(glyphSet=gs),(1000/em,0,skew*1000/em,1000/em,x,0))); g.simplify(fix_winding=True)
        if stroke: q=pathops.Path(g); q.stroke(stroke*1000,pathops.LineCap.BUTT_CAP,pathops.LineJoin.MITER_JOIN,4); q.convertConicsToQuads(); g=pathops.op(g,q,pathops.PathOp.UNION)
        ps=pathops.op(ps,g,pathops.PathOp.UNION); x+=gs[n].width*1000/em+40
    ps.convertConicsToQuads(); t=TTGlyphPen(None); ps.draw(Cu2QuPen(t,1)); return round(x),t.glyph()
G={0x25b6:(917,poly([(75,-85),(75,785),(845,350)])),0x25c0:(917,poly([(842,-85),(72,350),(842,785)])),
0x2759:(400,poly(rect(135,-60,135,820))),0x275a:(470,poly(rect(110,-20,250,740))),
0x25b2:(1000,poly([(60,-50),(500,750),(940,-50)])),0x25a0:(1000,poly(rr(62,-88,875,875,120))),0x25cf:(1000,poly(circ(500,350,389))),
0x25a2:(1000,poly(rr(56,-94,888,888,220),rr(222,72,556,556,55)[::-1])),
0x20:(300,None),0x2212:(700,poly(rect(80,295,540,110))),0x2b:(700,poly([(80,295),(80,405),(295,405),(295,620),(405,620),(405,405),(620,405),(620,295),(405,295),(405,80),(295,80),(295,295)])),
0x2665:(860,poly([(430,20),(60,400),(90,600),(230,690),(370,640),(430,540),(490,640),(630,690),(770,600),(800,400)])),
0xe001:glyphs('Marcellus-400','SR',.085,0),0xe002:glyphs('ArchivoNarrow-700','R·D·S',0,.25)}
fb=FontBuilder(1000,isTTF=True); names=['.notdef']+['u%04X'%c for c in G]; fb.setupGlyphOrder(names); fb.setupCharacterMap({c:'u%04X'%c for c in G})
gl={'.notdef':TTGlyphPen(None).glyph()};mt={'.notdef':500}
for c,(w,d) in G.items():
    n='u%04X'%c; mt[n]=w
    if callable(d) or d is None: p=TTGlyphPen(None); d and d(p); gl[n]=p.glyph()
    else: gl[n]=d
fb.setupGlyf(gl); fb.setupHorizontalMetrics({n:(w,gl[n].xMin if gl[n].numberOfContours else 0) for n,w in mt.items()}); fb.setupHorizontalHeader(ascent=850,descent=-150); fb.setupNameTable({'familyName':'KAYATO Symbols','styleName':'Regular','fullName':'KAYATO Symbols','psName':'KAYATOSymbols'}); fb.setupOS2(sTypoAscender=850,sTypoDescender=-150,usWinAscent=850,usWinDescent=150); fb.setupPost(); fb.save(O+'KayatoSymbols.ttf')
def w(f,t,s):
    f=TTFont(O+f+'.ttf');c=f.getBestCmap();return round(sum(f['hmtx'][c[ord(x)]][0] for x in t)/f['head'].unitsPerEm*s,1)
for a in [('Michroma','STEREO CASSETTE DECK',6,112.6),('Michroma','● 1~12   ●● 13~24   ●●● 25~36',6,117.7),('Michroma','▲OFF ▲ON',6,44.5),('KeyFace','RESET',7.5,22.8),('LampThin','COUNTER',8,36.9),('LampBold','RANDOM',8,29.5),('RussoOne','DOLBY B·C NR HX PRO',7.9,91.9),('MichromaSlant','DOUBLE SPECTRUM ANALYZER',7,163.6),('MichromaItalic','DOLBY HX PRO',8,89),('MichromaHead','3-HEAD SYSTEM',11,162.4),('MichromaWide','DIGITAL DIRECT DECODER',6.6,160.8),('MichromaBold','CD-DECK SYNCHRO',6,88.6),('Marcellus','GR-777',19,63.3)]: print(a,w(*a[:3]))
