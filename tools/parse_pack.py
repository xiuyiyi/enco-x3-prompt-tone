import struct, sys, os, hashlib, binascii

def u32(b, o): return struct.unpack_from('<I', b, o)[0]

def digits(b):
    return ''.join(str(x + 48) if x < 10 else chr(x) for x in b)

def cstr(b):
    i = b.find(b'\0')
    return b[:i if i >= 0 else len(b)].decode('utf-8', 'replace')

def parse(path):
    data = open(path, 'rb').read()
    o = 0
    magic = data[:4]
    print('file', os.path.basename(path), 'size', len(data), 'magic', magic)
    o = 4
    proto = data[o]; o += 1
    print('protocolVersion', proto)
    hlen = u32(data, o); o += 4
    print('headerLen', hlen)
    h = data[o:o + hlen]; o += hlen
    pkgType = h[0]
    pkgHash = h[1:33]
    pkgLen = u32(h, 33)
    hashId = h[37]
    productId = u32(h, 38)
    manufacturer = h[42]
    hardVersion = digits(h[43:45])
    sectionCount = h[45]
    print(f'pkgType={pkgType} pkgLen={pkgLen} hashId={hashId} productId={productId} manufacturer={manufacturer} hardVersion={hardVersion} sectionCount={sectionCount}')
    print('pkgHash', pkgHash.hex())
    secs = []
    for i in range(sectionCount):
        slen = u32(data, o); o += 4
        if slen < 104:
            print('bad section len', slen); break
        s = data[o:o + slen]; o += slen
        sid = s[0]
        name = cstr(s[1:33])
        sizeCompress = u32(s, 1 + 32 + 3 + 24)
        sizeRaw = u32(s, 1 + 32 + 3 + 24 + 4)
        offset = u32(s, 1 + 32 + 3 + 24 + 4 + 4 + 32)
        hash = s[1 + 32 + 3 + 24 + 4 + 4:1 + 32 + 3 + 24 + 4 + 4 + 32]
        hashCompress = s[1 + 32 + 3 + 24 + 4 + 4 + 32 + 4:1 + 32 + 3 + 24 + 4 + 4 + 32 + 4 + 32]
        buildTime = cstr(s[1 + 32 + 3:1 + 32 + 3 + 24])
        softVersion = digits(s[1 + 32:1 + 32 + 3])
        secs.append((sid, name, softVersion, buildTime, sizeCompress, sizeRaw, offset, hash, hashCompress))
        print(f'section id={sid} name={name!r} soft={softVersion} build={buildTime!r} sizeCompress={sizeCompress} sizeRaw={sizeRaw} offset={offset}')
        print('   hash', hash.hex())
        print('   hashCompress', hashCompress.hex())
    print('data starts at', o, 'remaining', len(data) - o)
    for sid, name, sv, bt, sc, sr, off, h, hc in secs:
        chunk = data[off:off + sc]
        print(f'--- section {sid} {name} @ {off} len {len(chunk)}')
        print('   first 64:', chunk[:64].hex())
        print('   sha256', hashlib.sha256(chunk).hexdigest()[:32])
        print('   sha256 of compressed match hashCompress?', hashlib.sha256(chunk).hexdigest() == hc.hex())
    if len(sys.argv) > 1:
        pass
    return data, secs

if __name__ == '__main__':
    for p in sys.argv[1:]:
        print('=' * 60)
        parse(p)
