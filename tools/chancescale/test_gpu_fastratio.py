"""GPU check (Vulkan: dxc -spirv + wgpu) of shaders/chancescale/chancescale_fast_ratio.hlsl against the numpy reference
fastratio/frmodel.py (filters rounded to fp16, what the GPU table holds), and a timing.

  python tools/chancescale/test_gpu_fastratio.py --chancelm <ChanceLM>/src --model m.npz --dxc dxc.exe
      [--h 90 --w 160 | --input lr.npy] (--out-w 1280 --out-h 720 | --scale 2) [--in-mode 1] [--bench 50] [--save out.npy]
"""
import argparse, pathlib, struct, subprocess, sys, tempfile, time
import numpy as np
import wgpu

HERE = pathlib.Path(__file__).resolve().parent
SHADER = HERE.parents[1] / "shaders" / "chancescale" / "chancescale_fast_ratio.hlsl"
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE / "fastratio"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True)
    ap.add_argument("--dxc", default="dxc"); ap.add_argument("--shader", default=str(SHADER))
    ap.add_argument("--h", type=int, default=90); ap.add_argument("--w", type=int, default=160)
    ap.add_argument("--input"); ap.add_argument("--out-w", type=int); ap.add_argument("--out-h", type=int)
    ap.add_argument("--scale", type=float, default=2.0); ap.add_argument("--in-mode", type=int, default=0)
    ap.add_argument("--bench", type=int, default=0); ap.add_argument("--save"); ap.add_argument("--noref", action="store_true")
    ap.add_argument("--truth"); ap.add_argument("--define", action="append", default=[])
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from frmodel import FR
    from export_fast_ratio import pack_table
    from test_gpu_img import test_image
    from chancelm.upscale import resize

    m = FR.load(a.model)
    lr = np.load(a.input).astype(np.float64) if a.input else test_image(a.h, a.w)
    h, w = lr.shape[:2]
    W = a.out_w or int(round(w * a.scale)); H = a.out_h or int(round(h * a.scale))
    tmp = pathlib.Path(tempfile.mkdtemp())
    spv = tmp / "fr.spv"
    r = subprocess.run([a.dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", *[f"-D{d}" for d in a.define], "-T", "cs_6_6", "-E", "CSFR", a.shader, "-Fo", str(spv)], capture_output=True, text=True)
    if r.returncode: raise SystemExit(r.stderr)

    adapter = wgpu.gpu.request_adapter_sync(power_preference="high-performance")
    has_ts = "timestamp-query" in adapter.features
    dev = adapter.request_device_sync(required_features=["timestamp-query"] if has_ts else [])
    print("GPU:", dev.adapter.info["device"])
    se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges)); ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
    params = struct.pack("<8I4f4f2I2f2f2I", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None), *se, *ce,
                         len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0, W / w, H / h, a.in_mode, 0)
    U, S, T = wgpu.BufferUsage, wgpu.ShaderStage, wgpu.TextureUsage
    pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
    tab = pack_table(m.filters.reshape(-1, 9)); nb = m.filters.shape[0] // 4
    tbuf = dev.create_buffer_with_data(data=np.pad(tab, (0, max(0, 72 * 4 * 8 - tab.size))).tobytes(), usage=U.UNIFORM)
    lbuf = dev.create_buffer_with_data(data=np.asarray(m.lut if m.lut is not None else np.zeros(4), np.float32).tobytes(), usage=U.STORAGE)
    tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
    rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
    dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
    obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
    ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}
    layout = dev.create_bind_group_layout(entries=[ent(0, buffer={"type": "uniform"}),
        ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
        ent(5, buffer={"type": "read-only-storage"}), ent(6, buffer={"type": "storage"}), ent(8, buffer={"type": "uniform"})])
    bg = dev.create_bind_group(layout=layout, entries=[
        {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
        {"binding": 1, "resource": tin.create_view()},
        {"binding": 5, "resource": {"buffer": lbuf, "offset": 0, "size": lbuf.size}},
        {"binding": 6, "resource": {"buffer": obuf, "offset": 0, "size": obuf.size}},
        {"binding": 8, "resource": {"buffer": tbuf, "offset": 0, "size": tbuf.size}}])
    pipe = dev.create_compute_pipeline(layout=dev.create_pipeline_layout(bind_group_layouts=[layout]),
                                       compute={"module": dev.create_shader_module(code=spv.read_bytes()), "entry_point": "CSFR"})

    def record(enc, qs=None):
        ts = {"query_set": qs, "beginning_of_pass_write_index": 0, "end_of_pass_write_index": 1} if qs else None
        cp = enc.begin_compute_pass(timestamp_writes=ts) if ts else enc.begin_compute_pass()
        cp.set_pipeline(pipe); cp.set_bind_group(0, bg); cp.dispatch_workgroups((W + 15) // 16, (H + 15) // 16, 1); cp.end()

    enc = dev.create_command_encoder(); record(enc)
    rb = dev.create_buffer(size=W * H * 16, usage=U.COPY_DST | U.MAP_READ)
    enc.copy_buffer_to_buffer(obuf, 0, rb, 0, W * H * 16); dev.queue.submit([enc.finish()])
    rb.map_sync(wgpu.MapMode.READ)
    got = np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0
    if a.save: np.save(a.save, got)
    psnr = lambda x, y: 10 * np.log10(255 ** 2 / np.mean((np.clip(x, 0, 255) - y) ** 2))
    print(f"{w}x{h} -> {W}x{H} (ratio {W/w:.4f}x{H/h:.4f}), in_mode {a.in_mode}")
    ok = True
    if not a.noref:
        nbc = not any(d.startswith('CS_NBCLAMP=0') for d in a.define)
        ref = m.upscale_r(lr, H, W, in_mode=a.in_mode, fp16=True, nbclamp=nbc)
        d = np.abs(got - ref)
        print(f"vs numpy (fp16 filters): mean abs diff {d.mean():.5f} /255, max {d.max():.3f}, pixels > 0.5: {100.0*(d>0.5).mean():.3f} %")
        ok = d.mean() < 0.05; print("PASS" if ok else "FAIL")
    if a.truth:
        t = np.load(a.truth).astype(np.float64)
        print(f"GPU {psnr(got, t):.3f} dB, Lanczos {psnr(resize(lr, H, W, 'lanczos'), t):.3f} dB")
    if a.bench:
        for _ in range(5):
            e = dev.create_command_encoder(); record(e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        t0 = time.perf_counter()
        for _ in range(a.bench):
            e = dev.create_command_encoder(); record(e); dev.queue.submit([e.finish()])
        dev.queue.on_submitted_work_done_sync()
        print(f"wall per frame {(time.perf_counter()-t0)/a.bench*1000:.3f} ms")
        if has_ts:
            qs = dev.create_query_set(type="timestamp", count=2)
            res = dev.create_buffer(size=16, usage=U.QUERY_RESOLVE | U.COPY_SRC); rd = dev.create_buffer(size=16, usage=U.COPY_DST | U.MAP_READ)
            ts = []
            for _ in range(max(10, min(a.bench, 50))):
                e = dev.create_command_encoder(); record(e, qs); e.resolve_query_set(qs, 0, 2, res, 0)
                e.copy_buffer_to_buffer(res, 0, rd, 0, 16); dev.queue.submit([e.finish()])
                rd.map_sync(wgpu.MapMode.READ); t = np.frombuffer(rd.read_mapped(), np.uint64).astype(np.float64); rd.unmap()
                ts.append((t[1] - t[0]) / 1e6)
            per = dev.queue.get_timestamp_period() if hasattr(dev.queue, "get_timestamp_period") else 1.0
            print(f"GPU time (timestamps) median {np.median(ts)*per:.4f} ms")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
