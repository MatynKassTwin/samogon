"""Train: (a) exposure-augmented AA model, (b) AA model trained in linear light. Saves data/upscale_aa_exp.npz, data/upscale_aa_lin.npz"""
from lib import *
trh, trl = load("train")
rng = np.random.default_rng(1)
def expose(x, e): return srgb_enc(srgb_dec(x) * e)
H, L = list(trh), list(trl)
for h, l in zip(trh, trl):
    e = float(np.exp(rng.uniform(np.log(0.6), np.log(1.7))))
    H.append(expose(h, e)); L.append(expose(l, e))
t = time.time(); m = train(H, L); m.save("data/upscale_aa_exp.npz"); print("exp model", round(time.time() - t), "s")
m = train([srgb_dec(h) for h in trh], [srgb_dec(l) for l in trl]); m.save("data/upscale_aa_lin.npz"); print("lin model done")
