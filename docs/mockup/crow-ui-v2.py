"""Render crow-ui-v2.png with Python 3 and Pillow; no external assets required.
All phone coordinates are iOS points (390 × 844); drawn at 3× then downsampled.
"""
from pathlib import Path
from math import cos, sin, pi
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFont

OUT = Path(__file__).resolve().parent
S = 3
BG, PANEL, CARD = '#1b2838', '#16202d', '#16202d'
HEADER, HAIRLINE = '#171a21', '#2a3f55'
DOWNLOAD_Y, DOWNLOAD_H, TRACK_H = 704, 56, 3
TEXT, DIM, BLUE = '#c7d5e0', '#8f98a0', '#1a9fff'
WHITE = '#eef5fa'
FONT = Path('/usr/share/fonts/noto')

def rgb(c):
    return tuple(bytes.fromhex(c.lstrip('#')))

def gradient(w, h, top, bottom):
    a, b = rgb(top), rgb(bottom)
    im = Image.new('RGB', (round(w*S), round(h*S)))
    d = ImageDraw.Draw(im)
    for y in range(im.height):
        f = y/max(1, im.height-1)
        d.line((0,y,im.width,y), fill=tuple(round(a[i]*(1-f)+b[i]*f) for i in range(3)))
    return im.convert('RGBA')

@lru_cache(None)
def font(size, weight='Regular'):
    # This Linux font set has Medium and Bold; add a 1px stroke for weight 600.
    if weight == 'SemiBold': weight = 'Medium'
    return ImageFont.truetype(str(FONT/f'NotoSans-{weight}.ttf'), round(size*S))

class UI:
    def __init__(self, im):
        self.im=im
        self.d=ImageDraw.Draw(im)
        self.text_boxes=[]
    def rr(self, box, r=4, fill=CARD, outline=None, width=1):
        self.d.rounded_rectangle(tuple(round(v*S) for v in box), round(r*S), fill=fill, outline=outline, width=round(width*S))
    def line(self, points, color=TEXT, width=1.5):
        self.d.line([(round(x*S),round(y*S)) for x,y in points], fill=color, width=round(width*S), joint='curve')
    def ellipse(self, box, fill=None, outline=None, width=1.5):
        self.d.ellipse(tuple(round(v*S) for v in box), fill=fill, outline=outline, width=round(width*S))
    def poly(self, pts, fill):
        self.d.polygon([(round(x*S),round(y*S)) for x,y in pts], fill=fill)
    def text(self, x, y, value, size=14, color=TEXT, weight='Regular', anchor='lt', maxw=None):
        f=font(size,weight)
        if maxw is not None:
            assert self.d.textlength(value, font=f) <= maxw*S, (value,maxw)
        stroke = 1 if weight == 'SemiBold' else 0
        pos=(round(x*S),round(y*S))
        box=self.d.textbbox(pos,value,font=f,anchor=anchor,stroke_width=stroke)
        assert 0 <= box[0] < box[2] <= self.im.width, (value,box)
        assert 0 <= box[1] < box[3] <= self.im.height, (value,box)
        for other,previous in self.text_boxes:
            assert box[2] <= previous[0] or box[0] >= previous[2] or box[3] <= previous[1] or box[1] >= previous[3], (value,other)
        self.text_boxes.append((value,box))
        self.d.text(pos,value,font=f,fill=color,anchor=anchor,stroke_width=stroke,stroke_fill=color)
    def paste(self, im,x,y,r=0):
        if r:
            mask=Image.new('L',im.size)
            ImageDraw.Draw(mask).rounded_rectangle((0,0,im.width-1,im.height-1),r*S,fill=255)
            self.im.paste(im,(round(x*S),round(y*S)),mask)
        else:
            self.im.alpha_composite(im,(round(x*S),round(y*S)))
        self.d=ImageDraw.Draw(self.im)
    def icon(self, name,x,y,size=22,color=TEXT):
        k=size/24
        def p(a,b):return x+a*k,y+b*k
        def line(pts):self.line([p(*v) for v in pts],color,1.6*k)
        def ell(box,fill=None):self.ellipse((*p(*box[:2]),*p(*box[2:])),fill,color,1.6*k)
        if name=='library':
            for a,h in [(3,16),(9,16),(16,14)]:
                self.rr((*p(a,4),*p(a+4,4+h)),1*k,None,color,1.5*k)
        elif name=='sources':
            for yy in [4,12,20]:
                ell((2,yy-1,4,yy+1),color);line([(8,yy),(21,yy)])
        elif name=='apps':
            for xx in [3,14]:
                for yy in [3,14]:self.rr((*p(xx,yy),*p(xx+7,yy+7)),2*k,None,color,1.5*k)
        elif name=='tweaks':
            for xx,yy in [(5,8),(12,16),(19,6)]:
                line([(xx,3),(xx,21)]);self.rr((*p(xx-2,yy-2),*p(xx+2,yy+2)),1*k,PANEL,color,1.5*k)
        elif name=='settings':
            pts=[]
            for j in range(48):
                a=j*pi/24;r=10 if j%6 in [0,1,4,5] else 8
                pts.append(p(12+cos(a)*r,12+sin(a)*r))
            self.line(pts+[pts[0]],color,1.5*k);ell((8,8,16,16))
        elif name=='play':self.poly([p(7,4),p(20,12),p(7,20)],color)
        elif name=='refresh':
            self.d.arc(tuple(round(z*S) for z in (*p(4,4),*p(20,20))),35,310,fill=color,width=round(1.7*k*S))
            line([(17,2),(21,5),(17,8)])
        elif name=='back':line([(15,4),(7,12),(15,20)])
        elif name=='chevron':line([(9,6),(15,12),(9,18)])
        elif name=='check':line([(5,12),(10,17),(20,6)])
        elif name=='download':line([(12,3),(12,16),(7,11)]);line([(12,16),(17,11)]);line([(4,17),(4,21),(20,21),(20,17)])
        elif name=='link':
            self.rr((*p(3,9),*p(15,18)),4*k,None,color,1.5*k)
            self.rr((*p(9,4),*p(21,13)),4*k,None,color,1.5*k)

