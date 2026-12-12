import struct, io, os
from PIL import Image
HERE=os.path.dirname(os.path.abspath(__file__)); OUT=os.path.join(HERE,'..','out')
os.makedirs(OUT,exist_ok=True)
im=Image.open(os.path.join(HERE,'AppIcon_source.png')).convert('RGBA')
if im.size!=(1024,1024): im=im.resize((1024,1024),Image.LANCZOS)
im.save(os.path.join(OUT,'icon1024.png'))
types=[(b'icp4',16),(b'icp5',32),(b'icp6',64),(b'ic07',128),(b'ic08',256),(b'ic09',512),(b'ic10',1024),(b'ic11',32),(b'ic12',64),(b'ic13',256),(b'ic14',512)]
body=b''
for t,sz in types:
    b=io.BytesIO(); im.resize((sz,sz),Image.LANCZOS).save(b,'PNG'); data=b.getvalue()
    body+=t+struct.pack('>I',len(data)+8)+data
open(os.path.join(OUT,'AppIcon.icns'),'wb').write(b'icns'+struct.pack('>I',len(body)+8)+body)
print('icon ok',len(body))
