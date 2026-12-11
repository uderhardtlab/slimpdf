"""Spike: replace stored SHA-1 digests in Index/Metadata.iwa after media bytes changed.
usage: patch_digests.py <extracted-root> <manifest.tsv: path<TAB>old-sha1-hex>"""
import sys, hashlib
sys.path.insert(0, __file__.rsplit("/", 1)[0])
from iwa import decode_iwa

def varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F; n >>= 7
        if n: out.append(b | 0x80)
        else: out.append(b); return bytes(out)

def literal_chunk(raw):
    n = len(raw) - 1
    if n < 60: tag = bytes([n << 2])
    elif n < 1 << 8: tag = bytes([60 << 2, n])
    elif n < 1 << 16: tag = bytes([61 << 2]) + n.to_bytes(2, "little")
    else: tag = bytes([62 << 2]) + n.to_bytes(3, "little")
    body = varint(len(raw)) + tag + raw
    return b"\x00" + len(body).to_bytes(3, "little") + body

root, manifest = sys.argv[1:]
path = root + "/Index/Metadata.iwa"
chunks = decode_iwa(open(path, "rb").read())
sizes = [len(c) for c in chunks]
raw = bytearray(b"".join(chunks))
for line in open(manifest):
    rel, old = line.rstrip("\n").split("\t")
    new = hashlib.sha1(open(root + "/" + rel, "rb").read()).digest()
    old = bytes.fromhex(old)
    assert raw.count(old) == 1, (rel, raw.count(old))
    i = raw.find(old); raw[i:i+20] = new
    print("patched", rel.split("/")[-1][:40])
out = bytearray(); pos = 0
for s in sizes:
    out += literal_chunk(bytes(raw[pos:pos+s])); pos += s
open(path, "wb").write(out)
assert b"".join(decode_iwa(bytes(out))) == bytes(raw)
print("Metadata.iwa rewritten:", len(out), "bytes")
