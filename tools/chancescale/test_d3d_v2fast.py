"""Test + benchmark of chancescale_v2fast.hlsl (and, for timing comparison, the 3-pass baseline and the wave-1 small
variant) on the GPU through Direct3D 11 (fxc -> d3dhost.exe), because wgpu is not installed here. See v2fast/NOTES.md.

    csc -nologo -unsafe -out:tools/chancescale/v2fast/d3dhost.exe tools/chancescale/v2fast/d3dhost.cs     (once)
    python tools/chancescale/test_d3d_v2fast.py --chancelm <ChanceLM>/src --model m_p3a8low3.npz [--ft 0|1|2|3]
        [--hash-pass] [--input lr.npy | --h 90 --w 160] [--truth truth.npy] [--noref] [--bench N]
    --kind base  : shaders/chancescale/chancescale.hlsl, CSBase,CSGrad,CSApply, model = the 7x7 game model (timing only)
    --kind small : chancescale_small.hlsl -DLOWHASH -DP_TAPS=3 -DBLUR_N=3 (wave-1 small variant), CSBase,CSGradL,CSHashL,CSApply

v2 reference = small/variants.CS (numpy) of the same model; with --ft >= 1 the filters are rounded to fp16 first (what the
GPU sees); the difference to the exact float reference and the PSNR are printed too. PASS = mean abs diff < 0.05/255.
Shaders are compiled with fxc -T cs_5_0 (D3D11 takes no 5_1); the cs_5_1 check is separate (--fxc-only).
"""
import argparse, os, pathlib, shutil, struct, subprocess, sys, tempfile
import numpy as np

HERE = pathlib.Path(__file__).resolve().parent
SH = HERE.parents[1] / "shaders" / "chancescale"
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE / "small"))
FXC = os.environ.get("FXC") or shutil.which("fxc") or sys.exit("fxc.exe not found: put it on PATH or set FXC to its full path")


