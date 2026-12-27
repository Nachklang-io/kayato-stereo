# Makes the faces for small print. The ui of Blood sets no text below 6 points and enlarges what is smaller, so labels
# would run into each other on a small stack. In these copies the em is eight times as large: text set at eight times
# its size comes out at its true size, with its own shapes and widths. They also hold the signs of the displays, because
# the system's stand-in for a missing sign would come out eight times too large (see `fine` in front.blood).
# small.py ASSETS: app/assets, after faces.py
from fontTools.ttLib import TTFont
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.cu2quPen import Cu2QuPen
import glob,os,sys
A=sys.argv[1]
SIGNS=[0x2212,0x25a0,0x25a2,0x25b2,0x25b6,0x25c0,0x25cf,0x2665,0x2759,0x275a]
symbols=TTFont(os.path.join(A,'KayatoSymbols.ttf'))
michroma=TTFont(os.path.join(A,'Michroma.ttf'))
def copied(f,u,scale=1.0,down=0.0):
    # the sign `u` of the font `f`, in thousandths of the em
    n=f.getBestCmap()[u]; gs=f.getGlyphSet(); k=1000/f['head'].unitsPerEm*scale
    pen=DecomposingRecordingPen(gs); gs[n].draw(pen)
    return pen,(k,0,0,k,0,-down),f['hmtx'][n][0]*k
def endless():
    # two rings side by side
    pen=DecomposingRecordingPen({}); c=.5523
    def ring(x,y,rx,ry,back):
        p=[(x+rx,y),(x+rx,y+ry*c),(x+rx*c,y+ry),(x,y+ry),(x-rx*c,y+ry),(x-rx,y+ry*c),(x-rx,y),(x-rx,y-ry*c),(x-rx*c,y-ry),(x,y-ry),(x+rx*c,y-ry),(x+rx,y-ry*c),(x+rx,y)]
        if back: p=p[::-1]
        pen.moveTo(p[0]); [pen.curveTo(*p[i:i+3]) for i in(1,4,7,10)]; pen.closePath()
    for x in(230,510): ring(x,340,175,165,True); ring(x,340,110,100,False)
    return pen,(1,0,0,1,0,0),740
def add(f,u,drawn):
    pen,(a,b,c,d,dx,dy),wide=drawn; k=f['head'].unitsPerEm/1000; n='sign%04X'%u
    t=TTGlyphPen(None); pen.replay(TransformPen(Cu2QuPen(t,1.0,reverse_direction=False),(a*k,b,c,d*k,dx*k,dy*k))); g=t.glyph()
    order=f.getGlyphOrder()+[n]; f.setGlyphOrder(order); gl=f['glyf']; gl.glyphOrder=order; gl.glyphs[n]=g; g.recalcBounds(gl)
    f['hmtx'].metrics[n]=(round(wide*k),g.xMin if g.numberOfContours else 0); f['maxp'].numGlyphs=len(order)
    for t in f['cmap'].tables:
        if t.isUnicode(): t.cmap[u]=n
for p in sorted(glob.glob(os.path.join(A,'*.ttf'))):
    n=os.path.basename(p)
    if n.startswith('small-'): continue
    f=TTFont(p); have=f.getBestCmap(); f['glyf']
    if n!='KayatoSymbols.ttf':
        for u in SIGNS:
            if u not in have: add(f,u,copied(symbols,u))
        for u in(0x25b8,0x25c2):
            if u not in have: add(f,u,copied(michroma,u))
        if 0x221e not in have: add(f,0x221e,endless())
        if 0x2082 not in have: add(f,0x2082,copied(f,0x32,.6,130))
    f['head'].unitsPerEm*=8
    fam='KAYATO Small '+n[:-4]
    for r in f['name'].names:
        if r.nameID in(1,3,4,16): r.string=fam
        if r.nameID==6: r.string=fam.replace(' ','')
    f.save(os.path.join(A,'small-'+n)); print(fam,f['head'].unitsPerEm,len(f.getGlyphOrder()))
