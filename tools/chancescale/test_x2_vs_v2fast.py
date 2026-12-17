"""Exact x2: chancescale_fast_ratio.hlsl against chancescale_v2fast.hlsl (FT=3) on the GPU (wgpu), same model, same input.
python test_x2_vs_v2fast.py --chancelm <src> --model m.npz --dxc dxc.exe [--h 90 --w 160 | --input lr.npy]"""
import argparse, pathlib, struct, subprocess, sys, tempfile
import numpy as np
import wgpu
HERE = pathlib.Path(__file__).resolve().parent
SH = HERE.parents[1] / "shaders" / "chancescale"
sys.path.insert(0, str(HERE)); sys.path.insert(0, str(HERE / "fastratio"))
ap = argparse.ArgumentParser()
ap.add_argument("--chancelm", required=True); ap.add_argument("--model", required=True); ap.add_argument("--dxc", default="dxc")
ap.add_argument("--h", type=int, default=90); ap.add_argument("--w", type=int, default=160); ap.add_argument("--input")
a = ap.parse_args(); sys.path.insert(0, a.chancelm)
from frmodel import FR
from export_fast_ratio import pack_table
from export_v2fast import pack_filters
from test_gpu_img import test_image
m = FR.load(a.model)
lr = np.load(a.input).astype(np.float64) if a.input else test_image(a.h, a.w)
h, w = lr.shape[:2]; H, W = 2 * h, 2 * w
dev = wgpu.gpu.request_adapter_sync(power_preference="high-performance").request_device_sync()
U, S, T = wgpu.BufferUsage, wgpu.ShaderStage, wgpu.TextureUsage
se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges)); ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
params = struct.pack("<8I4f4f2I2f2f2I", W, H, w, h, m.na, m.ns, m.nc, 1, *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1 / 255.0, 2.0, 2.0, 0, 0)
tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
lut = m.lut.astype(np.float32).tobytes()
tmp = pathlib.Path(tempfile.mkdtemp())

def run(shader, entry, tabwords):
    spv = tmp / (shader + ".spv")
    r = subprocess.run([a.dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", "-T", "cs_6_6", "-E", entry, str(SH / shader), "-Fo", str(spv)], capture_output=True, text=True)
    if r.returncode: raise SystemExit(r.stderr)
    pb = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
    tb = dev.create_buffer_with_data(data=tabwords.tobytes(), usage=U.UNIFORM)
    lb = dev.create_buffer_with_data(data=lut, usage=U.STORAGE)
    ob = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)
    ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}
    lay = dev.create_bind_group_layout(entries=[ent(0, buffer={"type": "uniform"}), ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
        ent(5, buffer={"type": "read-only-storage"}), ent(6, buffer={"type": "storage"}), ent(8, buffer={"type": "uniform"})])
    bg = dev.create_bind_group(layout=lay, entries=[{"binding": 0, "resource": {"buffer": pb, "offset": 0, "size": len(params)}}, {"binding": 1, "resource": tin.create_view()},
        {"binding": 5, "resource": {"buffer": lb, "offset": 0, "size": len(lut)}}, {"binding": 6, "resource": {"buffer": ob, "offset": 0, "size": ob.size}},
        {"binding": 8, "resource": {"buffer": tb, "offset": 0, "size": tb.size}}])
    p = dev.create_compute_pipeline(layout=dev.create_pipeline_layout(bind_group_layouts=[lay]), compute={"module": dev.create_shader_module(code=spv.read_bytes()), "entry_point": entry})
    e = dev.create_command_encoder(); cp = e.begin_compute_pass(); cp.set_pipeline(p); cp.set_bind_group(0, bg)
    cp.dispatch_workgroups((w + 15) // 16 if shader.endswith("v2fast.hlsl") else (W + 15) // 16, (h + 15) // 16 if shader.endswith("v2fast.hlsl") else (H + 15) // 16, 1); cp.end()
    rb = dev.create_buffer(size=W * H * 16, usage=U.COPY_DST | U.MAP_READ); e.copy_buffer_to_buffer(ob, 0, rb, 0, W * H * 16); dev.queue.submit([e.finish()])
    rb.map_sync(wgpu.MapMode.READ); return np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0

fl = m.filters.reshape(-1, 9)
t_fr = np.pad(pack_table(fl), (0, 72 * 32 - fl.shape[0] * 2))
t_v2 = np.pad(pack_filters(fl, "half"), (0, 72 * 20 - fl.shape[0] // 4 * 20))
g1 = run("chancescale_fast_ratio.hlsl", "CSFR", t_fr); g2 = run("chancescale_v2fast.hlsl", "CSV2", t_v2)
d = np.abs(g1 - g2)
print(f"{w}x{h} -> {W}x{H}: fast_ratio vs v2fast: mean abs diff {d.mean():.6f} /255, max {d.max():.4f}, array_equal {np.array_equal(g1, g2)}")
