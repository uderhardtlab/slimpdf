"""Spike S5, step 3: tie every data file to the drawables that show it, and work out shown sizes.
usage: analyze.py <folder that holds Index/> <folder that holds Data/> [cap, default 2880]"""
import collections, os, subprocess, sys
from iwa2 import read_index, fields, get, first, f32

index, data_folder = sys.argv[1], sys.argv[2]
cap = float(sys.argv[3]) if len(sys.argv) > 3 else 2880.0
recs = read_index(index)
by_id = collections.defaultdict(list)
for r in recs:
    by_id[r.ident].append(r)


def size_of(b):
    fs = fields(b)
    return f32(first(fs, 1)), f32(first(fs, 2))


def ref(b):
    return first(fields(b), 1)


def drawable(payload):
    """(position, size, angle, parent id) of the drawable in field 1, or None."""
    d = first(fields(payload), 1)
    if d is None: return None
    df = fields(d)
    g = first(df, 1)
    if g is None: return None
    gf = fields(g)
    pos, size = first(gf, 1), first(gf, 2)
    if size is None: return None
    parent = first(df, 2)
    angle = first(gf, 4)
    return (size_of(pos) if pos else None, size_of(size), f32(angle) if angle else 0.0, ref(parent) if parent else None)


# Slide size.
show = [r for r in recs if r.type == 2][0]
slide = size_of(first(fields(show.payload), 4))
ppp = cap / max(slide)
print("slide size", slide, "pixels per point at cap %g: %.4f" % (cap, ppp))

# The package's list of data files.
meta = [r for r in recs if r.type == 11006][0]
datas = {}
for d in get(fields(meta.payload), 4):
    df = fields(d)
    datas[first(df, 1)] = (first(df, 4) or first(df, 3)).decode()
print("data files listed:", len(datas), "on disk:", len(os.listdir(data_folder)))
missing = [n for n in datas.values() if not os.path.exists(os.path.join(data_folder, n))]
print("listed but not on disk:", len(missing), missing[:5])

# Who uses each data file?
users = collections.defaultdict(list)
for r in recs:
    for d in r.datarefs:
        users[d].append(r)
print("data ids used:", len(users), "listed but unused:", len(set(datas) - set(users)), "used but unlisted:", len(set(users) - set(datas)))

# Cross-check the header's data refs against the fields we believe hold them.
IMG_FIELDS = {11: "data", 12: "thumb", 13: "original", 14: "adjusted", 15: "adjusted-thumb", 16: "enhanced", 17: "?17"}
MOV_FIELDS = {14: "movie", 15: "poster", 16: "audio-only"}
mismatch = 0
role = {}        # (record ident, data id) -> role name
for r in recs:
    if r.type not in (3005, 3007): continue
    fs = fields(r.payload)
    found = {}
    for n, wt, v in fs:
        if wt == 2 and n != 1 and n != 19 and len(v) <= 12:
            try:
                sub = fields(v)
            except Exception:
                continue
            if len(sub) == 1 and sub[0][0] == 1 and sub[0][1] == 0 and sub[0][2] in datas and sub[0][2] in r.datarefs:
                found[sub[0][2]] = n
    if set(found) != set(r.datarefs):
        mismatch += 1
        print("  header/field mismatch in", r, sorted(found.items()), r.datarefs)
    table = IMG_FIELDS if r.type == 3005 else MOV_FIELDS
    for d, n in found.items():
        role[(r.ident, d)] = table.get(n, "field%d" % n)
print("records whose header refs differ from the reference fields:", mismatch)
print("roles:", collections.Counter((by_id[i][0].type, v) for (i, d), v in role.items()))

# Parent chains.
chain_types = collections.Counter()
def chain(r):
    out = []
    cur = r
    for _ in range(50):
        d = drawable(cur.payload) if cur.type in (3005, 3006, 3007, 3008) or cur.type in DRAWABLES else None
        if d is None or d[3] is None: break
        nxt = by_id.get(d[3])
        if not nxt: out.append(-1); break
        cur = nxt[0]
        out.append(cur.type)
    return out
DRAWABLES = set()
for r in recs:
    if r.type in (3005, 3007):
        chain_types[tuple(chain(r))] += 1
print("parent chains of pictures and movies:", sorted(chain_types.items(), key=lambda kv: -kv[1]))

