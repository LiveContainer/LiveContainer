"""Reproduce crow-ui.png with Python 3 and Pillow; no external assets required.
All phone coordinates are iOS points (390 × 844); drawn at 3× then downsampled.
"""
from pathlib import Path
from math import cos, sin, pi
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFont, ImageFilter

OUT = Path(__file__).resolve().parent
S = 3
BG, PANEL, CARD = '#101822', '#16202d', '#1e2c3d'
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
    return ImageFont.truetype(str(FONT/f'NotoSans-{weight}.ttf'), round(size*S))

class UI:
    def __init__(self, im):
        self.im=im
        self.d=ImageDraw.Draw(im)
    def rr(self, box, r=16, fill=CARD, outline=None, width=1):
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
        self.d.text((round(x*S),round(y*S)),value,font=f,fill=color,anchor=anchor)
    def paste(self, im,x,y,r=0):
        if r:
            mask=Image.new('L',im.size)
            ImageDraw.Draw(mask).rounded_rectangle((0,0,im.width-1,im.height-1),r*S,fill=255)
            self.im.paste(im,(round(x*S),round(y*S)),mask)
        else:
            self.im.alpha_composite(im,(round(x*S),round(y*S)))
        self.d=ImageDraw.Draw(self.im)
    def card(self,y,h):
        self.rr((16,y+3,374,y+h+3),18,'#0e1722')
        self.rr((16,y,374,y+h),18,CARD,'#2a3a4c',.6)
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
    u.rr((137,10,253,43),17,'#070b10')
    u.ellipse((232,21,241,30),'#111c28')
    for i,h in enumerate([4,7,10,13]):u.rr((292+i*4,32-h,294+i*4,32),.6,WHITE)
    for r,a in [(9,210),(6,210),(3,210)]:
        u.d.arc(((318-r)*S,(31-r)*S,(318+r)*S,(31+r)*S),a,330,fill=WHITE,width=2*S)
    u.ellipse((317,30,319,32),WHITE)
    u.rr((334,20,358,32),3,None,'#9faab5',1);u.rr((336,22,354,30),1,WHITE);u.rr((359,24,361,28),1,'#9faab5')

def tabs(u):
    u.rr((0,760,390,844),0,'#121c28')
    u.line([(0,760),(390,760)],'#304052',.6)
    for i,(name,ico) in enumerate([('Library','library'),('Sources','sources'),('Apps','apps'),('Tweaks','tweaks'),('Settings','settings')]):
        x=39+i*78;c=BLUE if i==0 else DIM
        if i==0:u.rr((x-24,767,x+24,800),12,'#192e42')
        u.icon(ico,x-11,773,22,c)
        u.text(x,803,name,9.5,c,'Medium',anchor='mt')
    u.rr((130,831,260,836),3,'#e2e9ef')

def phone():return UI(gradient(390,844,'#1b2838',BG))
def pill(u,x,y,text,color,fill):
    width=u.d.textlength(text,font=font(10,'Medium'))/S+16
    u.rr((x,y,x+width,y+21),10,fill);u.text(x+8,y+4,text,10,color,'Medium')
def button(u,x,y,w,label,top=BLUE,bottom='#0879c8',ico=None):
    im=gradient(w,42,top,bottom);u.paste(im,x,y,21)
    if ico:
        u.icon(ico,x+21,y+12,18,WHITE);u.text(x+w/2+9,y+11,label,14,WHITE,'Bold',anchor='mt')
    else:u.text(x+w/2,y+11,label,13,WHITE,'Bold',anchor='mt')

