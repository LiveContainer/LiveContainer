"""Render crow-ui-v3.png with Pillow, Noto Sans, and horizon-icon.png.
Phone coordinates are iOS points (390 × 844), rendered at 3×.
At presentation size, 1 pt = 620/390 px; cards 14 pt, buttons/thumbs 10 pt.
"""
from pathlib import Path
from math import cos, sin, pi, copysign
from functools import lru_cache
from PIL import Image, ImageDraw, ImageFont, ImageFilter

OUT = Path(__file__).resolve().parent
S = 3
BG, PANEL, CARD = '#101822', '#16202d', '#1e2c3d'
TEXT, DIM, BLUE = '#c7d5e0', '#8f98a0', '#1a9fff'
WHITE = '#eef5fa'
FONT = Path('/usr/share/fonts/noto')
CARD_R, BUTTON_R, THUMB_R = 14, 10, 10
DOCK_Y, DOCK_H, PROGRESS_H, DOCK_ICON = 704, 56, 3, 36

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
        bounds=self.d.textbbox((round(x*S),round(y*S)),value,font=f,anchor=anchor)
        assert 0 <= bounds[0] <= bounds[2] <= self.im.width, (value,bounds)
        assert 0 <= bounds[1] <= bounds[3] <= self.im.height, (value,bounds)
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
        self.rr((16,y,374,y+h),CARD_R,CARD,'#2a3a4c',.6)
    def app(self,kind,x,y,size):
        self.im.paste(appicon(kind,size),(round(x*S),round(y*S)),squircle(round(size*S)))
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
        elif name=='close':line([(7,7),(17,17)]);line([(17,7),(7,17)])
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

@lru_cache(None)
def squircle(size):
    mask=Image.new('L',(size,size))
    radius=(size-1)/2
    pts=[]
    for j in range(360):
        a=j*pi/180
        pts.append((radius+radius*copysign(abs(cos(a))**.5,cos(a)),
                    radius+radius*copysign(abs(sin(a))**.5,sin(a))))
    ImageDraw.Draw(mask).polygon(pts,fill=255)
    return mask

@lru_cache(None)
def appicon(kind,size=64):
    if kind=='minecraft':
        return Image.open(OUT/'horizon-icon.png').convert('RGBA').resize((round(size*S),round(size*S)),Image.Resampling.LANCZOS)
    elif kind=='tracker':
        im=gradient(64,64,'#5264d4','#25366e');u=UI(im)
        u.rr((15,14,49,50),9,'#bac8ff')
        u.line([(23,34),(29,40),(42,25)],'#34478e',4)
        u.rr((22,47,42,50),1,'#5368b1')
    else:
        im=gradient(64,64,'#e8a874','#784b89');u=UI(im)
        u.ellipse((8,19,56,56),'#e9a2be');u.ellipse((19,33,23,39),'#3b3659');u.ellipse((40,33,44,39),'#3b3659')
        u.d.arc((26*S,36*S,38*S,46*S),0,180,fill='#844e79',width=2*S)
        u.ellipse((15,24,25,28),'#ffd8d9')
    return im.resize((round(size*S),round(size*S)),Image.Resampling.LANCZOS)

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
        if i==0:u.rr((x-24,767,x+24,800),10,'#192e42')
        u.icon(ico,x-11,773,22,c)
        u.text(x,803,name,9.5,c,'Medium',anchor='mt')
    u.rr((130,831,260,836),3,'#e2e9ef')

def phone():return UI(gradient(390,844,'#1b2838',BG))
def pill(u,x,y,text,color,fill):
    width=u.d.textlength(text,font=font(10,'Medium'))/S+16
    u.rr((x,y,x+width,y+22),11,fill);u.text(x+8,y+5,text,10,color,'Medium')
def button(u,x,y,w,label,top=BLUE,bottom='#0879c8',ico=None,h=42,color=WHITE):
    im=gradient(w,h,top,bottom);u.paste(im,x,y,BUTTON_R)
    if ico:
        u.icon(ico,x+18,y+(h-18)/2,18,color);u.text(x+w/2+10,y+(h-14)/2-1,label,14,color,'Bold',anchor='mt',maxw=w-54)
    else:u.text(x+w/2,y+(h-13)/2-1,label,13,color,'Bold',anchor='mt',maxw=w-16)

def section(u,y,title,count):
    u.text(16,y,title,18,WHITE,'Bold')
    u.text(374,y+4,str(count),12,DIM,'Medium',anchor='rt')