# Masks: which drawable does each mask belong to, and does the picture point back at it?
mask_parent = collections.Counter()
for r in recs:
    if r.type == 3006:
        d = drawable(r.payload)
        p = by_id.get(d[3], [None])[0]
        mask_parent[p.type if p else None] += 1
print("mask parents:", dict(mask_parent))
img_fields = collections.Counter()
for r in recs:
    if r.type == 3005:
        for n, wt, v in fields(r.payload):
            img_fields[n] += 1
print("picture fields seen:", sorted(img_fields.items()))
mov_fields = collections.Counter()
for r in recs:
    if r.type == 3007:
        for n, wt, v in fields(r.payload):
            mov_fields[n] += 1
print("movie fields seen:", sorted(mov_fields.items()))

# Builds.
build_kinds = collections.Counter()
build_targets = collections.defaultdict(list)
for r in recs:
    if r.type != 8: continue
    fs = fields(r.payload)
    target = ref(first(fs, 1))
    attrs = first(fs, 4)
    kind = effect = None
    extra = []
    if attrs:
        af = fields(attrs)
        a18 = first(af, 18)
        if a18:
            bf = fields(a18)
            kind = (first(bf, 1) or b"").decode(); effect = (first(bf, 2) or b"").decode()
            extra = sorted(n for n, _, _ in bf)
    build_kinds[(kind, effect)] += 1
    build_targets[target].append((kind, effect, extra))
print("builds:", sorted(build_kinds.items(), key=lambda kv: -kv[1]))
tt = collections.Counter()
for t in build_targets:
    p = by_id.get(t, [None])[0]
    tt[p.type if p else None] += 1
print("build target types:", dict(tt))

# Pixel sizes of the files, from sips (pictures) and ffprobe (movies) where cheap: here just the natural size the deck records.
def natural(r):
    fs = fields(r.payload)
    n = first(fs, 9 if r.type == 3005 else 21)
    return size_of(n) if n else None

# For every data file: all uses, shown size, and what it would be scaled to.
rows = []
unknown_users = collections.Counter()
for d, name in sorted(datas.items(), key=lambda kv: -os.path.getsize(os.path.join(data_folder, kv[1])) if os.path.exists(os.path.join(data_folder, kv[1])) else 0):
    us = users.get(d, [])
    path = os.path.join(data_folder, name)
    size = os.path.getsize(path) if os.path.exists(path) else 0
    types = sorted({u.type for u in us})
    need = None; ok = bool(us); nat = None; aspect_bad = False; roles = set()
    for u in us:
        if u.type not in (3005, 3007):
            ok = False; unknown_users[u.type] += 1; continue
        roles.add(role.get((u.ident, d)))
        g = drawable(u.payload)
        if g is None: ok = False; continue
        w, h = g[1]
        n = natural(u)
        if n: nat = n
        if n and n[0] > 0 and n[1] > 0 and role.get((u.ident, d)) in ("data", "movie"):
            if abs((w / h) / (n[0] / n[1]) - 1) > 0.02: aspect_bad = True
        need = (max(need[0], w), max(need[1], h)) if need else (w, h)
    rows.append((size, name, types, len(us), need, nat, ok, aspect_bad, sorted(x or "?" for x in roles)))
print("users of unknown type:", dict(unknown_users))
total = sum(r[0] for r in rows)
print("total bytes in listed data: %.1f MB" % (total / 1e6))
print("%-46s %8s %-12s %3s %-19s %-13s %-7s %s" % ("file", "MB", "users", "n", "shown (pt)", "natural", "px@cap", "notes"))
for size, name, types, n, need, nat, ok, bad, roles in rows[:60]:
    shown = "%.0fx%.0f" % need if need else "-"
    px = "%.0f" % (max(need) * ppp) if need else "-"
    print("%-46s %8.1f %-12s %3d %-19s %-13s %-7s %s%s%s" % (name[:46], size / 1e6, ",".join(map(str, types)), n, shown,
          "%.0fx%.0f" % nat if nat else "-", px, "" if ok else "FALLBACK ", "ASPECT " if bad else "", ",".join(roles)))
sized = sum(r[0] for r in rows if r[6]); fb = sum(r[0] for r in rows if not r[6])
print("bytes with all uses understood: %.1f MB, fallback: %.1f MB, aspect mismatch: %d files" % (sized / 1e6, fb / 1e6, sum(1 for r in rows if r[7])))