def landscape(w,h,variant=0):
    im=gradient(w,h,'#5889a4' if not variant else '#597882','#172d43')
    u=UI(im)
    # Original voxel landscape: stepped ridges, isometric grass islands and block trees.
    u.ellipse((w*.72,h*.13,w*.72+26,h*.13+26),'#d7e9cc')
    for x,y,ww in [(22,35,53),(125,53,75),(w-70,70,52)]:
        u.rr((x,y,x+ww,y+7),1,'#a6c1cb')
    u.poly([(0,h*.56),(w*.12,h*.56),(w*.12,h*.42),(w*.24,h*.42),(w*.24,h*.50),(w*.4,h*.5),(w*.4,h*.35),(w*.53,h*.35),(w*.53,h*.54),(w*.7,h*.54),(w*.7,h*.43),(w*.85,h*.43),(w*.85,h*.61),(w,h*.61),(w,h),(0,h)],'#31586b')
    def block(x,y,bw,bh,dep,top='#6d9c68'):
        u.poly([(x,y),(x+bw,y-dep),(x+bw+dep,y),(x+dep,y+dep)],top)
        u.poly([(x,y),(x+dep,y+dep),(x+dep,y+dep+bh),(x,y+bh)],'#365e4a')
        u.poly([(x+dep,y+dep),(x+bw+dep,y),(x+bw+dep,y+bh),(x+dep,y+dep+bh)],'#254b44')
        for xx in range(int(x+dep+8),int(x+bw+dep),16):
            u.line([(xx,y+dep+12),(xx,y+dep+bh-2)],'#2c5548',1)
    block(-30,h*.76,w*.55,80,35)
    block(w*.52,h*.68,w*.45,105,38,'#83ae73')
    block(w*.13,h*.66,w*.28,70,22,'#81a76a')
    for x,y in [(w*.25,h*.53),(w*.7,h*.5),(w*.86,h*.51)]:
        u.rr((x+10,y+14,x+17,y+45),0,'#564e3c')
        block(x-9,y+7,31,20,12,'#75a879')
        block(x-5,y-8,24,16,9,'#8bb985')
    return im

