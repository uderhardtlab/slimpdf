import sys, os
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from iwa2 import read_index, fields, get, first, f32
from dump import show
recs = read_index(sys.argv[1]); want = sys.argv[2]; limit = int(sys.argv[3]) if len(sys.argv) > 3 else 5
by = {}
for r in recs: by.setdefault(r.ident, r)
n = 0
for r in recs:
    if r.type != 8: continue
    fs = fields(r.payload)
    a = first(fs, 4)
    eff = ""
    if a and first(fields(a), 18): eff = (first(fields(first(fields(a), 18)), 2) or b"").decode()
    if want not in eff: continue
    t = first(fields(first(fs, 1)), 1)
    print("=== build", r.ident, "in", r.file, "target", t, "type", by[t].type if t in by else None)
    show(r.payload, 1, 6)
    n += 1
    if n >= limit: break
