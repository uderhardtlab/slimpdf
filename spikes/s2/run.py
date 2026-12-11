"""Spike S2: compare movie encoders on real clips. Writes results.tsv in the current folder."""
import subprocess, sys, time, os, json, re
FF = "/opt/homebrew/bin/ffmpeg"; FP = "/opt/homebrew/bin/ffprobe"
LEVELS = {"gentle": dict(cap=None, x264=18, x265=20, vt=70),
          "balanced": dict(cap=1920, x264=21, x265=23, vt=60),
          "strong": dict(cap=1280, x264=24, x265=26, vt=50)}

def probe(f):
    j = json.loads(subprocess.check_output([FP, "-v", "error", "-select_streams", "v:0", "-show_entries",
        "stream=width,height", "-of", "json", f]))
    s = j["streams"][0]; return s["width"], s["height"]

def target(w, h, cap):
    if cap is None or max(w, h) <= cap: return w - w % 2, h - h % 2
    k = cap / max(w, h)
    tw, th = round(w * k), round(h * k)
    return tw - tw % 2, th - th % 2

def ssim(enc, src, w, h):
    stats = enc + ".ssim"
    subprocess.run([FF, "-v", "error", "-i", enc, "-i", src, "-lavfi",
        f"[1:v]scale={w}:{h}:flags=lanczos,format=yuv420p[ref];[0:v]format=yuv420p[e];[e][ref]ssim=stats_file={stats}",
        "-f", "null", "-"], check=True)
    alls, ys = [], []
    for line in open(stats):
        m = re.search(r"Y:([\d.]+).*All:([\d.]+)", line)
        ys.append(float(m.group(1))); alls.append(float(m.group(2)))
    ys.sort(); alls.sort()
    p5 = lambda v: v[max(0, int(len(v) * 0.05) - 1)] if len(v) > 20 else v[0]
    return sum(alls) / len(alls), p5(alls), sum(ys) / len(ys), p5(ys)

rows = []
for clip in sys.argv[1:]:
    w, h = probe(clip); src_bytes = os.path.getsize(clip)
    for lname, L in LEVELS.items():
        tw, th = target(w, h, L["cap"])
        vf = ["-vf", f"scale={tw}:{th}:flags=lanczos"] if (tw, th) != (w, h) else []
        encs = {
          "x264": ["-c:v", "libx264", "-preset", "slow", "-crf", str(L["x264"]), "-pix_fmt", "yuv420p"],
          "x265": ["-c:v", "libx265", "-preset", "medium", "-crf", str(L["x265"]), "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-x265-params", "log-level=error"],
          "vt": ["-c:v", "hevc_videotoolbox", "-q:v", str(L["vt"]), "-tag:v", "hvc1", "-pix_fmt", "yuv420p"],
        }
        for ename, eargs in encs.items():
            out = f"{os.path.splitext(clip)[0]}.{lname}.{ename}.mp4"
            t0 = time.time()
            subprocess.run([FF, "-v", "error", "-y", "-i", clip, "-map", "0:v:0", "-an", *vf, *eargs,
                            "-movflags", "+faststart", out], check=True)
            dt = time.time() - t0
            a_mean, a_p5, y_mean, y_p5 = ssim(out, clip, tw, th)
            row = (clip, lname, ename, f"{tw}x{th}", os.path.getsize(out), round(100 * os.path.getsize(out) / src_bytes, 1),
                   round(dt, 1), round(a_mean, 4), round(a_p5, 4), round(y_mean, 4), round(y_p5, 4))
            rows.append(row); print("\t".join(map(str, row)), flush=True)
with open("results.tsv", "w") as f:
    f.write("clip\tlevel\tenc\tsize\tbytes\tpct_of_src\tsecs\tall_mean\tall_p5\ty_mean\ty_p5\n")
    for r in rows: f.write("\t".join(map(str, r)) + "\n")
