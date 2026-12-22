"""Recompute CRC32_OF_IMAGE and the other checksum fields of an Enco X3 prompt-tone pack.

Algorithm (derived from firmware verify routine 0xc878c + verified on device):
  stored = p[0x20:]                     # what the device stores as enco_personal_prompt.bin
  sb     = stored[0x1c]                 # == p[0x3c]
  window = stored[sb-512 : sb]
  idx    = window.find(b"CRC32_OF_IMAGE=0x")
  r4     = sb - 0x1EF + idx             # keyword position + 17
  q      = stored[:r4]; q[0:4]=0; q[8:0x24]=0   # q[4:8] kept
  CRC32_OF_IMAGE = zlib.crc32(q)        # written to p[0x40:0x44] and the tail ASCII

Also:
  p[-4:]                = crc32(p[:-4])
  section hash/hashCompress = sha256(p[0x20:-4])
  pkgHash (file[10:42]) = sha256(file[42:])

Usage:  python patch_crc_of_image.py <in.bin> <out.bin>
"""
import os
import sys
import struct
import zlib
import hashlib
import io
import contextlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import parse_pack  # noqa: E402


def patch(src, dst):
    data = bytearray(open(src, 'rb').read())
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        _, secs = parse_pack.parse(src)
    sid, name, sv, bt, sc, sr, off, h, hc = secs[0]
    p = bytearray(data[off:off + sc])

    stored = bytes(p[0x20:])
    sb = struct.unpack_from('<I', stored, 0x1c)[0]
    win = stored[sb - 512:sb]
    idx = win.find(b'CRC32_OF_IMAGE=0x')
    if idx < 0:
        raise SystemExit('CRC32_OF_IMAGE keyword not found in window')
    r4 = sb - 0x1EF + idx
    q = bytearray(stored[:r4])
    q[0:4] = b'\0' * 4
    q[8:0x24] = b'\0' * (0x24 - 8)
    crc = zlib.crc32(bytes(q)) & 0xFFFFFFFF

    pos = p.find(b'CRC32_OF_IMAGE=0x')
    if pos < 0:
        raise SystemExit('CRC32_OF_IMAGE text not found in p')
    struct.pack_into('<I', p, 0x40, crc)
    p[pos + 17:pos + 25] = ('%08X' % crc).encode()
    struct.pack_into('<I', p, len(p) - 4, zlib.crc32(bytes(p[:-4])) & 0xFFFFFFFF)
    data[off:off + sc] = p

    pos2 = 9 + struct.unpack_from('<I', data, 5)[0]
    sstart = pos2 + 4
    nh = hashlib.sha256(bytes(p[0x20:-4])).digest()
    data[sstart + 68:sstart + 100] = nh
    data[sstart + 104:sstart + 136] = nh
    data[10:42] = hashlib.sha256(bytes(data[42:])).digest()

    with open(dst, 'wb') as f:
        f.write(data)
    print('patched', dst, 'CRC32_OF_IMAGE = %08X' % crc, 'size', len(data))


if __name__ == '__main__':
    if len(sys.argv) != 3:
        raise SystemExit('usage: python patch_crc_of_image.py <in.bin> <out.bin>')
    patch(sys.argv[1], sys.argv[2])
