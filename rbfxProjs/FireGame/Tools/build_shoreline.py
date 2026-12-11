"""Bake lightweight coastline ribbons from FireGame's actual island waterline.
Run with the rbfx checkout path. Re-run after editing the island transform/mesh.
No third-party Python dependencies; input is the imported UMD3 model.
"""
import math
import struct
import sys
from pathlib import Path
import xml.etree.ElementTree as ET
import re

root = Path(sys.argv[1])
project = root / 'rbfxProjs/FireGame'
data = project / 'Data'
config = (data / 'Scripts/game/Config.lua').read_text(encoding='utf-8')
sea = float(re.search(r'Config\.SEA_Y\s*=\s*(-?[\d.]+)', config).group(1))
scene = ET.parse(data / 'Scenes/Default.scene')
island = next(n for n in scene.iter('node') if any(a.get('name') == 'Name' and a.get('value') == 'island' for a in n.findall('./attributes/attribute')))
attrs = {a.get('name'): a.get('value') for a in island.findall('./attributes/attribute')}
pos = list(map(float, attrs['Position'].split()))
scale = list(map(float, attrs['Scale'].split()))
q = list(map(float, attrs['Rotation'].split()))
# PrefabReference loads the selected root with IgnoreRootAttributes; scene transform wins.
assert abs(q[0]) < 1e-5 and abs(q[2]-1) < 1e-5, 'Generator currently supports the authored 180-degree island yaw.'
def transform(p):
    return (-p[0]*scale[0]+pos[0], p[1]*scale[1]+pos[1], -p[2]*scale[2]+pos[2])
b = (project / 'Cache/Models/Island/island.fbx.d/Models/island.mdl').read_bytes()
assert b[:4] == b'UMD3'
offset = 4
def read(fmt):
    global offset
    v = struct.unpack_from('<'+fmt, b, offset)
    offset += struct.calcsize('<'+fmt)
    return v[0] if len(v)==1 else v
assert read('I') == 3
vbs=[]
for _ in range(read('I')):
    count=read('I'); elements=[read('I') for _ in range(read('I'))]
    read('II')
    sizes=[4,4,8,12,16,4,4]
    stride=sum(sizes[e&255] for e in elements)
    assert elements[0] == 3, 'Position must be first.'
    vbs.append([transform(struct.unpack_from('<3f', b, offset+i*stride)) for i in range(count)])
    offset += count*stride
ibs=[]
for _ in range(read('I')):
    count,size=read('II'); ibs.append(read(('H' if size==2 else 'I')*count))
triangles=[]
for _ in range(read('I')):
    for _ in range(read('I')): read('I')
    for lod in range(read('I')):
        distance,primitive,vb,ib,start,count=read('fIIIII')
        assert primitive==0
        if lod==0:
            indices=ibs[ib][start:start+count]
            triangles += [[vbs[vb][indices[i+j]] for j in range(3)] for i in range(0,count,3)]

def key(p): return (round(p[0],4),round(p[2],4))
points={}; normals={}; edges=set()
for tri in triangles:
    hits=[]
    for a,c in zip(tri,tri[1:]+tri[:1]):
        if (a[1]<sea) != (c[1]<sea):
            t=(sea-a[1])/(c[1]-a[1]); hits.append(tuple(a[k]+t*(c[k]-a[k]) for k in range(3)))
    if len(hits)!=2 or key(hits[0])==key(hits[1]): continue
    a,c=hits; ka,kc=key(a),key(c)
    edge=tuple(sorted((ka,kc)))
    if edge in edges: continue
    edges.add(edge)
    # Outward points toward the submerged triangle vertices.
    low=[p for p in tri if p[1]<sea]
    mx,mz=(a[0]+c[0])/2,(a[2]+c[2])/2
    nx,nz=-(c[2]-a[2]),c[0]-a[0]
    if nx*(sum(p[0] for p in low)/len(low)-mx)+nz*(sum(p[2] for p in low)/len(low)-mz)<0: nx,nz=-nx,-nz
    length=math.hypot(nx,nz); nx/=length; nz/=length
    for k,p in [(ka,a),(kc,c)]:
        points[k]=p
        old=normals.get(k,(0,0)); normals[k]=(old[0]+nx,old[1]+nz)
