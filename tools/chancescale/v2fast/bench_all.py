"""Interleaved benchmark: baseline 3-pass, wave-1 small, v2fast variants at 640x360 / 1280x720 / 1920x1080 output (D3D11).
python bench_all.py <ChanceLM src> <game.npz> <small3x3.npz> [frames]    (3 runs x frames each, per variant and size)"""
import subprocess, sys, pathlib, re
T = pathlib.Path(__file__).resolve().parents[1] / "test_d3d_v2fast.py"
PY, CL, GAME, SMALL = sys.executable, sys.argv[1], sys.argv[2], sys.argv[3]
N = sys.argv[4] if len(sys.argv) > 4 else "60"
V = [("base 3-pass", ["--kind", "base", "--model", GAME]), ("small (wave1) 4-pass", ["--kind", "small", "--model", SMALL])]
for ft in (0, 1, 2, 3):
    V.append((f"v2fast FT={ft}", ["--kind", "v2", "--ft", str(ft), "--model", SMALL]))
V.append(("v2fast FT=1 +hashpass", ["--kind", "v2", "--ft", "1", "--hash-pass", "--model", SMALL]))
extra = [a.split("=", 1) for a in sys.argv[5:]]
for name, extra_args in [(a[0], a[1].split()) for a in [x for x in extra]] if False else []: pass
for (w, h) in ((320, 180), (640, 360), (960, 540)):
    for rnd in range(2):
        for name, args in V:
            r = subprocess.run([PY, "-P", str(T), "--chancelm", CL, "--noref", "--h", str(h), "--w", str(w), "--bench", N, *args], capture_output=True, text=True)
            m = re.search(r"median total ([\d.,]+)", r.stdout)
            print(f"{2*w}x{2*h} round{rnd} {name}: {m.group(1).replace(",", ".") if m else 'ERR ' + r.stderr[-200:] + r.stdout[-200:]}", flush=True)
