"""GPU PSNR check of V2-FAST: frames 15/40/55 from recipes/frames and the held-out scene seed 7 frames (gen/te.npz of exp.py).
python eval_frames.py <ChanceLM src> <model.npz> <frames dir> <te.npz> [--ft 3]"""
import subprocess, sys, pathlib, re, tempfile
import numpy as np
T = pathlib.Path(__file__).resolve().parents[1] / "test_d3d_v2fast.py"
CL, MODEL, FR, TE = sys.argv[1:5]; ft = sys.argv[6] if len(sys.argv) > 6 else "3"
sys.path.insert(0, CL)
from chancelm.upscale import downscale
tmp = pathlib.Path(tempfile.mkdtemp())
jobs = [(f"frame {k}", f"{FR}/lr{k}.npy", f"{FR}/truth{k}.npy") for k in (15, 40, 55)]
te = np.load(TE)["clean"].astype(np.float64)
for i, f in enumerate(te):
    np.save(tmp / f"lr{i}.npy", downscale(f)); np.save(tmp / f"tr{i}.npy", f)
    jobs.append((f"te{i}", str(tmp / f"lr{i}.npy"), str(tmp / f"tr{i}.npy")))
rows = []
for name, lr, tr in jobs:
    r = subprocess.run([sys.executable, "-P", str(T), "--chancelm", CL, "--model", MODEL, "--ft", ft, "--input", lr, "--truth", tr], capture_output=True, text=True)
    d = re.search(r"matching numpy reference: mean abs diff ([\d.]+)", r.stdout); p = re.search(r"GPU ([\d.]+) dB, Lanczos ([\d.]+) dB", r.stdout)
    rows.append((name, float(d.group(1)), float(p.group(1)), float(p.group(2)))); print(rows[-1], flush=True)
rows = np.array([r[1:] for r in rows])
print("recipe frames 15/40/55: mean diff %.5f, GPU %.3f dB, Lanczos %.3f dB, gain %+.3f" % (rows[:3, 0].mean(), rows[:3, 1].mean(), rows[:3, 2].mean(), (rows[:3, 1] - rows[:3, 2]).mean()))
print("held-out seed 7 (%d frames): max diff %.5f, GPU %.3f dB, Lanczos %.3f dB, gain %+.3f" % (len(rows) - 3, rows[3:, 0].max(), rows[3:, 1].mean(), rows[3:, 2].mean(), (rows[3:, 1] - rows[3:, 2]).mean()))
