"""Build a custom prompt-tone pack for OPPO Enco X3 from a base .bin and a folder of WAVs.

The base .bin supplies the container layout and slot table (you obtain it yourself,
e.g. from a theme you downloaded with the companion app). Audio files must be named
id_<slotid>.wav (16 kHz mono is recommended; other formats are resampled by ffmpeg).

Slots whose audio is longer than the slot capacity are sped up with ffmpeg atempo
(pitch preserved); shorter audio is padded with silence.

After building, run patch_crc_of_image.py to fix up all checksums.

Usage:
  python build_custom_on_base.py base.bin audio_dir out.bin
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

FR = 110                       # SBC frame size with bitpool 51 (16 kHz mono, 16 blocks, 8 subbands)
FRAME_SAMPLES = 128            # samples per SBC frame


def to_pcm(path, af=None):
    cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-i', path]
    if af:
        cmd += ['-af', af]
    cmd += ['-f', 's16le', '-ac', '1', '-ar', '16000', '-']
    return subprocess.run(cmd, capture_output=True, check=True).stdout


def build(base_path, audio_dir, out_path):
    data = bytearray(open(base_path, 'rb').read())
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        _, secs = parse_pack.parse(base_path)
    sid, name, sv, bt, sc, sr, off, h, hc = secs[0]
    p = bytearray(data[off:off + sc])
    i0 = p.find(bytes([0x9c, 0x31, 0x33]))
    if i0 < 0:
        raise SystemExit('SBC frame sync not found in payload')

    slots = []
    for k in range(p[0x44]):
        e = p[0x48 + k * 9:0x48 + (k + 1) * 9]
        o = struct.unpack_from('<I', e, 1)[0]
        sz = struct.unpack_from('<I', e, 5)[0]
        slots.append((e[0], (0x20 + o - i0) // FR, sz // FR))

    tmpdir = tempfile.mkdtemp(prefix='x3build_')
    new_frames = {}
    for (sid_, st, cnt) in slots:
        wav = os.path.join(audio_dir, 'id_%d.wav' % sid_)
        if not os.path.exists(wav):
            raise SystemExit('missing audio file: ' + wav)
        pcm = bytearray(to_pcm(wav))
        total = cnt * 128 * 2
        if len(pcm) > total:
            dur = len(pcm) / 2 / 16000.0
            lim = cnt * 0.008
            factor = dur / (lim - 0.004)
            pcm = bytearray(to_pcm(wav, 'atempo=%.4f' % factor))
            print('  id=%-3d dur=%.3fs limit=%.3fs -> atempo=%.3f' % (sid_, dur, lim, factor))
            if len(pcm) > total:
                pcm = pcm[:total]
        if len(pcm) < total:
            pcm += b'\0' * (total - len(pcm))
        pf = os.path.join(tmpdir, 'k_%d.pcm' % sid_)
        open(pf, 'wb').write(pcm)
        sf = os.path.join(tmpdir, 'k_%d.sbc' % sid_)
        subprocess.run(['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y',
                        '-f', 's16le', '-ar', '16000', '-ac', '1', '-i', pf,
                        '-c:a', 'sbc', '-b:a', '110k', '-f', 'sbc', sf], check=True)
        sbc = open(sf, 'rb').read()
        if len(sbc) != cnt * FR:
            raise SystemExit('id=%d sbc %d != %d' % (sid_, len(sbc), cnt * FR))
        for i in range(0, len(sbc), FR):
            if sbc[i:i + 3] != bytes([0x9c, 0x31, 0x33]):
                raise SystemExit('id=%d bad frame header at %d' % (sid_, i // FR))
        new_frames[sid_] = sbc
        print('  id=%-3d slot_frames=%d ok' % (sid_, cnt))

    for (sid_, st, cnt) in slots:
        sbc = new_frames[sid_]
        p[i0 + st * FR:i0 + st * FR + cnt * FR] = sbc

    total_len = len(p)
    struct.pack_into('<I', p, total_len - 4, zlib.crc32(bytes(p[:-4])) & 0xFFFFFFFF)
    data[off:off + sc] = p
    pos = 9 + struct.unpack_from('<I', data, 5)[0]
    sstart = pos + 4
    nh = hashlib.sha256(bytes(p[0x20:-4])).digest()
    data[sstart + 68:sstart + 100] = nh
    data[sstart + 104:sstart + 136] = nh
    data[10:42] = hashlib.sha256(bytes(data[42:])).digest()
    open(out_path, 'wb').write(data)
    print('wrote', out_path, len(data), 'p len', total_len,
          'crc32', '%08X' % (zlib.crc32(data) & 0xFFFFFFFF))
    print('NOTE: run patch_crc_of_image.py on the result before uploading.')


if __name__ == '__main__':
    if len(sys.argv) != 4:
        raise SystemExit('usage: python build_custom_on_base.py base.bin audio_dir out.bin')
    build(sys.argv[1], sys.argv[2], sys.argv[3])
