"""Spike helper: decode Keynote .iwa files (Snappy chunks, custom framing) to raw bytes."""
import sys, hashlib

def snappy_decompress(buf):
    pos = 0; n = 0; shift = 0
    while True:
        b = buf[pos]; pos += 1
        n |= (b & 0x7F) << shift
        if not b & 0x80: break
        shift += 7
    out = bytearray()
    while pos < len(buf):
        tag = buf[pos]; pos += 1
        t = tag & 3
        if t == 0:
            ln = tag >> 2
            if ln >= 60:
                nb = ln - 59
                ln = int.from_bytes(buf[pos:pos+nb], "little"); pos += nb
            ln += 1
            out += buf[pos:pos+ln]; pos += ln
        else:
            if t == 1:
                ln = ((tag >> 2) & 7) + 4
                off = ((tag >> 5) << 8) | buf[pos]; pos += 1
            elif t == 2:
                ln = (tag >> 2) + 1
                off = int.from_bytes(buf[pos:pos+2], "little"); pos += 2
            else:
                ln = (tag >> 2) + 1
                off = int.from_bytes(buf[pos:pos+4], "little"); pos += 4
            start = len(out) - off
            for i in range(ln):
                out.append(out[start + i])
    assert len(out) == n, (len(out), n)
    return bytes(out)

def decode_iwa(data):
    pos = 0; chunks = []
    while pos < len(data):
        assert data[pos] == 0, "unexpected chunk type %d" % data[pos]
        ln = int.from_bytes(data[pos+1:pos+4], "little"); pos += 4
        chunks.append(snappy_decompress(data[pos:pos+ln])); pos += ln
    return chunks

if __name__ == "__main__":
    iwa, *files = sys.argv[1:]
    chunks = decode_iwa(open(iwa, "rb").read())
    raw = b"".join(chunks)
    print("chunks:", len(chunks), "raw bytes:", len(raw), "chunk sizes (first 5):", [len(c) for c in chunks[:5]])
    for f in files:
        d = open(f, "rb").read()
        sha = hashlib.sha1(d).digest()
        name = f.split("/")[-1].encode()
        print(f.split("/")[-1][:50], "| sha1 hits:", raw.count(sha), "| name hits:", raw.count(name), "| size varint?", len(d))
        i = raw.find(sha)
        if i >= 0:
            print("   context:", raw[max(0, i-8):i].hex(), "[sha1]", raw[i+20:i+90])
