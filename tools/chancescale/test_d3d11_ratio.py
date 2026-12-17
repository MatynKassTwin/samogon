"""GPU check of chancescale_ratio.hlsl through Direct3D 11 (ctypes, no extra packages) and fxc (cs_5_1, the same
compiler path as the engine), against the numpy reference ratio/csratio.py. Used because wgpu was not installable.

    python test_d3d11_ratio.py --chancelm <ChanceLM>/src --model <npz> --fxc <fxc.exe> --input lr.npy --out-w W --out-h H [--in-mode 1] [--bench N]
"""
import argparse, ctypes, pathlib, struct, subprocess, sys, tempfile, time
from ctypes import POINTER, byref, c_void_p, c_uint, c_int, c_float, Structure, WINFUNCTYPE, cast
import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(pathlib.Path(__file__).parent / "ratio"))


class GUID(Structure):
    _fields_ = [("a", c_uint), ("b", ctypes.c_ushort), ("c", ctypes.c_ushort), ("d", ctypes.c_ubyte * 8)]


def vcall(obj, idx, restype, *argtypes):
    vt = cast(obj, POINTER(POINTER(c_void_p))).contents
    return WINFUNCTYPE(restype, c_void_p, *argtypes)(vt[idx])


class BufDesc(Structure):
    _fields_ = [("ByteWidth", c_uint), ("Usage", c_uint), ("BindFlags", c_uint), ("CPUAccessFlags", c_uint), ("MiscFlags", c_uint), ("StructureByteStride", c_uint)]


class SubData(Structure):
    _fields_ = [("pSysMem", c_void_p), ("SysMemPitch", c_uint), ("SysMemSlicePitch", c_uint)]


class TexDesc(Structure):
    _fields_ = [("Width", c_uint), ("Height", c_uint), ("MipLevels", c_uint), ("ArraySize", c_uint), ("Format", c_uint), ("SC", c_uint), ("SQ", c_uint),
                ("Usage", c_uint), ("BindFlags", c_uint), ("CPUAccessFlags", c_uint), ("MiscFlags", c_uint)]


class BufView(Structure):  # SRV: format, dim, FirstElement, NumElements ; UAV: format, dim, FirstElement, NumElements, Flags
    _fields_ = [("Format", c_uint), ("Dim", c_uint), ("First", c_uint), ("Num", c_uint), ("Flags", c_uint)]


