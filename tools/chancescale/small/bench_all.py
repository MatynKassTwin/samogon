"""Run test_gpu_small.py for a list of variants 3 times each at 640x360 -> 1280x720, print median GPU ms (sum of passes) and wall."""
import re, statistics, subprocess, sys, json, pathlib
here = pathlib.Path(__file__).resolve().parent
root = here.parents[2]
cl, models, dxc = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
H, W = (sys.argv[4], sys.argv[5]) if len(sys.argv) > 5 else ("360", "640")
# name, model file, patch, hash, blur, nolut, shader defines
V = [
 ("7x7 16a out +LUT (original)", "p7_a16_out5", 7, "out", 5, False),
 ("7x7 16a out",                 "p7_a16_out5", 7, "out", 5, True),
 ("7x7 8a low5",                 "p7_a8_low5",  7, "low", 5, True),
 ("5x5 16a out",                 "p5_a16_out5", 5, "out", 5, True),
 ("5x5 8a low3",                 "p5_a8_low3",  5, "low", 3, True),
 ("5x5 8a low3 +LUT",            "p5_a8_low3",  5, "low", 3, False),
 ("3x3 16a out",                 "p3_a16_out5", 3, "out", 5, True),
 ("3x3 8a low3",                 "p3_a8_low3",  3, "low", 3, True),
 ("3x3 8a low3 +LUT",            "p3_a8_low3",  3, "low", 3, False),
 ("3x3 8a low5 +LUT",            "p3_a8_low5",  3, "low", 5, False),
]
sel = sys.argv[6].split(",") if len(sys.argv) > 6 else None
for name, f, p, hs, bl, nolut in V:
    if sel and f"{p}" not in sel and name not in sel: pass
    ms, wall, passes, diff = [], [], None, None
    for _ in range(3):
        cmd = [sys.executable, str(here / "test_gpu_small.py"), "--chancelm", cl, "--model", str(models / (f + ".npz")), "--dxc", dxc,
               "--patch", str(p), "--hash", hs, "--blur", str(bl), "--h", H, "--w", W, "--bench", "100"] + (["--nolut"] if nolut else [])
        o = subprocess.run(cmd, capture_output=True, text=True).stdout
        ms.append(float(re.search(r"total ([\d.]+)", o).group(1))); wall.append(float(re.search(r"frame \(3 passes\): ([\d.]+)", o).group(1)))
        passes = re.search(r"GPU time per pass \(ms\): (.*?);", o).group(1); diff = re.search(r"mean abs diff ([\d.]+)", o).group(1)
        assert "PASS" in o, o
    print(json.dumps({"variant": name, "gpu_ms_median": statistics.median(ms), "gpu_ms_all": ms, "wall_ms_median": statistics.median(wall), "passes": passes, "diff": diff}), flush=True)
