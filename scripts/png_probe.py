import zlib, struct, sys

def load(path):
    data = open(path, 'rb').read()
    assert data[:8] == b'\x89PNG\r\n\x1a\n'
    pos = 8
    w = h = bd = ct = None
    idat = b''
    plte = None
    while pos < len(data):
        ln = struct.unpack('>I', data[pos:pos+4])[0]
        typ = data[pos+4:pos+8]
        chunk = data[pos+8:pos+8+ln]
        pos += 12 + ln
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', chunk[:10])
        elif typ == b'IDAT':
            idat += chunk
        elif typ == b'PLTE':
            plte = chunk
        elif typ == b'IEND':
            break
    raw = zlib.decompress(idat)
    bpp = {0:1, 2:3, 3:1, 4:2, 6:4}[ct]
    stride = w * bpp
    out = bytearray(h * stride)
    prev = bytearray(stride)
    p = 0
    for y in range(h):
        f = raw[p]; p += 1
        line = bytearray(raw[p:p+stride]); p += stride
        if f == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i-bpp]) & 0xFF
        elif f == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif f == 3:
            for i in range(stride):
                a = line[i-bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif f == 4:
            for i in range(stride):
                a = line[i-bpp] if i >= bpp else 0
                c = prev[i-bpp] if i >= bpp else 0
                b = prev[i]
                pp = a + b - c
                pa, pb, pc = abs(pp-a), abs(pp-b), abs(pp-c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xFF
        out[y*stride:(y+1)*stride] = line
        prev = line
    def px(x, y):
        o = y*stride + x*bpp
        if ct == 3:
            i = out[o]*3
            return (plte[i], plte[i+1], plte[i+2])
        if ct == 2:
            return (out[o], out[o+1], out[o+2])
        if ct == 6:
            return (out[o], out[o+1], out[o+2])
        if ct == 0:
            return (out[o], out[o], out[o])
        return (out[o], out[o], out[o])
    return w, h, px

if __name__ == "__main__":
    w, h, px = load(sys.argv[1])
    print('size', w, h)
    for y in [int(v) for v in sys.argv[2].split(',')]:
        parts = []
        for x in [4, 20, 60, 120, 180, 235, 250, 258, 262, 300, 500, 700]:
            if x < w and y < h:
                parts.append('%d:%02X%02X%02X' % ((x,) + px(x, y)))
        print(y, ' '.join(parts))
