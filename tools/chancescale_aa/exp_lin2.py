"""Linear-light truth (supersample averaged in linear light). Input: aliased sample decoded to linear. Compare in display space."""
from lib import *
teh, tel = load("test"); trh, trl = load("train")
tl = [a.astype(np.float64) for a in np.load("data/lin_test.npz")["truth_lin"]]
trt = [a.astype(np.float64) for a in np.load("data/lin_train.npz")["truth_lin"]]
disp_truth = [srgb_enc(t) for t in tl]
lin_in = [srgb_dec(l) for l in tel]
M = {"AA": ChanceScale.load("data/upscale_aa.npz"), "AA-lin": ChanceScale.load("data/upscale_aa_lin.npz")}
# model trained in sRGB-encoded domain on aliased(enc) -> encode(linear-averaged truth)
m_encdom = train([srgb_enc(t) for t in trt], trl)
m_encdom.save("data/upscale_aa_linavg.npz")
# model trained in linear domain on linear aliased -> linear-averaged truth
m_lin2 = train(trt, [srgb_dec(l) for l in trl]); m_lin2.save("data/upscale_aa_linavg_lin.npz")
res = {
 "Lanczos in linear (input linear, output encoded)": np.mean([psnr(srgb_enc(lanczos(l)), d) for l, d in zip(lin_in, disp_truth)]),
 "Lanczos on encoded values": np.mean([psnr(lanczos(l), d) for l, d in zip(tel, disp_truth)]),
 "AA (display-averaged truth) with sRGB wrap": np.mean([psnr(M["AA"].upscale(l), d) for l, d in zip(tel, disp_truth)]),
 "AA trained with linear-averaged truth, encoded domain (sRGB wrap)": np.mean([psnr(m_encdom.upscale(l), d) for l, d in zip(tel, disp_truth)]),
 "AA trained in linear domain with linear-averaged truth, fed linear": np.mean([psnr(srgb_enc(m_lin2.upscale(l)), d) for l, d in zip(lin_in, disp_truth)]),
 "AA (display-averaged truth) fed linear directly": np.mean([psnr(srgb_enc(M["AA"].upscale(l)), d) for l, d in zip(lin_in, disp_truth)]),
}
for k, v in res.items(): print(f"| {k} | {v:.2f} |")
# also PSNR in linear space
resl = {
 "Lanczos in linear": np.mean([psnr(lanczos(l), t) for l, t in zip(lin_in, tl)]),
 "AA wrap": np.mean([psnr(srgb_dec(M["AA"].upscale(l)), t) for l, t in zip(tel, tl)]),
 "AA-linavg wrap": np.mean([psnr(srgb_dec(m_encdom.upscale(l)), t) for l, t in zip(tel, tl)]),
 "AA-linavg lin domain": np.mean([psnr(m_lin2.upscale(l), t) for l, t in zip(lin_in, tl)]),
}
print("in linear space:", {k: round(v, 2) for k, v in resl.items()})
import json; json.dump({"display": res, "linear": resl}, open("out/lin_truth_results.json", "w"), indent=1)
