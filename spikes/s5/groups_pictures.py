import sys, os, math, collections
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from iwa2 import read_index, fields, get, first, f32
recs = read_index(sys.argv[1])
by = {}
for r in recs: by.setdefault(r.ident, r)
def sz(b):
    fs = fields(b); return (f32(first(fs,1)), f32(first(fs,2)))
def geo(r):
    d = fields(first(fields(r.payload), 1)); g = fields(first(d, 1))
    return sz(first(g,1)), sz(first(g,2)), f32(first(g,4) or b"\0\0\0\0"), first(g, 3)
ok = bad = skipped = 0; worst = []
for r in recs:
    if r.type != 3008: continue
    gg = geo(r)
    kids = [by.get(first(fields(c), 1)) for c in get(fields(r.payload), 2)]
    if not kids or any(k is None or k.type not in (3005, 3007, 3008) for k in kids): skipped += 1; continue
    x0 = y0 = 1e18; x1 = y1 = -1e18; rot = False
    for k in kids:
        (px, py), (w, h), ang, fl = geo(k)
        if abs(ang) > 0.01 and abs(abs(ang) - 180) > 0.01: rot = True
        if k.type == 3005 and first(fields(k.payload), 5):
            m = by[first(fields(first(fields(k.payload), 5)), 1)]
            (mx, my), (mw, mh), mang, _ = geo(m)
            if abs(mang) > 0.01: rot = True
            if abs(abs(ang) - 180) < 0.01: mx, my = w - mx - mw, h - my - mh
            px, py, w, h = px + mx, py + my, mw, mh
        x0 = min(x0, px); x1 = max(x1, px + w); y0 = min(y0, py); y1 = max(y1, py + h)
    if rot: skipped += 1; continue
    gw, gh = gg[1]
    rel = max(abs((x1 - x0) - gw) / max(gw, 1), abs((y1 - y0) - gh) / max(gh, 1))
    if rel < 0.02: ok += 1
    else: bad += 1; worst.append((round(rel, 3), r.ident, r.file, (round(gw), round(gh)), (round(x1 - x0), round(y1 - y0)), (round(x0), round(y0)), [k.type for k in kids]))
print("picture-only groups: size equals box of visible children:", ok, "differs:", bad, "skipped (shapes inside or rotated):", skipped)
for w in sorted(worst, reverse=True)[:10]: print("  ", w)