def appicon(kind,size=64):
    if kind=='minecraft':
        im=landscape(size,size)
    elif kind=='tracker':
        im=gradient(size,size,'#5264d4','#25366e');u=UI(im)
        u.rr((15,14,size-15,size-14),9,'#bac8ff')
        u.line([(23,34),(29,40),(42,25)],'#34478e',4)
        u.rr((22,47,42,50),1,'#5368b1')
    else:
        im=gradient(size,size,'#e8a874','#784b89');u=UI(im)
        u.ellipse((8,19,size-8,size-8),'#e9a2be');u.ellipse((19,33,23,39),'#3b3659');u.ellipse((40,33,44,39),'#3b3659')
        u.d.arc((26*S,36*S,38*S,46*S),0,180,fill='#844e79',width=2*S)
        u.ellipse((15,24,25,28),'#ffd8d9')
    return im

def status(u):
    u.text(31,19,'9:41',15,WHITE,'Bold')
    for i,h in enumerate([4,7,10,13]):u.rr((292+i*4,32-h,294+i*4,32),.6,WHITE)
    for r in [9,6,3]:
        u.d.arc(((318-r)*S,(31-r)*S,(318+r)*S,(31+r)*S),210,330,fill=WHITE,width=2*S)
    u.ellipse((317,30,319,32),WHITE)
    u.rr((334,20,358,32),3,None,DIM,1)
    u.rr((336,22,354,30),1,WHITE)
    u.rr((359,24,361,28),1,DIM)

def tabs(u):
    u.rr((0,760,390,844),0,HEADER)
    u.line([(0,760),(390,760)],HAIRLINE,1)
    for i,(name,ico) in enumerate([('Library','library'),('Sources','sources'),('Apps','apps'),('Tweaks','tweaks'),('Settings','settings')]):
        x=39+i*78;c=BLUE if i==0 else DIM
        u.icon(ico,x-11,774,22,c)
        u.text(x,803,name,9.5,c,'Medium',anchor='mt')
    u.rr((130,831,260,835),2,TEXT)

def phone():
    u=UI(Image.new('RGBA',(390*S,844*S),BG))
    u.rr((0,0,390,140),0,HEADER)
    status(u)
    return u

def section(u,y,label):
    x=16
    for char in label:
        if char != ' ':
            offset=(font(11,'Medium').getbbox('-')[1]-font(11,'Medium').getbbox('H')[1])/S if char=='-' else 0
            u.text(x,y+offset,char,11,DIM,'Medium')
        x+=u.d.textlength(char,font=font(11,'Medium'))/S+1.05

def hairline(u,y):u.line([(16,y),(374,y)],HAIRLINE,1)

def icon_at(u,kind,x,y,size):
    art=appicon(kind,64).resize((round(size*S),round(size*S)),Image.Resampling.LANCZOS)
    u.paste(art,x,y,size*.22)

def flat_button(u,x,y,w,h,label,play=False):
    if play:
        im=gradient(h,w,'#75b022','#588a1b').transpose(Image.Transpose.ROTATE_90)
        u.paste(im,x,y,3)
    else:u.rr((x,y,x+w,y+h),3,'#293b4c')
    u.text(x+w/2,y+(h-13)/2-1,label,13,'#f0f5e8' if play else TEXT,'SemiBold',anchor='mt',maxw=w-16)

def download_bar(u):
    y=DOWNLOAD_Y
    u.rr((0,y,390,y+DOWNLOAD_H),0,PANEL)
    u.line([(0,y),(390,y)],HAIRLINE,1)
    u.rr((0,y,390,y+TRACK_H),0,'#0e1722')
    u.rr((0,y,390*.63,y+TRACK_H),0,BLUE)
    icon_at(u,'minecraft',12,y+12,36)
    u.text(60,y+12,'Minecraft Horizon',13,TEXT,'SemiBold',maxw=234)
    u.icon('chevron',191,y+12,14,DIM)
    u.text(337,y+12,'63%',13,TEXT,'Medium',anchor='rt')
    u.rr((354,y+11,357,y+25),0,TEXT)
    u.rr((362,y+11,365,y+25),0,TEXT)
    u.text(60,y+33,'Downloading - 21.4 MB of 34.2 MB - 12.3 MB/s',11,DIM,maxw=314)

