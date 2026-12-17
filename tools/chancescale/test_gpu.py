"""Run the three ChanceScale HLSL passes on the GPU (Vulkan, through dxc -spirv and wgpu) and compare the
result with the numpy reference from ChanceLM.

    pip install wgpu numpy
    python tools/chancescale/test_gpu.py --chancelm <path to ChanceLM checkout>/src \
        --model <path>/chancescale_game.npz [--dxc <path to dxc.exe>]

The reference code and the model are not part of this repository (the ChanceLM repository is private).
"""

import argparse
import pathlib
import struct
import subprocess
import sys
import tempfile

import numpy as np
import wgpu

ROOT = pathlib.Path(__file__).resolve().parents[2]
SHADER = ROOT / "shaders" / "chancescale" / "chancescale.hlsl"


def compile_spirv(dxc: str, entry: str, out: pathlib.Path) -> bytes:
    cmd = [dxc, "-spirv", "-fspv-target-env=vulkan1.1", "-DCS_OUT_BUFFER", "-T", "cs_6_6", "-E", entry, str(SHADER), "-Fo", str(out)]
    subprocess.run(cmd, check=True, capture_output=True, text=True)
    return out.read_bytes()


def test_image(h: int, w: int) -> np.ndarray:
    """Synthetic picture 0..255 with edges, thin lines, gradients and a little noise."""
    rng = np.random.default_rng(7)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    img = np.zeros((h, w, 3))
    img[..., 0] = 90 + 60 * np.sin(xx / 9.0) + 30 * np.cos(yy / 7.0)
    img[..., 1] = 110 + 50 * np.sin((xx + yy) / 13.0)
    img[..., 2] = 80 + 70 * np.cos(xx / 21.0)
    img[h // 4 : h // 2, w // 5 : w // 2] = (220, 40, 40)
    img[h // 2 : 3 * h // 4, w // 2 : 4 * w // 5] = (30, 200, 230)
    r2 = (xx - w * 0.7) ** 2 + (yy - h * 0.3) ** 2
    img[r2 < (h * 0.18) ** 2] = (250, 250, 20)
    img[:, w // 3] = (255, 255, 255)  # one-pixel vertical line
    img[h // 8, :] = (10, 10, 10)  # one-pixel horizontal line
    img += rng.normal(0, 2.0, img.shape)
    return np.clip(img, 0, 255)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--chancelm", required=True, help="ChanceLM src folder (contains chancelm/)")
    ap.add_argument("--model", required=True)
    ap.add_argument("--dxc", default="dxc")
    ap.add_argument("--h", type=int, default=90)
    ap.add_argument("--w", type=int, default=160)
    a = ap.parse_args()
    sys.path.insert(0, a.chancelm)
    from chancelm.upscale import ChanceScale

    m = ChanceScale.load(a.model)
    assert m.s == 2 and m.p == 7 and len(m.str_edges) <= 4 and len(m.coh_edges) <= 4
    h, w = a.h, a.w
    H, W = 2 * h, 2 * w
    lr = test_image(h, w)
    ref = m.upscale(lr)

    dev = wgpu.gpu.request_adapter_sync(power_preference="high-performance").request_device_sync()
    print("GPU:", dev.adapter.info["device"])
    tmp = pathlib.Path(tempfile.mkdtemp())
    mods = {e: dev.create_shader_module(code=compile_spirv(a.dxc, e, tmp / f"{e}.spv")) for e in ("CSBase", "CSGrad", "CSApply")}

    se = list(m.str_edges) + [0.0] * (4 - len(m.str_edges))
    ce = list(m.coh_edges) + [0.0] * (4 - len(m.coh_edges))
    params = struct.pack("<8I4f4f2I2f", W, H, w, h, m.na, m.ns, m.nc, int(m.lut is not None),
                         *se, *ce, len(m.str_edges), len(m.coh_edges), 255.0, 1.0 / 255.0)
    U, S = wgpu.BufferUsage, wgpu.ShaderStage
    pbuf = dev.create_buffer_with_data(data=params, usage=U.UNIFORM)
    filt = dev.create_buffer_with_data(data=m.filters.astype(np.float32).tobytes(), usage=U.STORAGE)
    lut = m.lut if m.lut is not None else np.zeros(4, np.float32)
    lbuf = dev.create_buffer_with_data(data=np.asarray(lut, np.float32).tobytes(), usage=U.STORAGE)
    ycc = dev.create_buffer(size=H * W * 3 * 4, usage=U.STORAGE)
    jj = dev.create_buffer(size=H * W * 3 * 4, usage=U.STORAGE)

    T = wgpu.TextureUsage
    tin = dev.create_texture(size=(w, h, 1), format="rgba32float", usage=T.TEXTURE_BINDING | T.COPY_DST)
    rgba = np.concatenate([lr / 255.0, np.ones((h, w, 1))], axis=2).astype(np.float32)
    dev.queue.write_texture({"texture": tin}, rgba.tobytes(), {"bytes_per_row": w * 16, "rows_per_image": h}, (w, h, 1))
    obuf = dev.create_buffer(size=W * H * 16, usage=U.STORAGE | U.COPY_SRC)

    ent = lambda b, **k: {"binding": b, "visibility": S.COMPUTE, **k}  # noqa: E731
    layout = dev.create_bind_group_layout(entries=[
        ent(0, buffer={"type": "uniform"}),
        ent(1, texture={"sample_type": "unfilterable-float", "view_dimension": "2d"}),
        ent(2, buffer={"type": "storage"}),
        ent(3, buffer={"type": "storage"}),
        ent(4, buffer={"type": "read-only-storage"}),
        ent(5, buffer={"type": "read-only-storage"}),
        ent(6, buffer={"type": "storage"}),
    ])
    bg = dev.create_bind_group(layout=layout, entries=[
        {"binding": 0, "resource": {"buffer": pbuf, "offset": 0, "size": len(params)}},
        {"binding": 1, "resource": tin.create_view()},
        {"binding": 2, "resource": {"buffer": ycc, "offset": 0, "size": ycc.size}},
        {"binding": 3, "resource": {"buffer": jj, "offset": 0, "size": jj.size}},
        {"binding": 4, "resource": {"buffer": filt, "offset": 0, "size": filt.size}},
        {"binding": 5, "resource": {"buffer": lbuf, "offset": 0, "size": lbuf.size}},
        {"binding": 6, "resource": {"buffer": obuf, "offset": 0, "size": obuf.size}},
    ])
    pl = dev.create_pipeline_layout(bind_group_layouts=[layout])
    enc = dev.create_command_encoder()
    for e in ("CSBase", "CSGrad", "CSApply"):
        pipe = dev.create_compute_pipeline(layout=pl, compute={"module": mods[e], "entry_point": e})
        cp = enc.begin_compute_pass()
        cp.set_pipeline(pipe)
        cp.set_bind_group(0, bg)
        cp.dispatch_workgroups((W + 15) // 16, (H + 15) // 16, 1)
        cp.end()
    rb = dev.create_buffer(size=W * 16 * H, usage=U.COPY_DST | U.MAP_READ)
    enc.copy_buffer_to_buffer(obuf, 0, rb, 0, W * H * 16)
    dev.queue.submit([enc.finish()])
    rb.map_sync(wgpu.MapMode.READ)
    got = np.frombuffer(rb.read_mapped(), np.float32).reshape(H, W, 4)[..., :3] * 255.0

    d = np.abs(got - ref)
    print(f"size {w}x{h} -> {W}x{H}, LUT {'on' if m.lut is not None else 'off'}")
    print(f"mean abs diff {d.mean():.5f} /255, max {d.max():.3f}, pixels > 0.5: {100.0 * (d > 0.5).mean():.3f} %")
    ok = d.mean() < 0.05
    print("PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
