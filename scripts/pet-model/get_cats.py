# get_cats.py OUT : up to 8 photos of each cat of "Cat Individual Images", at most 1024 pixels, without
# downloading the whole 11 GB archive.
import urllib.request, struct, zlib, random, io, os, sys, threading, time
from concurrent.futures import ThreadPoolExecutor
from PIL import Image
U="https://www.kaggle.com/api/v1/datasets/download/timost1234/cat-individuals"; OUT=sys.argv[1]
lock=threading.Lock(); real=[None,0]
def url():
    with lock:
        if time.time()-real[1]>600:
            r=urllib.request.urlopen(urllib.request.Request(U,headers={'Range':'bytes=0-0'}),timeout=60); real[:]=[r.geturl(),time.time()]; r.close()
        return real[0]
def get(a,b):
    for k in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url(),headers={'Range':f'bytes={a}-{b}'}),timeout=90) as r: return r.read()
        except Exception as e:
            err=e; time.sleep(1+k); 
            with lock: real[1]=0
    raise err
N=11221834684; tail=get(N-200000,N-1)
i=tail.rfind(b'PK\x06\x06'); 
if i>=0: size,off=struct.unpack('<QQ',tail[i+40:i+56])
else: j=tail.rfind(b'PK\x05\x06'); size,off=struct.unpack('<II',tail[j+12:j+20])
cd=get(off,off+size-1); p=0; F=[]
while cd[p:p+4]==b'PK\x01\x02':
    m,=struct.unpack('<H',cd[p+10:p+12]); cs,us=struct.unpack('<II',cd[p+20:p+28]); n,e,c=struct.unpack('<HHH',cd[p+28:p+34]); lo,=struct.unpack('<I',cd[p+42:p+46]); name=cd[p+46:p+46+n].decode('utf8','replace'); x=cd[p+46+n:p+46+n+e]
    q=0
    while q+4<=len(x):
        t,l=struct.unpack('<HH',x[q:q+4]); d=x[q+4:q+4+l]
        if t==1:
            k=0
            if us==0xffffffff: us,=struct.unpack('<Q',d[k:k+8]);k+=8
            if cs==0xffffffff: cs,=struct.unpack('<Q',d[k:k+8]);k+=8
            if lo==0xffffffff: lo,=struct.unpack('<Q',d[k:k+8])
        q+=4+l
    if name.lower().endswith(('.jpg','.jpeg','.png')): F.append((name,m,cs,lo))
    p+=46+n+e+c
print(len(F),F[:3],flush=True); by={}
for f in F: by.setdefault(os.path.basename(os.path.dirname(f[0])),[]).append(f)
rng=random.Random(1); jobs=[(c,f) for c,l in by.items() for f in rng.sample(l,min(8,len(l)))]
print(len(by),'cats',len(jobs),'files',sum(f[2] for _,f in jobs)/1e9,'GB',flush=True); done=[0,0]
def one(j):
    c,(name,m,cs,lo)=j; dst=f"{OUT}/{int(c) if c.isdigit() else abs(hash(c))}_{len(name)}_{lo}.jpg"
    if os.path.exists(dst): return
    try:
        b=get(lo,lo+30+400+cs); n,e=struct.unpack('<HH',b[26:30]); d=b[30+n+e:30+n+e+cs]; d=zlib.decompress(d,-15) if m==8 else d
        from PIL import ImageOps
        im=Image.open(io.BytesIO(d)); im.draft('RGB',(1400,1400)); im=ImageOps.exif_transpose(im).convert('RGB'); im.thumbnail((1024,1024)); im.save(dst,quality=90); done[0]+=1
    except Exception as x: done[1]+=1; print(name,x,flush=True)
    if done[0]%500==0: print(done,flush=True)
with ThreadPoolExecutor(12) as ex: list(ex.map(one,jobs))
print('finished',done)
