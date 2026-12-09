from PIL import Image, ImageDraw,ImageFont
import numpy as np, sys
from pathlib import Path
p=Path(sys.argv[1]); W,H=3000,2000
yy,xx=np.mgrid[0:H,0:W]; rng=np.random.default_rng(2409); noise=rng.normal(0,7,(H,W))
base=(np.sin(xx/172)*26+np.sin(yy/137)*14+np.sin(xx/55+yy/98)*8+noise)
rgb=np.stack([120+base+xx/W*63,95+base+yy/H*55,115+base*.6+np.sin(xx/245)*55],axis=-1).clip(0,255).astype('uint8')
im=Image.fromarray(rgb);im.save(p/'field.jpg',quality=96); im.save(p/'field.png',compress_level=2)
# Typical graphic with translucent artwork / text layout, plus flat regions.
im=Image.new('RGBA',(2200,1400),(0,0,0,0)); dr=ImageDraw.Draw(im)
for i in range(35):
 x=(i%7)*310+22;y=(i//7)*275+20
 dr.rounded_rectangle((x,y,x+273,y+225),45,fill=(40+(i*17)%210,50+(i*31)%202,77+(i*19)%175,220 if i%2 else 255))
 dr.ellipse((x+24,y+35,x+95,y+106),fill=(255,240,198,255))
 dr.rounded_rectangle((x+25,y+150,x+210,y+167),7,fill=(240,246,218,255))
im.save(p/'graphic.png',compress_level=1)
