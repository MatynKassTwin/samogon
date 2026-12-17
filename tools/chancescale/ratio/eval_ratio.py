"""Quality at engine render sizes. usage: eval_ratio.py <ChanceLM src> <model.npz> <work dir> <output name> <frames,...> [model2.npz label ...]
truth = scene rendered at 2x output size, box 2 (cached in <work>/truth_<out>_<frame>.npy)."""
import sys, json, pathlib, time
import numpy as np
sys.path.insert(0, sys.argv[1]); sys.path.insert(0, str(pathlib.Path(__file__).parent))
from chancelm.framegen.scene_color import ColorScene, color_path
from chancelm.upscale import downscale, resize
from csratio import CSRatio
from sizes import *

src, model, work, oname, frames = sys.argv[1:6]
extra = sys.argv[6:]
work = pathlib.Path(work); work.mkdir(parents=True, exist_ok=True)
W, H = OUTPUTS[oname]
models = {"cs": CSRatio.load(model)}
for i in range(0, len(extra), 2):
    models[extra[i + 1]] = CSRatio.load(extra[i])
mx, my, ang, pit, x, y = color_path(60, 20.0, seed=7)


def truth(idx):
    f = work / f"truth_{oname}_{idx}.npy"
    if f.exists():
        return np.load(f)
    sc = ColorScene(h=2 * H, w=2 * W, seed=7)
    big, _ = sc.render(x[idx], y[idx], ang[idx], idx / 20.0, hud=True, pitch=pit[idx])
    t = downscale(big, 2)
    np.save(f, t.astype(np.float32))
    return t


res = []
for idx in [int(v) for v in frames.split(",")]:
    tr = truth(idx).astype(np.float64)
    lr2 = downscale(tr, 2)  # exact x2 input (render = out / 2, not on the engine grid)
    row0 = {"out": oname, "frame": idx}
    r = {**row0, "preset": "exact x2 (out/2)", "render": f"{W//2}x{H//2}", "ratio": "2.000x2.000"}
    for k, m in models.items():
        r["psnr_" + k] = psnr(m.upscale_r(lr2, H, W), tr)
    r["psnr_lanczos"] = psnr(resize(lr2, H, W, "lanczos"), tr)
    r["psnr_cubic"] = psnr(resize(lr2, H, W, "cubic"), tr)
    res.append(r); print(json.dumps(r), flush=True)
    for pn, pv in PRESETS.items():
        rw, rh = render_size(W, H, pv)
        lr = area_resize(tr, rh, rw)
        r = {**row0, "preset": pn, "render": f"{rw}x{rh}", "ratio": f"{W/rw:.3f}x{H/rh:.3f}"}
        for k, m in models.items():
            r["psnr_" + k] = psnr(m.upscale_r(lr, H, W), tr)
        r["psnr_lanczos"] = psnr(resize(lr, H, W, "lanczos"), tr)
        r["psnr_cubic"] = psnr(resize(lr, H, W, "cubic"), tr)
        res.append(r); print(json.dumps(r), flush=True)
json.dump(res, open(work / f"res_{oname}_{'_'.join(models)}.json", "w"), indent=1)