assert len(edges)>10, 'No usable island waterline.'
normals={k:(n[0]/math.hypot(*n),n[1]/math.hypot(*n)) for k,n in normals.items()}
# Resample the closed contours uniformly. Tiny imported triangles must not
# cause abruptly changing extrusion normals and visible wedge-shaped seams.
adj={k:[] for k in points}
for a,c in edges: adj[a].append(c);adj[c].append(a)
assert all(len(v)==2 for v in adj.values()), 'Waterline must contain closed loops.'
remaining=set(points); loops=[]
while remaining:
    first=min(remaining);loop=[first];previous=None;current=first
    while True:
        following=next(k for k in adj[current] if k!=previous)
        if following==first: break
        loop.append(following);previous,current=current,following
    remaining.difference_update(loop)
    loops.append([points[k] for k in loop])
points={};normals={};edges=set()
foam_contours=[]
for loop in loops:
    lengths=[math.hypot(c[0]-a[0],c[2]-a[2]) for a,c in zip(loop,loop[1:]+loop[:1])]
    total=sum(lengths)
    if total<2: continue
    count=max(16,math.ceil(total/.65)); sample=[];segment=0;start=0
    for i in range(count):
        distance=i*total/count
        while start+lengths[segment]<distance:
            start+=lengths[segment];segment+=1
        t=(distance-start)/lengths[segment];a,c=loop[segment],loop[(segment+1)%len(loop)]
        sample.append((a[0]+t*(c[0]-a[0]),sea,a[2]+t*(c[2]-a[2])))
    area=sum(a[0]*c[2]-c[0]*a[2] for a,c in zip(sample,sample[1:]+sample[:1]))
    sign=1 if area>0 else -1
    foam_contours.append(sample)
    for i,p in enumerate(sample):
        a,c=sample[(i-2)%count],sample[(i+2)%count]
        nx,nz=sign*(c[2]-a[2]),-sign*(c[0]-a[0]);length=math.hypot(nx,nz)
        k=key(p);points[k]=p;normals[k]=(nx/length,nz/length)
        edges.add(tuple(sorted((k,key(sample[(i+1)%count])))))
def height(x,z):
    heights=[]
    for a,b,c in triangles:
        den=(b[2]-c[2])*(a[0]-c[0])+(c[0]-b[0])*(a[2]-c[2])
        if abs(den)<1e-10: continue
        u=((b[2]-c[2])*(x-c[0])+(c[0]-b[0])*(z-c[2]))/den
        v=((c[2]-a[2])*(x-c[0])+(a[0]-c[0])*(z-c[2]))/den
        if u>=-1e-5 and v>=-1e-5 and u+v<=1.00001: heights.append(u*a[1]+v*b[1]+(1-u-v)*c[1])
    return max(heights) if heights else sea

def save_model(name,vertices,indices):
    out=bytearray(b'UMD2')
    def put(fmt,*args): out.extend(struct.pack('<'+fmt,*args))
    put('III',1,len(vertices),3)
    for e in [3,259,1026]: put('I',e) # position, normal, UV
    put('II',0,0)
    for x,y,z,u,v in vertices: put('8f',x,y,z,0,1,0,u,v)
    put('III',1,len(indices),4)
    for i in indices: put('I',i)
    put('III',1,0,1) # geometry, no bones, one LOD
    put('fIIIII',0,0,0,0,0,len(indices))
    put('II',0,0) # morphs, skeleton
    put('6f',*[min(p[k] for p in vertices) for k in range(3)],*[max(p[k] for p in vertices) for k in range(3)])
    put('3f',0,sea,0)
    path=data/'Models/Shoreline'/name; path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(out)

