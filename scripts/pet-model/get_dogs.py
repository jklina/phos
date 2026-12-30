# get_dogs.py OUT A.parquet B.parquet : unpacks the two files of dimidagd/DogFaceNet_large, at most 1024 pixels
import sys,io,os
import pyarrow.parquet as pq
from PIL import Image; from concurrent.futures import ThreadPoolExecutor
OUT=sys.argv[1]; os.makedirs(OUT,exist_ok=True); n=0
def one(a):
    b,l,n=a
    try:
        im=Image.open(io.BytesIO(b)); s=im.size; im.draft('RGB',(1100,1100)); im=im.convert('RGB'); im.thumbnail((1024,1024)); im.save(f'{OUT}/{l}_{n}.jpg',quality=90); return s
    except Exception: return None
Z=[]
with ThreadPoolExecutor(8) as ex:
  for f in sys.argv[2:]:
    for b in pq.ParquetFile(f).iter_batches(256):
        d=b.to_pylist(); Z+=ex.map(one,[(x['image']['bytes'],x['label'],n+i) for i,x in enumerate(d)]); n+=len(d)
print(n,'photos',sum(z is None for z in Z),'damaged')
