"""Spike S5, step 4: does the geometry we read match what Keynote draws?

For every picture on a slide, work out where it should be (sum of the positions up the parent chain,
no scaling by groups, cut by its mask) and compare that region of Keynote's own export of the slide with
the picture file resized to the size we read. Then try the same picture a little larger, smaller and
shifted. If the size and place we read give the best match, the reading is right.

Also tests the other idea for groups ("a group stretches its children to its own size") on the groups
whose stored size differs from the box around their children.

usage: verify_geometry.py <folder with Index/> <folder with Data/> <folder of exports 001.png ...> [all|shown]
  all   = one export per slide, skipped slides included (pages of Keynote's PDF export)
  shown = one export per slide that is not skipped (Keynote's slide image export)
Needs numpy and PIL (spike only; the app uses neither)."""
import collections, os, subprocess, sys, tempfile
import numpy as np
from PIL import Image
from iwa2 import read_index, fields, get, first, f32

Image.MAX_IMAGE_PIXELS = None
index, data, exports = sys.argv[1:4]
mode = sys.argv[4] if len(sys.argv) > 4 else "all"
recs = read_index(index)
by = {}
for r in recs:
    by.setdefault(r.ident, r)


def sz(b):
    fs = fields(b)
    return f32(first(fs, 1)), f32(first(fs, 2))


def ref(b):
    return first(fields(b), 1)


def geo(r):
    d = fields(first(fields(r.payload), 1))
    g = fields(first(d, 1))
    parent = first(d, 2)
    return sz(first(g, 1)), sz(first(g, 2)), f32(first(g, 4) or b"\0\0\0\0"), first(g, 3) or 0, ref(parent) if parent else None


show = [r for r in recs if r.type == 2][0]
sf = fields(show.payload)
slide_size = sz(first(sf, 4))
nodes = [by[ref(x)] for x in get(fields(first(sf, 3)), 2)]
if mode == "shown":
    nodes = [n for n in nodes if not first(fields(n.payload), 4)]      # field 4: the slide is skipped
n_exports = len([f for f in os.listdir(exports) if f.endswith(".png")])
print("slides:", len(nodes), "exports:", n_exports)
assert len(nodes) == n_exports
export_of = {ref(first(fields(n.payload), 2)): i + 1 for i, n in enumerate(nodes)}

meta = [r for r in recs if r.type == 11006][0]
names = {}
for d in get(fields(meta.payload), 4):
    df = fields(d)
    names[first(df, 1)] = (first(df, 4) or first(df, 3)).decode()


def load(path):
    try:
        im = Image.open(path)
        im.load()
        if im.mode not in ("RGB", "RGBA", "L", "LA"):
            raise ValueError(im.mode)
    except Exception:
        tmp = tempfile.mktemp(suffix=".png")
        subprocess.run(["sips", "-s", "format", "png", path, "--out", tmp], capture_output=True)
        im = Image.open(tmp); im.load(); os.unlink(tmp)
    alpha = im.getchannel("A") if im.mode in ("RGBA", "LA") else None
    return im.convert("L"), alpha


pics = {}
def picture(path):
    if path not in pics:
        pics[path] = load(path)
    return pics[path]


cache = {}
def export(i):
    if i not in cache:
        cache.clear()
        cache[i] = Image.open(os.path.join(exports, "%03d.png" % i)).convert("L")
    return cache[i]


def score(path, slide_id, rect, visible):
    """Correlation between the export and the picture drawn into `rect`, over `visible` (both in slide points)."""
    x, y, w, h = rect
    vx0, vy0, vx1, vy1 = visible
    vx0, vy0 = max(vx0, 0, x), max(vy0, 0, y); vx1, vy1 = min(vx1, slide_size[0], x + w), min(vy1, slide_size[1], y + h)
    if vx1 - vx0 < 24 or vy1 - vy0 < 24:
        return None
    pic, alpha = picture(path)
    ex = export(export_of[slide_id])
    k = ex.size[0] / slide_size[0]
    out = (max(8, round((vx1 - vx0) * k)), max(8, round((vy1 - vy0) * k)))
    out = (min(out[0], 700), min(out[1], 700))          # compare at a modest size: enough to see place and scale
    box = ((vx0 - x) / w * pic.size[0], (vy0 - y) / h * pic.size[1], (vx1 - x) / w * pic.size[0], (vy1 - y) / h * pic.size[1])
    a = np.asarray(pic.resize(out, Image.BILINEAR, box=box), dtype=np.float64)
    e = ex.crop((round(vx0 * k), round(vy0 * k), round(vx1 * k), round(vy1 * k))).resize(out, Image.BILINEAR)
    b = np.asarray(e, dtype=np.float64)
    keep = np.ones(a.shape, dtype=bool)
    if alpha is not None:
        keep = np.asarray(alpha.resize(out, Image.BILINEAR, box=box)) > 250
    if keep.sum() < 200 or a[keep].std() < 2 or b[keep].std() < 1e-9:
        return None
    return float(np.corrcoef(a[keep], b[keep])[0, 1])


def variants(rect):
    x, y, w, h = rect
    out = {}
    for s in (0.85, 0.93, 1.08, 1.18):
        out["size x%.2f" % s] = (x + w * (1 - s) / 2, y + h * (1 - s) / 2, w * s, h * s)
    d = max(6.0, 0.04 * max(w, h))
    out["right"] = (x + d, y, w, h); out["left"] = (x - d, y, w, h); out["down"] = (x, y + d, w, h); out["up"] = (x, y - d, w, h)
    return out


