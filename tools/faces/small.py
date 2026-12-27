# Makes the faces for small print. The ui of Blood sets no text below 6 points and enlarges what is smaller, so labels
# would run into each other on a small stack. In these copies the em is eight times as large: text set at eight times
# its size comes out at its true size, with its own shapes and widths.
# small.py ASSETS: app/assets, after faces.py
from fontTools.ttLib import TTFont
import glob,os,sys
A=sys.argv[1]
for p in sorted(glob.glob(os.path.join(A,'*.ttf'))):
    n=os.path.basename(p)
    if n.startswith('small-'): continue
    f=TTFont(p); f['head'].unitsPerEm*=8
    fam='KAYATO Small '+n[:-4]
    for r in f['name'].names:
        if r.nameID in(1,3,4,16): r.string=fam
        if r.nameID==6: r.string=fam.replace(' ','')
    f.save(os.path.join(A,'small-'+n)); print(fam,f['head'].unitsPerEm)
