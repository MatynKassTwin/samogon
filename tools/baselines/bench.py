"""GPU time per frame of the baselines (timestamp queries, median of --repeats runs of --frames frames each)."""
import argparse, pathlib, re, subprocess, sys
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
from gpu_baselines import Runner  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True); ap.add_argument("--dxc", required=True)
ap.add_argument("--repeats", type=int, default=3); ap.add_argument("--frames", type=int, default=60)
ap.add_argument("--no-cs", action="store_true")
a = ap.parse_args()

# (label, input w, input h, output w, output h)
CASES = [("720p out, x2   (640x360 -> 1280x720)", 640, 360, 1280, 720),
         ("1080p out, x1.5 (1280x720 -> 1920x1080)", 1280, 720, 1920, 1080),
         ("1080p out, x2   (960x540 -> 1920x1080)", 960, 540, 1920, 1080)]
METHODS = ["bicubic", "lanczos3", "lanczos3_sep", "easu", "fsr1"]
run = Runner(a.dxc)
print("GPU:", run.name)
rng = np.random.default_rng(1)
for label, iw, ih, ow, oh in CASES:
    lr = rng.uniform(0, 255, (ih, iw, 3))
    print(f"\n{label}")
    for m in METHODS:
        runs = [run.bench(m, lr, oh, ow, a.frames)[0] for _ in range(a.repeats)]
        tot = np.array([r.sum() for r in runs]); med = runs[int(np.argsort(tot)[len(tot) // 2])]
        print(f"  {m:13s} median total {np.median(tot):.3f} ms   (runs {', '.join(f'{t:.3f}' for t in tot)}; passes {', '.join(f'{v:.3f}' for v in med)})")
    if a.no_cs:
        continue
    # ChanceScale only does x2: run it at this input size (output 2*input)
    if ow == 2 * iw:
        ts = []
        for _ in range(a.repeats):
            r = subprocess.run([sys.executable, str(ROOT / "tools/chancescale/test_gpu.py"), "--chancelm", a.chancelm, "--model", a.model,
                                "--dxc", a.dxc, "--h", str(ih), "--w", str(iw), "--bench", str(a.frames)], capture_output=True, text=True)
            ts.append(float(re.search(r"total ([\d.]+)", r.stdout).group(1)))
        print(f"  {'chancescale':13s} median total {np.median(ts):.3f} ms   (runs {', '.join(f'{t:.3f}' for t in ts)})")