def download_dock(u,auth=False):
    u.rr((0,DOCK_Y,390,DOCK_Y+DOCK_H),0,'#162535')
    u.rr((0,DOCK_Y,390,DOCK_Y+PROGRESS_H),0,'#0c1520')
    if auth:
        # A static frame of the full-width indeterminate pulse.
        for x in range(390*S):
            pulse=max(0,1-abs(x/S-230)/100)
            color=tuple(round(a+(b-a)*pulse) for a,b in zip(rgb('#1378b9'),rgb('#68c6ff')))
            u.d.line((x,DOCK_Y*S,x,(DOCK_Y+PROGRESS_H)*S-1),fill=color)
    else:
        u.rr((0,DOCK_Y,390*.63,DOCK_Y+PROGRESS_H),0,BLUE)
    u.app('minecraft',12,DOCK_Y+11,DOCK_ICON)
    u.text(60,DOCK_Y+11,'Minecraft Horizon',12.5,WHITE,'Bold',maxw=220)
    u.icon('chevron',187,DOCK_Y+11,14,DIM)
    if not auth:
        u.text(342,DOCK_Y+12,'63%',12,TEXT,'Medium',anchor='rt')
    u.icon('close',358,DOCK_Y+15,24,TEXT)
    if auth:
        u.text(60,DOCK_Y+33,'Authenticating...',10,DIM,maxw=292)
    else:
        u.text(60,DOCK_Y+33,'Downloading - 21.4 MB of 34.2 MB - 12.3 MB/s',10.5,DIM,maxw=318)
    tabs(u)

def library():
    u=phone();status(u)
    u.text(16,73,'Library',32,WHITE,'Bold')
    u.rr((334,70,374,110),10,'#243347');u.icon('settings',344,80,20)
    u.text(16,119,'Your apps. Ready when you are.',13,DIM)
    section(u,160,'Updates',1);u.card(192,152)
    u.app('minecraft',32,208,64)
    u.text(112,210,'Minecraft Horizon',16,WHITE,'Bold',maxw=246)
    u.text(112,236,'Build beyond the horizon.',11.5,DIM,maxw=246)
    pill(u,112,256,'Updating 63%','#73c3ff','#173e5e')
    u.text(32,304,'0.2.0.91',10.5,DIM,maxw=56)
    u.line([(85,310),(97,310)],DIM,1)
    u.line([(93,306),(97,310),(93,314)],DIM,1)
    u.text(104,304,'0.2.0.95',10.5,DIM,maxw=152)
    button(u,264,288,94,'Updating...',top='#2b4054',bottom='#24384b',h=40,color='#9eb4c7')
    section(u,368,'Installed',1);u.card(400,120)
    u.app('tracker',32,416,56)
    u.text(104,416,'Sample Tracker',16,WHITE,'Bold',maxw=254)
    u.text(104,440,'Small habits. Steady progress.',11.5,DIM,maxw=254)
    pill(u,104,464,'Installed','#a6d577','#2c432d')
    u.text(32,492,'v1.4.2',11,DIM)
    button(u,272,472,86,'Play','#75b022','#588a1b',h=32)
    section(u,544,'Available',1);u.card(576,112)
    u.app('slime',32,592,56)
    u.text(104,592,'Slime Rancher 2',16,WHITE,'Bold',maxw=254)
    u.text(104,616,'A new world of wiggly wonder.',11.5,DIM,maxw=254)
    pill(u,104,640,'Not installed','#b0bac4','#344052')
    button(u,272,640,86,'Install','#294862','#243f57',h=32,color='#83ceff')
    download_dock(u);return u.im

def apppage():
    u=phone();background=u.im.copy();u.paste(landscape(390,208),0,0)
    fade=background.crop((0,104*S,390*S,208*S))
    alpha=Image.new('L',fade.size);fd=ImageDraw.Draw(alpha)
    for y in range(alpha.height):fd.line((0,y,alpha.width,y),fill=round(255*(y/(alpha.height-1))**1.1))
    fade.putalpha(alpha);u.paste(fade,0,104);status(u)
    u.rr((16,62,52,98),10,'#1d3344');u.icon('back',23,69,22,WHITE)
    u.rr((338,62,374,98),10,'#1d3344')
    for x in [348,356,364]:u.ellipse((x-1.5,78.5,x+1.5,81.5),WHITE)
    u.im.paste('#304456',(14*S,150*S),squircle(76*S));u.app('minecraft',16,152,72)
    u.text(104,176,'Minecraft Horizon',20,WHITE,'Bold',maxw=270)
    u.text(104,206,'Worrcc',13,DIM)
    button(u,16,240,175,'Updating...',top='#2b4054',bottom='#24384b',ico='refresh',color='#9eb4c7')
    button(u,199,240,175,'Play','#75b022','#588a1b','play')
    u.card(304,96)
    for y,label,value in [(320,'Version','0.2.0.95'),(348,'Installed','0.2.0.91'),(376,'Size','34.2 MB')]:
        u.text(32,y,label,12,DIM);u.text(358,y,value,12,TEXT,'Medium',anchor='rt')
        if y<376:u.line([(32,y+20),(358,y+20)],'#344152',.5)
    u.text(16,416,'A world without limits.',18,WHITE,'Bold')
    u.text(16,444,'Explore endless landscapes, build your next',12.5,TEXT,maxw=358)
    u.text(16,462,'big idea, and make every block your own.',12.5,TEXT,maxw=358)
    u.card(488,88)
    u.text(32,504,"What's new",15,WHITE,'Bold');u.text(358,508,'0.2.0.95',10,DIM,anchor='rt')
    u.text(32,532,'Faster world loading on large saves.',11.5,TEXT,maxw=326)
    u.text(32,552,'Fixed a crash when resuming from sleep.',11,DIM,maxw=326)
    section(u,592,'Screenshots',3)
    for x,v in [(16,0),(184,1),(352,0)]:
        u.paste(landscape(156,64,v),x,624,THUMB_R)
    download_dock(u,auth=True);return u.im