def library():
    u=phone()
    u.text(16,69,'Library',28,TEXT,'SemiBold')
    u.text(16,112,'3 apps in your library',13,DIM)
    u.icon('sources',350,76,24,DIM)
    def row(y,kind,title,detail,state):
        icon_at(u,kind,16,y+6,60)
        u.text(88,y+15,title,15,TEXT,'SemiBold',maxw=218)
        u.text(88,y+41,detail,12,DIM,maxw=286)
        if state=='PLAY':flat_button(u,318,y+10,56,28,'PLAY',True)
        else:u.text(374,y+18,state,10,BLUE if state=='UPDATING' else DIM,'Medium',anchor='rt',maxw=68)
        hairline(u,y+72)
    section(u,158,'UPDATES - 1')
    row(180,'minecraft','Minecraft Horizon','0.2.0.91 to 0.2.0.95 - 34.2 MB','UPDATING')
    section(u,278,'INSTALLED - 1')
    row(300,'tracker','Sample Tracker','1.4.2 - 18.6 MB - Played today','PLAY')
    section(u,398,'AVAILABLE - 1')
    row(420,'slime','Slime Rancher 2','Not installed - 1.2 GB','VIEW')
    download_bar(u);tabs(u)
    return u.im

def apppage():
    u=phone()
    u.icon('back',12,62,22,BLUE)
    u.text(38,65,'Library',13,BLUE,'Medium')
    u.text(374,65,'APP DETAILS',11,DIM,'Medium',anchor='rt')
    u.paste(landscape(390,148),0,100)
    fade=Image.new('RGBA',(390*S,24*S));fd=ImageDraw.Draw(fade)
    for y in range(24*S):fd.line((0,y,390*S,y),fill=(*rgb(BG),round(110*y/(24*S-1))))
    u.paste(fade,0,224)
    u.text(16,264,'Minecraft Horizon',24,TEXT,'Bold',maxw=358)
    u.text(16,299,'Worrcc',13,BLUE,'Medium')
    u.rr((16,324,326,364),3,'#293544')
    u.text(171,337,'Updating... 63%',13,DIM,'Medium',anchor='mt',maxw=278)
    u.rr((334,324,374,364),3,PANEL,HAIRLINE,1)
    u.icon('settings',344,334,20,DIM)
    for y,label,value in [(388,'Version','0.2.0.95'),(416,'Installed','0.2.0.91'),(444,'Size','34.2 MB')]:
        u.text(16,y,label,13,DIM)
        u.text(374,y,value,13,TEXT,'Medium',anchor='rt')
        hairline(u,y+21)
    u.text(16,484,'Explore endless landscapes, build your next',13,TEXT,maxw=358)
    u.text(16,504,'big idea, and make every block your own.',13,TEXT,maxw=358)
    section(u,540,"WHAT'S NEW")
    u.text(374,540,'0.2.0.95',11,DIM,anchor='rt')
    u.text(16,563,'Faster world loading and smoother rendering.',13,TEXT,maxw=358)
    u.text(16,583,'Performance improvements and bug fixes.',13,DIM,maxw=358)
    section(u,610,'SCREENSHOTS')
    for x,v in [(16,0),(199,1)]:
        art=landscape(350,120,v).resize((175*S,60*S),Image.Resampling.LANCZOS)
        u.paste(art,x,630,4)
    download_bar(u);tabs(u)
    return u.im

