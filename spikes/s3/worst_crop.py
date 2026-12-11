"""Spike: find the window where two renders differ most and save a side-by-side crop (orig | new), 2x zoom."""
import sys
import numpy as np
from PIL import Image
a = Image.open(sys.argv[1]).convert("RGB"); b = Image.open(sys.argv[2]).convert("RGB")
out = sys.argv[3]; W = int(sys.argv[4]) if len(sys.argv) > 4 else 320
A = np.asarray(a, dtype=np.float32); B = np.asarray(b, dtype=np.float32)
d = np.abs(A - B).mean(axis=2)
# block-mean of abs difference
h, w = d.shape; s = 16
db = d[:h - h % s, :w - w % s].reshape(h // s, s, w // s, s).mean(axis=(1, 3))
k = W // s
best = None
for y in range(0, db.shape[0] - k + 1, 2):
    for x in range(0, db.shape[1] - k + 1, 2):
        v = db[y:y + k, x:x + k].mean()
        if best is None or v > best[0]: best = (v, x * s, y * s)
v, x, y = best
ca = a.crop((x, y, x + W, y + W)).resize((W * 2, W * 2), Image.NEAREST)
cb = b.crop((x, y, x + W, y + W)).resize((W * 2, W * 2), Image.NEAREST)
im = Image.new("RGB", (W * 4 + 8, W * 2), "white"); im.paste(ca, (0, 0)); im.paste(cb, (W * 2 + 8, 0)); im.save(out)
print(out, "worst window at", (x, y), "mean abs diff %.2f" % v, "| whole-page mean abs diff %.3f" % d.mean(), "max %.0f" % d.max())
