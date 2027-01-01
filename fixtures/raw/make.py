# Makes steps.dng, a small RAW file with known light:  python3 fixtures/raw/make.py fixtures/raw/steps.dng
# 16 columns, each twice as bright as the one before; column 11 is white, 12 is one stop above, and 13 to 15
# are all the sensor holds, two stops above. Rows: gray, orange, blue, gray.
import struct,sys
W,H=384,256
out=sys.argv[1]
def scene(x,y):
    v=2.0**((x//24)-11)
    v=min(v,4.0)
    band=y//64
    return [(v,v,v),(v,v*.5,v*.25),(v*.3,v*.6,v),(v,v,v)][band]
neutral=(0.5,1.0,0.65)
px=bytearray()
for y in range(H):
    for x in range(W):
        c=scene(x,y); i=0 if (y%2==0 and x%2==0) else 2 if (y%2 and x%2) else 1
        px+=struct.pack('<H',min(65535,int(c[i]*neutral[i]*16384)))
E=[]
def t(tag,ty,vals): E.append((tag,ty,vals))
def rat(v,d=10000): return (int(round(v*d)),d)
t(254,4,[0]);t(256,4,[W]);t(257,4,[H]);t(258,3,[16]);t(259,3,[1]);t(262,3,[32803])
t(271,2,b'Phos\0');t(272,2,b'Test\0');t(273,4,[0]);t(274,3,[1]);t(277,3,[1]);t(278,4,[H]);t(279,4,[len(px)]);t(284,3,[1])
t(33421,3,[2,2]);t(33422,1,bytes([0,1,1,2]))
t(50706,1,bytes([1,4,0,0]));t(50707,1,bytes([1,1,0,0]));t(50708,2,b'Phos Test\0')
t(50714,4,[0]);t(50717,4,[65535])
M=[3.2406,-1.5372,-.4986,-.9689,1.8758,.0415,.0557,-.2040,1.0570]  # XYZ to linear sRGB, times what the sensor sees of white
M=[M[r*3+c]*neutral[r] for r in range(3) for c in range(3)]
t(50721,10,[rat(v) for v in M]);t(50728,5,[rat(v) for v in neutral]);t(50778,3,[21]);t(50730,10,[rat(0)])
E.sort(key=lambda e:e[0])
size={1:1,2:1,3:2,4:4,5:8,10:8}; fmt={1:'B',3:'H',4:'I'}
head=8+2+12*len(E)+4; extra=bytearray(); ifd=b''
def enc(ty,v):
    if ty in(1,2): return bytes(v)
    if ty==5: return b''.join(struct.pack('<II',*q) for q in v)
    if ty==10: return b''.join(struct.pack('<ii',*q) for q in v)
    return b''.join(struct.pack('<'+fmt[ty],q) for q in v)
blobs=[(tag,ty,enc(ty,v),len(v)) for tag,ty,v in E]
for tag,ty,b,n in blobs:
    if len(b)>4 :
        if len(extra)%2: extra+=b'\0'
        extra+=b
off=head+len(extra)+ (len(extra)%2); pos=head
ex=bytearray()
for tag,ty,b,n in blobs:
    if tag==273: b=struct.pack('<I',off)
    if len(b)>4:
        if len(ex)%2: ex+=b'\0'
        ifd+=struct.pack('<HHII',tag,ty,n,head+len(ex)); ex+=b
    else: ifd+=struct.pack('<HHI',tag,ty,n)+b.ljust(4,b'\0')
if len(ex)%2: ex+=b'\0'
off2=head+len(ex); assert off2==off,(off,off2)
open(out,'wb').write(b'II*\0'+struct.pack('<I',8)+struct.pack('<H',len(E))+ifd+struct.pack('<I',0)+ex+px)