def downloads():
    u=phone()
    u.text(16,69,'Downloads',28,TEXT,'SemiBold')
    u.text(16,112,'1 active - 12.3 MB/s',13,DIM)
    section(u,158,'DOWNLOADING')
    icon_at(u,'minecraft',16,184,60)
    u.text(88,190,'Minecraft Horizon',15,TEXT,'SemiBold',maxw=286)
    u.text(88,216,'Updating to 0.2.0.95',13,DIM)
    u.text(16,260,'Downloading',13,TEXT)
    u.text(374,260,'63%',13,TEXT,'SemiBold',anchor='rt')
    u.rr((16,284,374,290),0,'#0e1722')
    u.rr((16,284,16+358*.63,290),0,BLUE)
    u.text(16,308,'12.3 MB/s',20,TEXT,'Medium')
    u.text(374,312,'21.4 / 34.2 MB',15,TEXT,'Medium',anchor='rt')
    u.text(16,338,'NETWORK',10,DIM,'Medium')
    u.text(374,338,'ABOUT 1 SEC REMAINING',10,DIM,'Medium',anchor='rt')
    flat_button(u,16,372,96,32,'Pause')
    u.rr((120,372,216,404),3,PANEL,HAIRLINE,1)
    u.text(168,381,'Cancel',13,TEXT,'Medium',anchor='mt')
    hairline(u,424)
    section(u,450,'RECENTLY COMPLETED')
    for y,kind,title,detail in [(476,'tracker','Sample Tracker','1.4.2 - 18.6 MB - Today, 09:32'),(556,'minecraft','Minecraft Horizon','0.2.0.91 - 32.8 MB - Yesterday')]:
        icon_at(u,kind,16,y+6,60)
        u.text(88,y+15,title,15,TEXT,'SemiBold',maxw=242)
        u.text(88,y+42,detail,12,DIM,maxw=250)
        u.icon('check',350,y+23,20,DIM)
        hairline(u,y+72)
    tabs(u)
    return u.im

def main():
    canvas=Image.new('RGBA',(2400*S,1700*S),'#e3e8ec');u=UI(canvas)
    u.text(148,49,'CROW',40,'#192c3d','Bold')
    u.text(149,107,'Your apps. One place.',21,'#526474')
    u.text(2246,60,'LIBRARY / APP DETAIL / DOWNLOADS',13,'#526474','Medium',anchor='rt')
    u.text(2246,91,'iOS launcher  /  Interface study 02',14,'#667887',anchor='rt')
    phones=[library(),apppage(),downloads()]
    for idx,(x,screen) in enumerate(zip([154,890,1626],phones)):
        y=242;w=620;h=round(844*w/390)
        u.text(x+4,204,['01   LIBRARY','02   APP DETAIL','03   DOWNLOADS'][idx],13,'#607180','Medium')
        u.rr((x-10,y-10,x+w+10,y+h+10),42,'#171d25','#64717c',1)
        u.rr((x-6,y-6,x+w+6,y+h+6),38,'#080c11')
        scaled=screen.resize((w*S,h*S),Image.Resampling.LANCZOS)
        u.paste(scaled,x,y,35)
        for by,bh in [(130,35),(195,63),(273,63)]:
            u.rr((x-13,y+by,x-10,y+by+bh),1,'#58616a')
        u.rr((x+w+10,y+217,x+w+13,y+316),1,'#58616a')
    result=canvas.convert('RGB').resize((2400,1700),Image.Resampling.LANCZOS)
    result.save(OUT/'crow-ui-v2.png',optimize=True)
    assert result.size==(2400,1700)
    assert DOWNLOAD_Y+DOWNLOAD_H==760 and TRACK_H==3
    for screen in phones:
        assert screen.size==(390*S,844*S)
        assert screen.getpixel((5*S,770*S))[:3]==rgb(HEADER)
    footer=(0,DOWNLOAD_Y*S,390*S,760*S)
    assert phones[0].crop(footer).tobytes()==phones[1].crop(footer).tobytes()
    for screen in phones[:2]:
        assert screen.getpixel((100*S,705*S))[:3]==rgb(BLUE)
        assert screen.getpixel((300*S,705*S))[:3]==rgb('#0e1722')
    for y in [252,372,492]:
        assert phones[0].getpixel((100*S,y*S))[:3]==rgb(HAIRLINE)
    assert phones[1].getpixel((16*S,698*S))[:3]==rgb(BG)
    print(f'{OUT / "crow-ui-v2.png"}: {result.width} × {result.height}; text bounds and overlaps checked')

if __name__=='__main__':main()
