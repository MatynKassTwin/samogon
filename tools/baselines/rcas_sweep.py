"""PSNR / SSIM of FSR 1 for several RCAS sharpness values (stops of attenuation; 0 = maximum sharpening)."""
import sys, pathlib, numpy as np
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE)); sys.path.insert(0, sys.argv[2] if len(sys.argv) > 2 else ".")
from gpu_baselines import Runner
import importlib.util
spec = importlib.util.spec_from_file_location("ev", HERE / "eval.py")
work, dxc = sys.argv[1], "C:/VulkanSDK/1.4.363.0/Bin/dxc.exe"
src = open(HERE / "eval.py").read().replace("\nmain()\n", "\n")
ns = {"__name__": "ev", "__file__": str(HERE / "eval.py")}; exec(compile(src, "eval.py", "exec"), ns)
psnr, ssim = ns["psnr"], ns["ssim"]
run = Runner(dxc)
for s in (0.0, 0.2, 0.5, 1.0, 2.0, 99.0):
    run.sharp = s; r = []
    for idx in (5, 15, 25, 35, 45, 55):
        tr = np.load(f"{work}/sm_truth_{idx}.npy").astype(np.float64); lr = np.load(f"{work}/sm_lr_{idx}.npy").astype(np.float64)
        o = run.upscale("fsr1", lr, 180, 320); r.append((psnr(o, tr), ssim(o, tr)))
    r = np.array(r).mean(0); print(f"RCAS sharpness {s:5.1f}  PSNR {r[0]:.2f}  SSIM {r[1]:.4f}")
