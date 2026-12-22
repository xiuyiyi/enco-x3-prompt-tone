"""Build a full-replacement Enco X3 prompt pack with an enlarged slot table.

Takes a base .bin (supplies wrapping/container fields and the tail text), a folder of
WAV files named id_<slotid>.wav, and writes a new .bin whose slot table uses
enlarged capacities (max across known official packs). Audio is trimmed/padded
to the slot capacity (no tempo change here; lengthen the slot list if needed).

Slots (X3): 10 降噪关 / 9 降噪开 / 16 连接成功 / 38 游戏模式关 /
            37 游戏模式开 / 7 低电提醒 / 8 低电关机 / 14 通透模式

Usage:
  python build_enlarged_pack.py base.bin audio_dir out.bin

After building, run patch_crc_of_image.py on the result.
"""
import os
import sys
import struct
import zlib
import hashlib
import subprocess
import tempfile
import io
import contextlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import parse_pack  # noqa: E402

# id -> frames (per-id max across the six reference packs)
SLOTS = [(10, 268), (9, 326), (16, 190), (38, 220), (37, 274), (7, 272), (8, 216), (14, 258)]
FR = 110


def build(base_path, audio_dir, out_path):
    data = bytearray(open(base_path, 'rb').read())
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        _, secs = parse_pack.parse(base_path)
    sid, name, sv, bt, sc, sr, off, h, hc = secs[0]
    p_old = bytes(data[off:off + sc])
    tmpdir = tempfile.mkdtemp(prefix='x3big_')

    def encode_slot(id_, frames):
        wav = os.path.join(audio_dir, 'id_%d.wav' % id_)
        if not os.path.exists(wav):
            raise SystemExit('missing audio file: ' + wav)
        raw = subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-i', wav,
                              '-f', 's16le', '-ac', '1', '-ar', '16000', '-'],
                             capture_output=True, check=True).stdout
        pcm = bytearray(raw)
        need = frames * 128 * 2
        if len(pcm) > need:
            print('  warn id=%d pcm %d samples > %d; truncating' % (id_, len(pcm) // 2, frames * 128))
            pcm = pcm[:need]
        if len(pcm) < need:
            pcm += b'\0' * (need - len(pcm))
        pf = os.path.join(tmpdir, 'id_%d.pcm' % id_)
        open(pf, 'wb').write(pcm)
        sf = os.path.join(tmpdir, 'id_%d.sbc' % id_)
        subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
                        '-f', 's16le', '-ar', '16000', '-ac', '1', '-i', pf,
                        '-c:a', 'sbc', '-b:a', '110k', '-f', 'sbc', sf], check=True)
        sbc = open(sf, 'rb').read()
        if len(sbc) != frames * FR:
            raise SystemExit('id=%d sbc size %d != %d' % (id_, len(sbc), frames * FR))
        for i in range(0, len(sbc), FR):
            if sbc[i:i + 3] != bytes([0x9c, 0x31, 0x33]):
                raise SystemExit('id=%d frame %d header bad' % (id_, i // FR))
        print('  id=%-3d slot_frames=%d (%d bytes)' % (id_, frames, len(sbc)))
        return sbc

    frames_bytes = [encode_slot(i, f) for i, f in SLOTS]

    head = bytearray(p_old[:0x48])
    tail = bytearray(p_old[-59:])
    table = bytearray()
    cum = 0
    for id_, frames in SLOTS:
        off_field = 112 + cum * FR
        table += bytes([id_]) + struct.pack('<II', off_field, frames * FR)
        cum += frames

    new_p = bytearray(head) + table
    for fb in frames_bytes:
        new_p += fb
    new_p += tail

    total = len(new_p)
    struct.pack_into('<I', new_p, 0x04, total)
    struct.pack_into('<I', new_p, 0x18, total - 36)
    struct.pack_into('<I', new_p, 0x1c, total - 36)
    struct.pack_into('<I', new_p, 0x3c, total - 36)
    struct.pack_into('<I', new_p, total - 4, zlib.crc32(bytes(new_p[:-4])) & 0xFFFFFFFF)

    new_file = bytearray(data[:off]) + new_p
    pos = 9 + struct.unpack_from('<I', new_file, 5)[0]
    sstart = pos + 4
    struct.pack_into('<I', new_file, sstart + 60, total)
    struct.pack_into('<I', new_file, sstart + 64, total - 36)
    nh = hashlib.sha256(bytes(new_p[0x20:-4])).digest()
    new_file[sstart + 68:sstart + 100] = nh
    new_file[sstart + 104:sstart + 136] = nh
    struct.pack_into('<I', new_file, 42, len(new_file) - 46)
    new_file[10:42] = hashlib.sha256(bytes(new_file[42:])).digest()

    open(out_path, 'wb').write(new_file)
    print('wrote', out_path, len(new_file), 'p len', total, 'frames', cum)
    print('NOTE: run patch_crc_of_image.py on the result before uploading.')


if __name__ == '__main__':
    if len(sys.argv) != 4:
        raise SystemExit('usage: python build_enlarged_pack.py base.bin audio_dir out.bin')
    build(sys.argv[1], sys.argv[2], sys.argv[3])