# The gameplay camera looks toward -Z. Only the front landing coast needs foam;
# omit the rear of the island instead of drawing a full transparent ring.
front_z=float(re.search(r'Config\.DEFENSE_Z\s*=\s*(-?[\d.]+)', config).group(1))
vertices=[];indices=[]
for contour in foam_contours:
    distance=0.0
    for a,b in zip(contour,contour[1:]+contour[:1]):
        length=math.hypot(b[0]-a[0],b[2]-a[2])
        na,nb=normals[key(a)],normals[key(b)]
        if max(a[2],b[2]) < front_z and max(na[1],nb[1]) < 0.15:
            start=len(vertices)
            for p,n,u in [(a,na,distance/6.0),(b,nb,(distance+length)/6.0)]:
                # Atlas top is inland; its forward motion therefore approaches shore.
                for v,d in [(0.0,-0.6),(1.0,2.4)]:
                    x,z=p[0]+n[0]*d,p[2]+n[1]*d
                    vertices.append((x,max(sea,height(x,z))+.026,z,u,v))
            indices.extend([start,start+2,start+1,start+1,start+2,start+3])
        distance+=length
assert vertices, 'No front shoreline for foam.'
save_model('Foam.mdl',vertices,indices)
print('Foam.mdl',len(vertices),'vertices',len(indices)//3,'triangles; front coast only')
if '--foam-only' in sys.argv:
    sys.exit(0)

for wet,name,rows in [(False,'Shallow.mdl',[-1,0,.3,.65,1]),(True,'WetSand.mdl',[0,.5,1])]:
    vertices=[];indices=[];cache={}
    for k,p in sorted(points.items()):
        nx,nz=normals[k]
        width=(1.0 if wet else 2.6)*(1+.12*math.sin(p[0]*.37+p[2]*.21))
        for row,t in enumerate(rows):
            d=(-1 if wet else 1)*t*width
            x,z=p[0]+nx*d,p[2]+nz*d
            y=max(sea,height(x,z))+.018 if wet else sea+.012
            cache[k,row]=len(vertices);vertices.append((x,y,z,t,0))
    for a,b in sorted(edges):
        for row in range(len(rows)-1):
            i,j,k,l=cache[a,row],cache[b,row],cache[a,row+1],cache[b,row+1]
            indices.extend([i,j,k,k,j,l])
    save_model(name,vertices,indices)
    print(name,len(vertices),'vertices',len(indices)//3,'triangles')
print('Waterline:',len(edges),'segments; sea level',sea)

# A small numeric distance-field texture, not an artwork texture. Sand samples
# this in world XZ so steep banks get a visible horizontal transparency band.
import zlib
xmin=min(p[0] for p in points.values())-4
xmax=max(p[0] for p in points.values())+4
zmin=min(p[2] for p in points.values())-4
zmax=max(p[2] for p in points.values())+4
segments=[(points[a][0],points[a][2],points[b][0],points[b][2]) for a,b in edges]
size=256
pixels=bytearray()
for row in range(size):
    pixels.append(0)
    z=zmin+(row+.5)/size*(zmax-zmin)
    for col in range(size):
        x=xmin+(col+.5)/size*(xmax-xmin)
        best=16.0
        for ax,az,bx,bz in segments:
            dx,dz=bx-ax,bz-az
            t=max(0,min(1,((x-ax)*dx+(z-az)*dz)/(dx*dx+dz*dz)))
            best=min(best,(x-ax-t*dx)**2+(z-az-t*dz)**2)
        value=round(min(1,math.sqrt(best)/4)*255)
        pixels.extend((value,value,value))
def chunk(tag,payload):
    return struct.pack('>I',len(payload))+tag+payload+struct.pack('>I',zlib.crc32(tag+payload)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',size,size,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(pixels))+chunk(b'IEND',b'')
path=data/'Textures/ShoreDistance.png';path.write_bytes(png)
material=data/'Materials/ShoreIsland.xml'
if material.exists():
    xml=ET.parse(material);r=xml.getroot()
    for old in list(r.findall('parameter')):
        if old.get('name')=='ShoreMask':r.remove(old)
    ET.SubElement(r,'parameter',name='ShoreMask',value=f'{xmin} {zmin} {1/(xmax-xmin)} {1/(zmax-zmin)}')
    ET.indent(xml, space='    ')
    xml.write(material,encoding='utf-8')
print('Distance field:',size,'x',size,'bounds',xmin,zmin,xmax,zmax)
