import sys, numpy as np
sys.path.insert(0,"tools/chancescale"); sys.path.insert(0,"C:/Users/matve/AppData/Local/Temp/claude/s/202407324452/scratchpad/chancelm/src")
from test_gpu import test_image
from chancelm.upscale import resize, to_ycc
f=np.float32
T1=f(0.41421356237); T3=f(2.41421356237)
def cmp_bucket(jx,jy,jz):
    bx=(jx-jy).astype(f); by=(f(2)*jz).astype(f); ax=np.abs(bx); ay=np.abs(by)
    c_up=np.where(bx>0,(ay>=T1*bx).astype(int)+(ay>=bx)+(ay>=T3*bx),
         np.where((bx==0)&(ay==0),0,4+(ay<=T3*ax)+(ay<=ax)+(ay<=T1*ax)+(ay==0)))
    a_up=(8+c_up)&15
    c_dn=np.where(bx>=0,(ay>T1*bx).astype(int)+(ay>bx)+(ay>T3*bx),4+(ay<T3*ax)+(ay<ax)+(ay<T1*ax))
    a_dn=7-c_dn
    return np.where(by>=0,a_up,a_dn)
def ref_bucket(jx,jy,jz):
    ang=f(0.5)*np.arctan2(f(2)*jz,jx-jy)
    return np.floor((ang+f(np.pi/2))/f(np.pi)*f(16)).astype(int)%16
def J_of(y):
    y=y.astype(f); gy,gx=np.gradient(y); k=np.array([1,4,6,4,1],f)/f(16)
    def blur(a):
        p=np.pad(a,2,mode="edge"); 
        t=sum(k[i]*p[i:i+a.shape[0]] for i in range(5)); 
        return sum(k[i]*t[:,i:i+a.shape[1]] for i in range(5))
    return blur(gx*gx),blur(gy*gy),blur(gx*gy)
frames={}
lr=test_image(360,640); frames["synthetic 360x640"]=lr
rng=np.random.default_rng(1)
frames["noise"]=np.clip(rng.normal(128,40,(180,320,3)),0,255)
# a structured photo-like frame: random rotated gratings
yy,xx=np.mgrid[0:360,0:640].astype(float); g=np.zeros((360,640,3))
for i in range(12):
    th=rng.uniform(0,np.pi); fr=rng.uniform(0.05,0.5); ph=rng.uniform(0,6.28)
    m=((xx-rng.uniform(0,640))**2+(yy-rng.uniform(0,360))**2)<rng.uniform(40,150)**2
    g[m]=(128+100*np.sin(fr*(xx*np.cos(th)+yy*np.sin(th))+ph))[m,None]
frames["gratings"]=np.clip(g,0,255)
try:
    from PIL import Image
    im=np.asarray(Image.open("C:/Users/matve/AppData/Local/Temp/claude/s/202407324452/scratchpad/chancelm/results/upscale/aa_compare.png").convert("RGB"),float)
    frames["aa_compare.png"]=im
except Exception as e: print("no png",e)
tot=0;mis=0
for n,lr in frames.items():
    ycc=to_ycc(resize(lr,lr.shape[0]*2,lr.shape[1]*2,"cubic"))[...,0]
    jx,jy,jz=J_of(ycc)
    a=cmp_bucket(jx,jy,jz); b=ref_bucket(jx,jy,jz)
    d=(a!=b); flat=(np.abs(jx)+np.abs(jy)+np.abs(jz))==0
    print(f"{n}: pixels {a.size}, mismatches {d.sum()} ({100*d.mean():.4f}%), exact-zero J {flat.sum()}")
    if d.any():
        i=np.argwhere(d)[:3]; 
        for y,x in i: print("   ",jx[y,x],jy[y,x],jz[y,x],a[y,x],b[y,x])
    tot+=a.size;mis+=d.sum()
print("total",tot,"mismatch",mis)
# edge cases
for jx,jy,jz in [(0,0,0),(1,0,0),(0,1,0),(0,0,1),(0,0,-1),(1,1,1),(-1,0,0),(-1,0,-0.0)]:
    print((jx,jy,jz),cmp_bucket(np.array([jx],f),np.array([jy],f),np.array([jz],f))[0],ref_bucket(np.array([jx],f),np.array([jy],f),np.array([jz],f))[0])
