"""Single platform ramdisk, vendor boot v4, legacy LZ4, newc (dada)."""
import struct
import subprocess
from pathlib import Path


def align(n, size):
    return (n + size - 1) // size * size


def unpack(image):
    version, page = struct.unpack_from('<II', image, 8)
    ram_size, = struct.unpack_from('<I', image, 24)
    header, dt_size, _, total, count, entry, config = struct.unpack_from('<IIQ4I', image, 2096)
    if (image[:8], version, page, header, count, entry, total) != (b'VNDRBOOT', 4, 4096, 2128, 1, 108, 108):
        raise ValueError('Expected dada vendor boot v4 with one fragment')
    dt = page + align(ram_size, page)
    table = dt + align(dt_size, page)
    end = table + page + config
    if end > len(image) or struct.unpack_from('<III', image, table) != (ram_size, 0, 1):
        raise ValueError('Invalid ramdisk table')
    raw = subprocess.check_output(['lz4', '-dq'], input=image[page:page + ram_size])
    return raw, image[dt:table], image[table:end]


def entries(raw):
    pos = 0
    while pos < len(raw):
        if raw[pos:pos+6] != b'070701':
            raise ValueError('Expected newc')
        length = int(raw[pos+54:pos+62], 16)
        start = pos + 110
        end = start + int(raw[pos+94:pos+102], 16)
        name = raw[start:end-1].decode()
        data = align(end, 4)
        following = align(data + length, 4)
        if following > len(raw):
            raise ValueError('Truncated CPIO')
        yield name, raw[pos:following], raw[data:data+length]
        pos = following
        if name == 'TRAILER!!!':
            if any(raw[pos:]):
                raise ValueError('Unexpected trailing archive')
            return
    raise ValueError('Missing CPIO trailer')


def pack(stock, modules, dest):
    image = Path(stock).read_bytes()
    raw, dtb, tail = unpack(image)
    archive = bytearray()
    keep = {}
    for name, record, _ in entries(raw):
        if name == 'TRAILER!!!':
            trailer = record
        elif not name.startswith('lib/modules/') or name.endswith('/modules.blocklist'):
            keep[name] = record
            archive.extend(record)
    for ino, file in enumerate(sorted(modules.iterdir()), 0x100000):
        name = b'lib/modules/' + file.name.encode() + b'\0'
        fields = (ino, 0o100644, 0, 0, 1, 0, file.stat().st_size, 0, 0, 0, 0, len(name), 0)
        archive.extend(b'070701' + b''.join(b'%08x' % n for n in fields) + name)
        archive.extend(bytes(-len(archive) % 4))
        archive.extend(file.read_bytes())
        archive.extend(bytes(-len(archive) % 4))
    archive.extend(trailer)
    archive.extend(bytes(-len(archive) % 512))
    compressed = subprocess.check_output(['lz4', '-l', '-9', '-q'], input=archive)
    header = bytearray(image[:4096])
    struct.pack_into('<I', header, 24, len(compressed))
    result = header + compressed + bytes(-len(compressed) % 4096) + dtb + struct.pack('<I', len(compressed)) + tail[4:]
    result.extend(bytes(-len(result) % 4096))
    if len(result) > len(image):
        raise ValueError('vendor_boot exceeds partition')
    check, new_dtb, new_tail = unpack(result)
    if check != archive or new_dtb != dtb or new_tail[4:] != tail[4:]:
        raise ValueError('vendor_boot round-trip failed')
    for name, record, data in entries(check):
        if name in keep and keep[name] != record:
            raise ValueError(name)
        if name.endswith('.ko') and data != (modules / Path(name).name).read_bytes():
            raise ValueError(name)
    dest.write_bytes(result)
