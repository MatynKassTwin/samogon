"""Part 3: 1-pixel lines and text-like HUD patterns. Pattern is defined on the low-res grid; truth = pixel doubled
(a one-pixel line at 160x90 is exactly 2 pixels at 320x180). fg 200 on bg 60, so nothing clips at 0 or 255."""
import json
from lib import *
FG, BG = 200.0, 60.0
M = {"Lanczos-3": lanczos, "cubic": cubic}
M["game(box)"] = ChanceScale.load("chancelm/tools/framegen/chancescale_game.npz").upscale
M["AA"] = ChanceScale.load("data/upscale_aa.npz").upscale
M["AA-exp"] = ChanceScale.load("data/upscale_aa_exp.npz").upscale
rng = np.random.default_rng(5)

def glyphs(n=26):
    g = []
    for _ in range(n):
        b = np.zeros((7, 5))
        for _ in range(3):  # random strokes: vertical/horizontal bars + dots, 1px wide
            if rng.random() < 0.5: b[rng.integers(0, 7), rng.integers(0, 3):][:rng.integers(2, 5)] = 1
            else: b[rng.integers(0, 4):, rng.integers(0, 5)][:rng.integers(3, 7)] = 1
        b[rng.integers(0, 7), rng.integers(0, 5)] = 1
        g.append(b)
    return g
G = glyphs()
def text(h=90, w=160, inv=False):
    m = np.zeros((h, w))
    for row in range((h - 8) // 12):
        for k in range((w - 4) // 8):
            gl = G[(row * 7 + k * 3) % len(G)]
            m[3 + row * 12: 10 + row * 12, 4 + k * 8: 9 + k * 8] = gl
    return 1 - m if inv else m
def lines(h=90, w=160):
    m = np.zeros((h, w))
    m[:, 20] = 1; m[:, 40] = 1; m[:, 42] = 1  # single line and a pair 1 px apart
    m[20, :] = 1; m[40, 60:140] = 1
    for i in range(50): m[30 + i // 1, 60 + i] = 1  # 45-degree line
    for i in range(60): m[10 + i // 3, 100 + i] = 1  # shallow line (stair steps of 3)
    return m
PAT = {"lines (bright on dark)": lines(), "lines (dark on bright)": 1 - lines(), "text (bright on dark)": text(), "text (dark on bright)": text(inv=True)}
to_img = lambda m, fg=FG, bg=BG: np.repeat((bg + (fg - bg) * m)[..., None], 3, 2)
def dilate(b, r):
    o = b.copy()
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1): o |= np.roll(np.roll(b, dy, 0), dx, 1)
    return o

def metrics(out, truth, lo, hi_):
    """out/truth (H,W,3). Brightest/darkest values compared with the truth's extremes; ringing = error far from edges."""
    o, t = out[..., 0], truth[..., 0]
    edge = (np.abs(np.diff(t, axis=0, prepend=t[:1])) > 1) | (np.abs(np.diff(t, axis=1, prepend=t[:, :1])) > 1)
    far = ~dilate(edge, 2)  # pixels at least 3 px from any edge (halo region and flat areas)
    return {"over": float(o.max() - hi_), "under": float(lo - o.min()), "psnr": float(psnr(out, truth)),
            "ring_rms": float(np.sqrt(np.mean((o[far] - t[far]) ** 2))), "ring_max": float(np.abs(o[far] - t[far]).max())}
R = {}
for pn, pm in PAT.items():
    dark_on_bright = pn.endswith("(dark on bright)")
    img = to_img(pm) if not dark_on_bright else to_img(pm)  # pm already inverted for 'dark on bright'
    truth = np.repeat(np.repeat(img, 2, 0), 2, 1)
    R[pn] = {}
    for mn, fn in M.items():
        R[pn][mn] = metrics(fn(img), truth, BG, FG)
        print(pn, mn, {k: round(v, 2) for k, v in R[pn][mn].items()}, flush=True)
# cross-section of the single vertical line (column 20 -> output columns 40,41), mean over rows 2..18 where only that line exists
prof = {}
img = to_img(lines())
for mn, fn in M.items():
    o = fn(img)[..., 0]; prof[mn] = o[2:18, 34:48].mean(0).round(1).tolist()
R["profile_cols_34_47"] = prof
R["truth_profile"] = np.repeat(img[2:18, 17:24, 0].mean(0), 2).round(1).tolist()
# sub-pixel line: 1 hi-res pixel wide, box-downscaled input (50% contrast); how much peak survives
hi = np.full((180, 320), BG); hi[:, 100] = FG; hi[:, 201:203] = FG
lo = downscale(np.repeat(hi[..., None], 3, 2)); ideal_peak = {}
for mn, fn in M.items():
    o = fn(lo)[..., 0]; ideal_peak[mn] = {"peak": float(o[:, 90:112].max()), "max_over": float(o.max() - FG), "under": float(BG - o.min())}
R["subpixel_line(1 hi-res px, input box-downscaled)"] = ideal_peak
# in-scene: text region pasted into real held-out frames
teh, tel = load("test")
sc = {}
for mn, fn in M.items():
    ms = []
    for i in range(0, 40, 4):
        for pn, pm in (("text bright", text(30, 100)), ("text dark", text(30, 100, inv=True))):
            l = tel[i].copy(); h = teh[i].copy(); t = to_img(pm); l[10:40, 30:130] = t; h[20:80, 60:260] = np.repeat(np.repeat(t, 2, 0), 2, 1)
            o = fn(l)[16:84, 56:264]; ht = h[16:84, 56:264]
            ms.append((float(o[4:-4, 4:-4, 0].max() - FG) if pn == "text bright" else float(BG - o[4:-4, 4:-4, 0].min()), float(psnr(o[4:-4, 4:-4], ht[4:-4, 4:-4]))))
    sc[mn] = {"overshoot_mean": float(np.mean([a for a, b in ms])), "overshoot_max": float(np.max([a for a, b in ms])), "psnr_region": float(np.mean([b for a, b in ms]))}
R["in_scene_text_paste"] = sc
print(json.dumps(R["profile_cols_34_47"], indent=0)); print(R["truth_profile"]); print(json.dumps(R["subpixel_line(1 hi-res px, input box-downscaled)"], indent=0)); print(json.dumps(sc, indent=0))
json.dump(R, open("out/lines_results.json", "w"), indent=1)