def library():
    u=phone();status(u)
    u.text(16,73,'Library',32,WHITE,'Bold')
    u.rr((334,70,374,110),20,'#243347');u.icon('settings',344,80,20)
    u.text(16,119,'Your apps. Ready when you are.',13,DIM)
    def section(y,title,count):
        u.text(16,y,f'{title} ({count})',18,WHITE,'Bold')
    section(164,'Updates',1);u.card(198,160)
    u.paste(appicon('minecraft'),30,212,15)
    u.text(106,214,'Minecraft Horizon',16,WHITE,'Bold',maxw=252)
    u.text(106,239,'Build beyond the horizon.',11.5,DIM,maxw=252)
    pill(u,106,260,'Update available','#73c3ff','#173e5e')
    u.text(30,304,'v0.2.0.91',11.5,DIM)
    u.line([(90,311),(101,311)],DIM,1)
    u.line([(97,307),(101,311),(97,315)],DIM,1)
    u.text(109,304,'0.2.0.95',11.5,DIM)
    button(u,270,298,90,'Update')
    section(388,'Installed',1);u.card(422,146)
    u.paste(appicon('tracker'),30,436,15)
    u.text(106,439,'Sample Tracker',16,WHITE,'Bold')
    u.text(106,464,'Small habits. Steady progress.',11.5,DIM,maxw=252)
    pill(u,106,485,'Installed','#a6d577','#2c432d')
    u.text(30,531,'v1.4.2',11.5,DIM)
    button(u,270,508,90,'Play','#75b022','#588a1b')
    section(598,'Available',1);u.card(632,110)
    u.paste(appicon('slime'),30,646,15)
    u.text(106,647,'Slime Rancher 2',16,WHITE,'Bold')
    u.text(106,672,'A new world of wiggly wonder.',11.5,DIM,maxw=252)
    pill(u,106,697,'Not installed','#b0bac4','#344052')
    u.rr((278,697,360,727),15,'#294862');u.text(319,703,'Install',12,'#83ceff','Bold',anchor='mt')
    tabs(u);return u.im

def apppage():
    u=phone();u.paste(landscape(390,235),0,0)
    fade=Image.new('RGBA',(390*S,130*S));fd=ImageDraw.Draw(fade)
    for y in range(130*S):fd.line((0,y,390*S,y),fill=(*rgb('#1b2838'),round(255*(y/(130*S-1))**1.1)))
    u.paste(fade,0,110);status(u)
    u.rr((16,62,52,98),18,'#1d3344');u.icon('back',23,69,22,WHITE)
    u.rr((338,62,374,98),18,'#1d3344');u.text(356,65,'···',22,WHITE,'Bold',anchor='mt')
    u.rr((14,175,100,261),21,'#23384a');u.paste(appicon('minecraft',80),17,178,19)
    u.text(112,210,'Minecraft Horizon',21,WHITE,'Bold',maxw=262)
    u.text(112,240,'Worrcc',13,DIM)
    button(u,16,282,175,'Update',ico='refresh')
    button(u,199,282,175,'Play','#75b022','#588a1b','play')
    u.card(344,112)
    for y,label,value in [(360,'Version','0.2.0.95'),(395,'Installed','0.2.0.91'),(430,'Size','34.2 MB')]:
        u.text(30,y,label,12,DIM);u.text(360,y,value,12,TEXT,'Medium',anchor='rt')
        if y<430:u.line([(30,y+23),(360,y+23)],'#344152',.5)
    u.text(16,477,'A world without limits.',18,WHITE,'Bold')
    for y,line in [(506,'Explore endless landscapes, build your next'),(525,'big idea, and make every block your own.'),(544,'Your familiar adventure, wherever you go.')]:u.text(16,y,line,12.5,TEXT,maxw=358)
    u.card(570,80)
    u.text(30,583,"What's new",15,WHITE,'Bold');u.text(360,586,'0.2.0.95',10,DIM,anchor='rt')
    u.text(30,608,'Smoother worlds. Faster starts.',12,TEXT)
    u.text(30,627,'Performance improvements and bug fixes.',11,DIM)
    u.text(16,665,'Screenshots',16,WHITE,'Bold')
    for x,v in [(16,0),(184,1),(352,0)]:
        u.paste(landscape(156,80,v),x,693,12)
    tabs(u);return u.im