class Mapped(Structure):
    _fields_ = [("pData", c_void_p), ("RowPitch", c_uint), ("DepthPitch", c_uint)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True)
    ap.add_argument("--fxc", required=True); ap.add_argument("--input", required=True)
    ap.add_argument("--out-w", type=int, required=True); ap.add_argument("--out-h", type=int, required=True)
    ap.add_argument("--in-mode", type=int, default=0); ap.add_argument("--bench", type=int, default=0)
    ap.add_argument("--shader", default=str(ROOT / "shaders/chancescale/chancescale_ratio.hlsl"))
    ap.add_argument("--target", default="cs_5_1"); ap.add_argument("--save")
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from csratio import CSRatio
    m = CSRatio.load(a.model)
    lr = np.load(a.input).astype(np.float64)
    h, w = lr.shape[:2]; H, W = a.out_h, a.out_w
    ref = m.upscale_r(lr, H, W, in_mode=a.in_mode)

    tmp = pathlib.Path(tempfile.mkdtemp())
    blobs = {}
    for e in ("CSBase", "CSGrad", "CSApply"):
        o = tmp / f"{e}.cso"
        r = subprocess.run([a.fxc, "-nologo", "-T", a.target, "-E", e, "-DCS_OUT_BUFFER", "-Fo", str(o), a.shader], capture_output=True, text=True)
        if r.returncode:
            print(r.stdout, r.stderr); return 2
        blobs[e] = o.read_bytes()
    print("fxc", a.target, "ok for", ", ".join(blobs))

    d3d = ctypes.WinDLL("d3d11")
    dev, ctx, fl = c_void_p(), c_void_p(), c_uint()
    hr = d3d.D3D11CreateDevice(None, 1, None, 0, None, 0, 7, byref(dev), byref(fl), byref(ctx))
    assert hr == 0, hex(hr & 0xFFFFFFFF)
    print("D3D11 feature level 0x%x" % fl.value)

    def create(idx, restype_out, *args):
        out = c_void_p()
        hr = vcall(dev, idx, c_int, *[t for t, _ in args], POINTER(c_void_p))(dev, *[v for _, v in args], byref(out))
        assert hr == 0, (idx, hex(hr & 0xFFFFFFFF))
        return out

    def sbuf(data: bytes, uav=False, cpu_read=False):
        desc = BufDesc(len(data), 0, (0x80 | 0x8) if uav else 0x8, 0, 0x40, 4)  # UAV | SHADER_RESOURCE, structured, stride 4
        sd = SubData(ctypes.cast(ctypes.c_char_p(data), c_void_p), 0, 0)
        return create(3, None, (POINTER(BufDesc), byref(desc)), (POINTER(SubData), byref(sd)))

    def srv_buf(buf, n):
        v = BufView(0, 1, 0, n, 0)
        return create(7, None, (c_void_p, buf), (POINTER(BufView), byref(v)))

    def uav_buf(buf, n):
        v = BufView(0, 1, 0, n, 0)
        return create(8, None, (c_void_p, buf), (POINTER(BufView), byref(v)))

    def f32(x): return np.ascontiguousarray(x, np.float32).tobytes()
    se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges)); ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
    params = struct.pack("<8I4f4f2I2f2fII", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None), *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0, W / w, H / h, a.in_mode, 0)
    pd = BufDesc(len(params), 0, 0x4, 0, 0, 0)
    sd = SubData(ctypes.cast(ctypes.c_char_p(params), c_void_p), 0, 0)
    cb = create(3, None, (POINTER(BufDesc), byref(pd)), (POINTER(SubData), byref(sd)))

    rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
    td = TexDesc(w, h, 1, 1, 2, 1, 0, 0, 0x8, 0, 0)  # R32G32B32A32_FLOAT = 2
    tsd = SubData(rgba.ctypes.data_as(c_void_p), w * 16, 0)
    tex = create(5, None, (POINTER(TexDesc), byref(td)), (POINTER(SubData), byref(tsd)))
    srv_tex = create(7, None, (c_void_p, tex), (c_void_p, None))

    filt, lut = m.filters.astype(np.float32), (m.lut if m.lut is not None else np.zeros(4, np.float32))
    b_filt = sbuf(f32(filt)); b_lut = sbuf(f32(lut))
    b_ycc = sbuf(bytes(H * W * 12), True); b_jj = sbuf(bytes(H * W * 12), True); b_out = sbuf(bytes(H * W * 16), True)
    s_filt, s_lut = srv_buf(b_filt, filt.size), srv_buf(b_lut, lut.size)
    u_ycc, u_jj, u_out = uav_buf(b_ycc, H * W * 3), uav_buf(b_jj, H * W * 3), uav_buf(b_out, H * W * 4)
    cs = {e: create(18, None, (c_void_p, ctypes.cast(ctypes.c_char_p(b), c_void_p)), (ctypes.c_size_t, len(b)), (c_void_p, None)) for e, b in blobs.items()}

    def call(idx, *args):  # context call, void
        types = [t for t, _ in args]
        vcall(ctx, idx, None, *types)(ctx, *[v for _, v in args])

    def bind():
        arr = lambda *x: (c_void_p * len(x))(*x)
        call(71, (c_uint, 0), (c_uint, 1), (POINTER(c_void_p), arr(cb)))
        call(67, (c_uint, 0), (c_uint, 3), (POINTER(c_void_p), arr(srv_tex, s_filt, s_lut)))
        call(68, (c_uint, 0), (c_uint, 3), (POINTER(c_void_p), arr(u_ycc, u_jj, u_out)), (c_void_p, None))

    def run():
        bind()
        for e in ("CSBase", "CSGrad", "CSApply"):
            call(69, (c_void_p, cs[e]), (c_void_p, None), (c_uint, 0))
            call(41, (c_uint, (W + 15) // 16), (c_uint, (H + 15) // 16), (c_uint, 1))

    run()
    sdsc = BufDesc(H * W * 16, 3, 0, 0x20000, 0x40, 4)  # STAGING, CPU read
    stg = create(3, None, (POINTER(BufDesc), byref(sdsc)), (c_void_p, None))
    call(47, (c_void_p, stg), (c_void_p, b_out))
    mp = Mapped()
    hr = vcall(ctx, 14, c_int, c_void_p, c_uint, c_uint, c_uint, POINTER(Mapped))(ctx, stg, 0, 1, 0, byref(mp))
    assert hr == 0, hex(hr & 0xFFFFFFFF)
    got = np.frombuffer((ctypes.c_char * (H * W * 16)).from_address(mp.pData), np.float32).reshape(H, W, 4)[..., :3].copy() * 255.0
    call(15, (c_void_p, stg), (c_uint, 0))  # Unmap
    if a.save: np.save(a.save, got)
    dd = np.abs(got - ref)
    print(f"size {w}x{h} -> {W}x{H} (ratio {W / w:.4f} x {H / h:.4f}), in-mode {a.in_mode}")
    print(f"mean abs diff {dd.mean():.5f} /255, max {dd.max():.3f}, pixels > 0.5: {100.0 * (dd > 0.5).mean():.3f} %")
    ok = dd.mean() < 0.05
    print("PASS" if ok else "FAIL")
    if a.bench:
        for _ in range(3): run()
        # wall time: flush by mapping a staging copy after N frames
        t0 = time.perf_counter()
        for _ in range(a.bench): run()
        call(47, (c_void_p, stg), (c_void_p, b_out))
        mp2 = Mapped(); assert vcall(ctx, 14, c_int, c_void_p, c_uint, c_uint, c_uint, POINTER(Mapped))(ctx, stg, 0, 1, 0, byref(mp2)) == 0
        print(f"wall {(time.perf_counter() - t0) / a.bench * 1000:.3f} ms/frame (3 passes, includes the final readback / N)")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