def downloads():
    u=phone();status(u)
    u.icon('back',12,62,20,BLUE);u.text(36,65,'Library',14,BLUE,'Medium')
    u.text(16,104,'Downloads',32,WHITE,'Bold')
    u.text(16,152,'1 active · 12.3 MB/s',13,DIM)
    section(u,184,'Active',1);u.card(216,224)
    u.app('minecraft',32,232,48)
    u.text(96,232,'Minecraft Horizon',16,WHITE,'Bold',maxw=262)
    u.text(96,258,'Updating to 0.2.0.95',12,DIM)
    u.text(32,296,'Downloading',12,TEXT,'Medium')
    u.text(358,296,'63%',13,'#73c3ff','Bold',anchor='rt')
    u.rr((32,320,358,326),3,'#0c1520')
    u.rr((32,320,32+326*.63,326),3,BLUE)
    u.text(32,344,'12.3 MB/s',19,WHITE,'Medium')
    u.text(358,350,'21.4 / 34.2 MB',13,TEXT,'Medium',anchor='rt')
    u.text(32,373,'Download speed',10,DIM)
    u.text(358,373,'About 1 second remaining',10,DIM,anchor='rt')
    button(u,32,392,326,'Cancel',top='#2b4054',bottom='#24384b',h=32,color=TEXT)
    section(u,464,'Recently completed',3);u.card(496,192)
    rows=[('tracker','Sample Tracker','1.4.2 · Nov 27, 2026 · 09:32'),
          ('minecraft','Minecraft Horizon','0.2.0.91 · Nov 26, 2026'),
          ('tracker','Sample Tracker','1.4.1 · Nov 24, 2026')]
    for i,(kind,name,detail) in enumerate(rows):
        y=512+i*64
        u.app(kind,32,y,36)
        u.text(80,y,name,13,WHITE,'Bold',maxw=246)
        u.text(80,y+24,detail,10.5,DIM,maxw=246)
        u.ellipse((336,y+9,356,y+29),'#2b432c')
        u.icon('check',338,y+11,16,'#a6d577')
        if i<2:u.line([(32,y+48),(358,y+48)],'#304052',.5)
    download_dock(u);return u.im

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
    u.text(2246,60,'LIBRARY / APP DETAIL / DOWNLOADS',13,'#526474','Medium',anchor='rt')
    u.text(2246,91,'Background updates, uninterrupted.',14,'#667887',anchor='rt')
    canvas.alpha_composite(top.resize((4800,360),Image.Resampling.LANCZOS),(0,0))
    phones=[library(),apppage(),downloads()]
    for idx,(x,screen) in enumerate(zip([154,890,1626],phones)):
        y=242;w=620;h=round(844*w/390)
        shadow=Image.new('RGBA',canvas.size)
        sd=ImageDraw.Draw(shadow);sd.rounded_rectangle(((x-9)*2,(y+8)*2,(x+w+9)*2,(y+h+16)*2),radius=87*2,fill=(18,33,48,30))
        canvas.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(16)))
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
        d.text(((x+4)*2,204*2),['01   LIBRARY  /  DOWNLOADING','02   APP DETAIL  /  AUTHENTICATING','03   DOWNLOADS  /  ACTIVITY'][idx],font=f,fill='#607180',anchor='lt')
    result=canvas.convert('RGB').resize((2400,1700),Image.Resampling.LANCZOS)
    result.save(OUT/'crow-ui-v3.png',optimize=True)
    assert result.size==(2400,1700)
    assert DOCK_Y+DOCK_H==760 and PROGRESS_H==3 and DOCK_ICON==36
    print(f'{OUT / "crow-ui-v3.png"}: {result.width} × {result.height}')

if __name__=='__main__':main()