def settings():
    u=phone();status(u)
    u.text(16,73,'Settings',32,WHITE,'Bold');u.text(16,119,'Make Crow your own.',13,DIM)
    u.text(16,170,'APP SOURCE',11,DIM,'Bold')
    u.card(197,260)
    u.icon('link',30,214,20,BLUE);u.text(59,214,'Manifest URL',15,WHITE,'Bold')
    u.rr((30,250,360,334),12,'#142130','#34465b',.7)
    # Wrapped only at URL boundaries; the full manifest remains visible.
    for y,line in [(263,'https://raw.githubusercontent.com/'),(284,'Worrcc/crow-lc/main/apps.json')]:u.text(42,y,line,12.5,TEXT,maxw=306)
    button(u,30,350,330,'Reload',ico='refresh')
    u.line([(30,408),(360,408)],'#344152',.6)
    u.text(30,425,'Use default',14,TEXT);u.icon('chevron',338,423,18,DIM)
    u.text(30,474,'Crow reads app details and updates from',11,DIM)
    u.text(30,491,'your manifest. Reload to fetch the latest.',11,DIM)
    u.text(16,538,'ABOUT',11,DIM,'Bold')
    u.card(565,86)
    u.rr((30,581,82,633),14,'#142130');u.icon('library',44,595,24,BLUE)
    u.text(96,583,'Crow',17,WHITE,'Bold');u.text(96,609,'Your library, in your hands.',11,DIM)
    u.text(195,678,'Crow is built on LiveContainer (AGPL-3.0)',10,DIM,anchor='mt')
    tabs(u);return u.im

def main():
    # Presentation canvas is rendered at 2×; each phone is independently rendered at 3×.
    canvas=Image.new('RGBA',(4800,3400),'#dce1e5')
    d=ImageDraw.Draw(canvas)
    for y in range(3400):
        t=y/3399;c=tuple(round(a*(1-t)+b*t) for a,b in zip(rgb('#e9edef'),rgb('#cbd3da')))
        d.line((0,y,4800,y),fill=c)
    # Use the same point helpers for the presentation typography via a temporary 3× layer.
    top=Image.new('RGBA',(2400*S,180*S));u=UI(top)
    u.text(148,49,'CROW',40,'#192c3d','Bold')
    u.text(149,107,'Your apps. One place.',21,'#526474')
    u.text(2246,60,'A LIBRARY THAT FEELS LIKE HOME',13,'#526474','Medium',anchor='rt')
    u.text(2246,91,'iOS launcher  /  Library · App detail · Settings',14,'#667887',anchor='rt')
    canvas.alpha_composite(top.resize((4800,360),Image.Resampling.LANCZOS),(0,0))
    phones=[library(),apppage(),settings()]
    for idx,(x,screen) in enumerate(zip([154,890,1626],phones)):
        y=242;w=620;h=round(844*w/390)
        shadow=Image.new('RGBA',canvas.size)
        sd=ImageDraw.Draw(shadow);sd.rounded_rectangle(((x-9)*2,(y+12)*2,(x+w+9)*2,(y+h+24)*2),radius=87*2,fill=(18,33,48,65))
        canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(24)))
        d=ImageDraw.Draw(canvas)
        d.rounded_rectangle(((x-11)*2,(y-11)*2,(x+w+11)*2,(y+h+11)*2),radius=83*2,fill='#171d25',outline='#64717c',width=2)
        d.rounded_rectangle(((x-7)*2,(y-7)*2,(x+w+7)*2,(y+h+7)*2),radius=79*2,fill='#080c11')
        scaled=screen.resize((w*2,h*2),Image.Resampling.LANCZOS)
        mask=Image.new('L',scaled.size);ImageDraw.Draw(mask).rounded_rectangle((0,0,w*2-1,h*2-1),radius=74*2,fill=255)
        canvas.paste(scaled,(x*2,y*2),mask)
        # Restrained titanium side buttons.
        d=ImageDraw.Draw(canvas)
        for by,bh in [(130,35),(195,63),(273,63)]:
            d.rounded_rectangle(((x-14)*2,(y+by)*2,(x-10)*2,(y+by+bh)*2),radius=3,fill='#58616a')
        d.rounded_rectangle(((x+w+10)*2,(y+217)*2,(x+w+14)*2,(y+316)*2),radius=3,fill='#58616a')
        f=ImageFont.truetype(str(FONT/'NotoSans-Medium.ttf'),22)
        d.text(((x+4)*2,204*2),['01   LIBRARY','02   APP DETAIL','03   SETTINGS'][idx],font=f,fill='#607180',anchor='lt')
    result=canvas.convert('RGB').resize((2400,1700),Image.Resampling.LANCZOS)
    result.save(OUT/'crow-ui.png',optimize=True)
    assert result.size==(2400,1700)
    print(f'{OUT / "crow-ui.png"}: {result.width} × {result.height}')

if __name__=='__main__':main()