def fxc(shader, entry, out, defs, target="cs_5_0"):
    cmd = [FXC, "-nologo", "-T", target, "-E", entry, "-DCS_OUT_BUFFER", *[f"-D{d}" for d in defs], "-Fo", str(out), str(shader)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        raise SystemExit(f"fxc failed for {entry}:\n{r.stdout}\n{r.stderr}")
    return r.stderr


def psnr(x, y):
    return 10 * np.log10(255 ** 2 / np.mean((np.clip(x, 0, 255) - y) ** 2))


def test_image(h, w):
    from test_gpu_img import test_image as ti
    return ti(h, w)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True)
    ap.add_argument("--kind", default="v2", choices=["v2", "base", "small"])
    ap.add_argument("--h", type=int, default=90); ap.add_argument("--w", type=int, default=160)
    ap.add_argument("--ft", type=int, default=3); ap.add_argument("--hash-pass", action="store_true")
    ap.add_argument("--define", action="append", default=[]); ap.add_argument("--shader")
    ap.add_argument("--input"); ap.add_argument("--truth"); ap.add_argument("--save")
    ap.add_argument("--noref", action="store_true"); ap.add_argument("--bench", type=int, default=0)
    ap.add_argument("--nolut", action="store_true"); ap.add_argument("--target", default="cs_5_0")
    ap.add_argument("--fxc-only", action="store_true")
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from variants import CS
    from export_v2fast import pack_filters
    from chancelm.upscale import resize
    from test_gpu_img import test_image

    m = CS.load(a.model); exact = CS.load(a.model)
    if a.kind != "base":
        m.hash_mode = exact.hash_mode = "low"; m.blur_n = exact.blur_n = 3
    v2 = a.kind == "v2"
    if v2:
        assert m.p == 3 and m.na == 8
        if a.ft: m.filters = m.filters.astype(np.float16).astype(np.float64)
    if a.nolut: m.lut = None; exact.lut = None
    lr = np.load(a.input).astype(np.float64) if a.input else test_image(a.h, a.w)
    h, w = lr.shape[:2]; H, W = 2 * h, 2 * w
    ref = None if (a.noref or a.kind == "base") else m.upscale(lr)

    tmp = pathlib.Path(tempfile.mkdtemp())
    if v2:
        shader = a.shader or str(SH / "chancescale_v2fast.hlsl")
        defs = a.define + [f"FT={a.ft}", f"HASH_PASS={int(a.hash_pass)}"]
        ents = [("CSHashV2", ["K_HASH"]), ("CSV2", [])] if a.hash_pass else [("CSV2", [])]
        dims = {e: ((w + 15) // 16, (h + 15) // 16) for e, _ in ents}
    else:
        shader = a.shader or str(SH / ("chancescale.hlsl" if a.kind == "base" else "chancescale_small.hlsl"))
        defs = list(a.define)
        if a.kind == "small": defs += [f"P_TAPS={m.p}", "BLUR_N=3", "LOWHASH"]
        names = ["CSBase", "CSGrad", "CSApply"] if a.kind == "base" else ["CSBase", "CSGradL", "CSHashL", "CSApply"]
        ents = [(n, []) for n in names]
        dims = {n: (((w if n.endswith("L") and n != "CSApply" else W) + 15) // 16, ((h if n.endswith("L") and n != "CSApply" else H) + 15) // 16) for n in names}
    cso = []
    for e, extra in ents:
        o = tmp / f"{e}.cso"; err = fxc(shader, e, o, defs + extra, a.target); cso.append((e, o))
    if a.fxc_only:
        print(f"fxc {a.target}: all entries compiled ({', '.join(e for e, _ in cso)}), defines {defs}"); return 0

    se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges)); ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
    (tmp / "params.bin").write_bytes(struct.pack("<8I4f4f2I2f", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None), *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0))
    rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
    (tmp / "tex.bin").write_bytes(rgba.tobytes())
    if v2:
        words = pack_filters(exact.filters.reshape(-1, 9), "float" if a.ft == 0 else "half")
        (tmp / "filt.bin").write_bytes(words.tobytes())
        if a.ft == 3: (tmp / "tab.bin").write_bytes(words.tobytes())
        fstride, lstride = 16, 16
    else:
        (tmp / "filt.bin").write_bytes(m.filters.astype(np.float32).tobytes()); fstride, lstride = 4, 4
    lut = m.lut if m.lut is not None else np.zeros(4, np.float32)
    (tmp / "lut.bin").write_bytes(np.asarray(lut, np.float32).tobytes())
    cmd = [str(HERE / "v2fast" / "d3dhost.exe"), "--dir", str(tmp), "--tex", str(w), str(h), "--out", str(W), str(H),
           "--filtstride", str(fstride), "--lutstride", str(lstride)]
    for e, o in cso: cmd += ["--pass", str(o), str(dims[e][0]), str(dims[e][1])]
    if a.bench: cmd += ["--bench", str(a.bench)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    print(r.stdout.strip()); 
    if r.returncode: print(r.stderr); return 2
    got = np.frombuffer((tmp / "out.bin").read_bytes(), np.float32).reshape(H, W, 4)[..., :3] * 255.0
    if a.save: np.save(a.save, got)
    print(f"{a.kind} entries {[e for e, _ in cso]} defines {defs}; {w}x{h} -> {W}x{H}, LUT {'on' if m.lut is not None else 'off'}")
    ok = True
    if ref is not None:
        d = np.abs(got - ref)
        print(f"vs matching numpy reference: mean abs diff {d.mean():.5f} /255, max {d.max():.3f}, pixels > 0.5: {100.0 * (d > 0.5).mean():.3f} %")
        ok = d.mean() < 0.05
        if v2 and a.ft:
            d0 = np.abs(got - exact.upscale(lr)); print(f"vs exact float32 numpy reference: mean abs diff {d0.mean():.5f} /255, max {d0.max():.3f}")
        print("PASS" if ok else "FAIL")
    if a.truth:
        tr = np.load(a.truth).astype(np.float64)
        pr = psnr(got, tr); pl = psnr(resize(lr, *tr.shape[:2], "lanczos"), tr)
        print(f"PSNR vs truth: GPU {pr:.3f} dB, Lanczos {pl:.3f} dB, gain over Lanczos {pr - pl:+.3f}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
