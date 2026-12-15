import sys, os, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "s1"))
from iwa import decode_iwa
from iwa2 import varint, fields, get, first
ai = collections.Counter(); mi = collections.Counter(); ids = collections.Counter(); nmsg = collections.Counter(); chunks = collections.Counter()
for root, _, names in os.walk(sys.argv[1]):
    for n in names:
        if not n.endswith(".iwa"): continue
        ch = decode_iwa(open(os.path.join(root, n), "rb").read()); chunks[len(ch) > 1] += 1
        raw = b"".join(ch); pos = 0
        while pos < len(raw):
            ln, pos = varint(raw, pos); info = fields(raw[pos:pos+ln]); pos += ln
            for num, wt, v in info: ai[(num, wt)] += 1
            ids[first(info, 1)] += 1
            ms = get(info, 2); nmsg[len(ms)] += 1
            for m in ms:
                mf = fields(m)
                for num, wt, v in mf: mi[(num, wt)] += 1
                pos += first(mf, 3)
print("archive info fields:", dict(ai)); print("message info fields:", dict(mi))
print("archive ids seen more than once:", sum(1 for v in ids.values() if v > 1), "messages per archive:", dict(nmsg), "files with more than one chunk:", dict(chunks))
