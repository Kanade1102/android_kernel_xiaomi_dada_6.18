"""Pack an unsigned dada boot v4 image. The ramdisk lives in init_boot."""
import shutil
import struct
import sys
from pathlib import Path

PAGE = 4096
PARTITION = 96 * 1024 * 1024
kernel, output = map(Path, sys.argv[1:])
size = kernel.stat().st_size
padding = -size % PAGE
if PAGE + size + padding > PARTITION:
    sys.exit('Image exceeds dada boot partition')

with kernel.open('rb') as src:
    if src.read(64)[56:60] != b'ARM\x64':
        sys.exit('Expected uncompressed arm64 Image')
    src.seek(0)
    header = bytearray(PAGE)
    # Magic, kernel size, ramdisk size, OS version, header size, reserved, version.
    struct.pack_into('<8s4I16xI', header, 0, b'ANDROID!', size, 0, 0, 1584, 4)
    with output.open('xb') as dst:
        dst.write(header)
        shutil.copyfileobj(src, dst)
        dst.write(bytes(padding))
