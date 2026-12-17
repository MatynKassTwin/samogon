"""Part 2: input colour space and exposure. 40 held-out frames (seed 7). All PSNR in display space against the truth."""
import json
from lib import *
teh, tel = load("test"); trh, trl = load("train")
M = {"AA": ChanceScale.load("data/upscale_aa.npz"), "AA-exp": ChanceScale.load("data/upscale_aa_exp.npz"),
     "AA-lin": ChanceScale.load("data/upscale_aa_lin.npz"), "game(box)": ChanceScale.load("chancelm/tools/framegen/chancescale_game.npz")}
ref_mean = np.mean([Y(l).mean() for l in trl])
def mean_psnr(fn, lrs, hrs): return float(np.mean([psnr(fn(l), h) for l, h in zip(lrs, hrs)]))
R = {}
# ---- linear light input
lin = [srgb_dec(l) for l in tel]
R["linear"] = {
 "Lanczos on display values (reference)": mean_psnr(lanczos, tel, teh),
 "Lanczos on linear values (physically right)": mean_psnr(lambda l: srgb_enc(lanczos(l)), lin, teh),
 "AA model fed linear directly (no preprocessing)": mean_psnr(lambda l: srgb_enc(M["AA"].upscale(l)), lin, teh),
 "game(box) model fed linear directly": mean_psnr(lambda l: srgb_enc(M["game(box)"].upscale(l)), lin, teh),
 "AA model, sRGB encode before / decode after": mean_psnr(lambda l: srgb_enc(srgb_dec(M["AA"].upscale(srgb_enc(l)))), lin, teh),
 "AA model, sqrt encode / square decode (cheap gamma 2.0)": mean_psnr(lambda l: srgb_enc(sq_dec(M["AA"].upscale(sq_enc(l)))), lin, teh),
 "AA-lin (trained on linear data) fed linear": mean_psnr(lambda l: srgb_enc(M["AA-lin"].upscale(l)), lin, teh),
}
R["linear_baseline_display"] = mean_psnr(M["AA"].upscale, tel, teh)
# ---- exposure
def expose_lin(x, e): return srgb_enc(srgb_dec(x) * e)
def expose_disp(x, e): return np.clip(x * e, 0, 255)
ref = lambda h: h
R["exposure"] = {}
for mode, ex in (("linear-light exposure", expose_lin), ("display gain", expose_disp)):
    for e in (0.5, 0.8, 1.0, 1.2, 1.5):
        hs = [ex(h, e) for h in teh]; ls = [ex(l, e) for l in tel]
        gd = e ** (1 / 2.2) if mode.startswith("linear") else e  # display-space gain that matches the exposure change
        row = {
          "Lanczos": mean_psnr(lanczos, ls, hs),
          "AA": mean_psnr(M["AA"].upscale, ls, hs),
          "AA-exp (trained with exposure jitter)": mean_psnr(M["AA-exp"].upscale, ls, hs),
          "AA + oracle gain (divide input by true gain, multiply output)": mean_psnr(lambda l: gd * M["AA"].upscale(l / gd), ls, hs),
          "AA + auto gain (mean luma / training mean)": mean_psnr(lambda l: (lambda g: g * M["AA"].upscale(l / g))(Y(l).mean() / ref_mean), ls, hs),
        }
        R["exposure"][f"{mode} x{e}"] = row
        print(mode, e, {k: round(v, 2) for k, v in row.items()}, flush=True)
json.dump(R, open("out/color_results.json", "w"), indent=1)
print(json.dumps(R["linear"], indent=1), R["linear_baseline_display"])
