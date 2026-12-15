"""Spike S5, step 2: print records of one type as a tree, guessing which byte fields are messages.
usage: dump.py <folder that holds Index/> <type> [how many] [max depth]"""
import struct, sys
from iwa2 import read_index, fields


def show(buf, depth, maxdepth, indent="  "):
    for num, wt, v in fields(buf):
        if wt == 0:
            print("%s%d: %d" % (indent * depth, num, v))
        elif wt == 5:
            print("%s%d: f32 %g" % (indent * depth, num, struct.unpack("<f", v)[0]))
        elif wt == 1:
            print("%s%d: f64 %g" % (indent * depth, num, struct.unpack("<d", v)[0]))
        else:
            sub = None
            if len(v) > 0 and depth < maxdepth:
                try:
                    sub = fields(v)
                except Exception:
                    sub = None
            text = None
            try:
                t = v.decode("utf-8")
                if t and all(c.isprintable() or c in "\n\t" for c in t):
                    text = t
            except Exception:
                pass
            if text is not None and (sub is None or len(text) > 3):
                print("%s%d: %r" % (indent * depth, num, text[:80]))
            elif sub is not None:
                print("%s%d: {" % (indent * depth, num))
                show(v, depth + 1, maxdepth, indent)
                print("%s}" % (indent * depth))
            else:
                print("%s%d: bytes[%d] %s" % (indent * depth, num, len(v), v[:24].hex()))


if __name__ == "__main__":
    folder, typ = sys.argv[1], int(sys.argv[2])
    count = int(sys.argv[3]) if len(sys.argv) > 3 else 3
    maxdepth = int(sys.argv[4]) if len(sys.argv) > 4 else 6
    n = 0
    for r in read_index(folder):
        if r.type != typ:
            continue
        print("=== %s #%d type %d objrefs %s datarefs %s" % (r.file, r.ident, r.type, r.objrefs, r.datarefs))
        show(r.payload, 1, maxdepth)
        n += 1
        if n >= count:
            break
