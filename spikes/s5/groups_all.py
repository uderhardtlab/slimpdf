import sys, os, math, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from iwa2 import read_index, fields, get, first, f32
recs = read_index(sys.argv[1])
by = {}
for r in recs: by.setdefault(r.ident, r)
def sz(b):
    fs = fields(b); return (f32(first(fs,1)), f32(first(fs,2)))
DEPTH = {3005: 1, 3006: 1, 3007: 1, 3008: 1, 3004: 1, 2011: 2, 3009: 2}
def geo(r):
    b = r.payload
    for _ in range(DEPTH.get(r.type, 1)):
        b = first(fields(b), 1)
        if b is None: return None
    d = fields(b); g1 = first(d, 1)
    if g1 is None: return None
    g = fields(g1)
    p, s = first(g, 1), first(g, 2)
    if p is None or s is None: return None
    try:
        return sz(p), sz(s), f32(first(g,4) or b"\0\0\0\0"), first(g, 3)
    except Exception:
        return None
ok = bad = skipped = 0
flags = collections.Counter(); ctypes = collections.Counter()
worst = []
for r in recs:
    if r.type != 3008: continue
    gg = geo(r)
    kids = [first(fields(c), 1) for c in get(fields(r.payload), 2)]
    x0 = y0 = 1e18; x1 = y1 = -1e18; good = True
    for k in kids:
        kr = by.get(k)
        if kr is None: good = False; break
        ctypes[kr.type] += 1
        kg = geo(kr)
        if kg is None: good = False; break
        (px, py), (w, h), ang, fl = kg
        flags[fl] += 1
        a = math.radians(ang)
        bw = abs(w * math.cos(a)) + abs(h * math.sin(a)); bh = abs(w * math.sin(a)) + abs(h * math.cos(a))
        cx, cy = px + w / 2, py + h / 2
        x0 = min(x0, cx - bw / 2); x1 = max(x1, cx + bw / 2); y0 = min(y0, cy - bh / 2); y1 = max(y1, cy + bh / 2)
    if not good or not kids: skipped += 1; continue
    bw, bh = x1 - x0, y1 - y0
    gw, gh = gg[1]
    rel = max(abs(bw - gw) / max(gw, 1), abs(bh - gh) / max(gh, 1))
    if rel < 0.02 and abs(x0) < max(2, 0.02 * gw) and abs(y0) < max(2, 0.02 * gh): ok += 1
    else:
        bad += 1; worst.append((round(rel, 3), r.ident, (round(gw), round(gh)), (round(bw), round(bh)), (round(x0), round(y0)), [by[k].type for k in kids]))
print("groups whose size equals the box around their children:", ok, "differs:", bad, "skipped:", skipped)
print("child types:", dict(ctypes), "geometry flags:", dict(flags))
for w in sorted(worst, reverse=True)[:12]: print("  ", w)
# slides: which types are the roots, template or not
roots = collections.Counter()
for r in recs:
    if r.type in (3005, 3007):
        cur = r
        while True:
            d = fields(first(fields(cur.payload), 1)); p = first(d, 2)
            if p is None: roots[("none", cur.type)] += 1; break
            nxt = by.get(first(fields(p), 1))
            if nxt is None: roots[("missing", 0)] += 1; break
            if nxt.type not in (3008,): roots[(nxt.type, nxt.file.split("-")[0].replace(".iwa", ""))] += 1; break
            cur = nxt
print("roots of pictures and movies:", dict(roots))