# The box around a group's children as they are seen (a masked picture counts as its mask).
def visible_box(r):
    (px, py), (w, h), ang, flags, parent = geo(r)
    if r.type == 3005 and first(fields(r.payload), 5):
        (mx, my), (mw, mh), _, _, _ = geo(by[ref(first(fields(r.payload), 5))])
        return px + mx, py + my, mw, mh
    return px, py, w, h


stretch = {}        # group id -> (sx, sy, x0, y0) under the idea that a group stretches its children to its own size
for r in recs:
    if r.type != 3008:
        continue
    kids = [by.get(ref(c)) for c in get(fields(r.payload), 2)]
    if not kids or any(k is None or k.type not in (3005, 3007, 3008) for k in kids):
        continue
    boxes = [visible_box(k) for k in kids]
    x0 = min(b[0] for b in boxes); y0 = min(b[1] for b in boxes)
    x1 = max(b[0] + b[2] for b in boxes); y1 = max(b[1] + b[3] for b in boxes)
    gw, gh = geo(r)[1]
    if max(abs((x1 - x0) - gw) / max(gw, 1), abs((y1 - y0) - gh) / max(gh, 1)) >= 0.02:
        stretch[r.ident] = (gw / (x1 - x0), gh / (y1 - y0), x0, y0)
print("picture-only groups whose size differs from the box around their children:", len(stretch))

results = []
alt = []
skipped = collections.Counter()
for r in recs:
    if r.type != 3005:
        continue
    fs = fields(r.payload)
    (px, py), (w, h), ang, flags, parent = geo(r)
    depth = 0; turned = abs(ang) > 0.01 or bool(flags & 12)
    x, y = px, py
    cur = parent
    in_stretch = by[parent].type == 3008 and parent in stretch if parent in by else False
    while cur is not None and by[cur].type == 3008:
        (gx, gy), _, gang, gflags, gparent = geo(by[cur])
        x += gx; y += gy; depth += 1
        turned |= abs(gang) > 0.01 or bool(gflags & 12)
        cur = gparent
    if cur is None or by[cur].type != 5 or cur not in export_of:
        skipped["not on an exported slide"] += 1; continue
    if turned:
        skipped["rotated or flipped"] += 1; continue
    visible = (x, y, x + w, y + h)
    m = first(fs, 5)
    if m:
        (mx, my), (mw, mh), mang, _, _ = geo(by[ref(m)])
        if abs(mang) > 0.01:
            skipped["rotated mask"] += 1; continue
        visible = (x + mx, y + my, x + mx + mw, y + my + mh)
    path = os.path.join(data, names[ref(first(fs, 11))])
    if not os.path.exists(path):
        skipped["file missing"] += 1; continue
    try:
        c = score(path, cur, (x, y, w, h), visible)
    except Exception as e:
        skipped["unreadable: %s" % type(e).__name__] += 1; continue
    if c is None:
        skipped["flat, tiny or off the slide"] += 1; continue
    others = {k: score(path, cur, v, visible) for k, v in variants((x, y, w, h)).items()}
    best_other = max((v for v in others.values() if v is not None), default=-1)
    results.append((c, c - best_other, depth, bool(m), export_of[cur], names[ref(first(fs, 11))][:40], "%.0fx%.0f at %.0f,%.0f" % (w, h, x, y), r.ident))
    if in_stretch:
        sx, sy, bx0, by0 = stretch[parent]
        gx0, gy0 = x - px, y - py                       # the group's own origin on the slide
        nx, ny = gx0 + (px - bx0) * sx, gy0 + (py - by0) * sy
        nrect = (nx, ny, w * sx, h * sy)
        nvis = nrect
        if m:
            nvis = (nx + mx * sx, ny + my * sy, nx + (mx + mw) * sx, ny + (my + mh) * sy)
            nvis = (nvis[0], nvis[1], nvis[2], nvis[3])
        c2 = score(path, cur, nrect, nvis)
        alt.append((names[ref(first(fs, 11))][:40], export_of[cur], round(c, 3), None if c2 is None else round(c2, 3), "stretch %.2f x %.2f" % (sx, sy)))

print("skipped:", dict(skipped))
print("compared:", len(results))
clear = [x for x in results if x[0] >= 0.5]
print("pictures that are clearly visible in the export (correlation at least 0.5):", len(clear))
print("  of these, the size and place we read match best:", sum(1 for x in clear if x[1] > 0), " a variant matches better:", sum(1 for x in clear if x[1] <= 0))
print("  by group depth (best / all):", {d: (sum(1 for x in clear if x[2] == d and x[1] > 0), sum(1 for x in clear if x[2] == d)) for d in sorted({x[2] for x in clear})})
print("  masked (best / all):", (sum(1 for x in clear if x[3] and x[1] > 0), sum(1 for x in clear if x[3])))
print("clearly visible, but a variant matches better:")
for x in sorted((x for x in clear if x[1] <= 0), key=lambda x: x[1]):
    print("   corr %.3f margin %+.3f depth %d masked %d export %03d %-40s %s #%d" % x)
print("not clearly visible (hidden behind something, recoloured, or wrong):", len(results) - len(clear))
for x in sorted(x for x in results if x[0] < 0.5)[:40]:
    print("   corr %.3f margin %+.3f depth %d masked %d export %03d %-40s %s #%d" % x)
print("children of groups whose size differs from their children's box: as read / if the group stretched them")
for a in alt:
    print("   %-40s export %03d  as read %s  stretched %s  (%s)" % a)
