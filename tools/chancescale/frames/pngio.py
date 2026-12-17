"""PNG read/write that works with Pillow when it is installed and with numpy + zlib alone otherwise
(8 bit gray / RGB / palette-free RGBA, non-interlaced). The fallback reader is slow on Paeth-filtered rows
(about 1-2 s per 1280x720 frame); install Pillow for speed."""
import struct, zlib
import numpy as np

try:
    from PIL import Image
except ImportError:  # pragma: no cover
    Image = None


def imread(path):
    """-> uint8 (h, w, 3)"""
    if Image is not None:
        return np.asarray(Image.open(path).convert("RGB"))
    data = open(path, "rb").read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, ihdr = 8, [], None
    while pos < len(data):
        n, typ = struct.unpack(">I4s", data[pos : pos + 8])
        body = data[pos + 8 : pos + 8 + n]
        if typ == b"IHDR": ihdr = struct.unpack(">IIBBBBB", body)
        elif typ == b"IDAT": idat.append(body)
        pos += 12 + n
    w, h, depth, ctype, _, _, inter = ihdr
    assert depth == 8 and inter == 0 and ctype in (0, 2, 6), f"unsupported PNG (depth {depth}, type {ctype}, interlace {inter}); install Pillow"
    bpp = {0: 1, 2: 3, 6: 4}[ctype]
    raw = np.frombuffer(zlib.decompress(b"".join(idat)), np.uint8).reshape(h, 1 + w * bpp)
    stride = w * bpp
    out = np.zeros((h, stride), np.uint8)
    prev = np.zeros(stride, np.int32)
    for y in range(h):
        f, row = raw[y, 0], raw[y, 1:].astype(np.int32)
        if f == 0: cur = row
        elif f == 1:
            cur = np.zeros(stride, np.int32)
            for c in range(bpp):
                cur[c::bpp] = np.cumsum(row[c::bpp]) & 255
        elif f == 2: cur = (row + prev) & 255
        else:
            cur = row.copy(); pl, rl, cl = prev.tolist(), row.tolist(), cur.tolist()
            for i in range(stride):
                a = cl[i - bpp] if i >= bpp else 0
                b = pl[i]
                if f == 3: p = (a + b) >> 1
                else:
                    c = pl[i - bpp] if i >= bpp else 0
                    pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                    p = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                cl[i] = (rl[i] + p) & 255
            cur = np.array(cl, np.int32)
        out[y] = cur; prev = cur
    img = out.reshape(h, w, bpp)
    if ctype == 0: img = np.repeat(img, 3, 2)
    return np.ascontiguousarray(img[..., :3])


def imsave(path, arr):
    arr = np.ascontiguousarray(arr, np.uint8)
    if Image is not None:
        Image.fromarray(arr).save(path); return
    h, w = arr.shape[:2]
    raw = b"".join(b"\x00" + arr[y].tobytes() for y in range(h))
    def chunk(t, b): return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                           + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def _area_matrix(n_in, n_out):
    """Weights (n_out, n_in) of an exact area (box) average of n_in samples into n_out cells; works for non-integer ratios."""
    e = np.arange(n_out + 1) * (n_in / n_out)
    lo, hi = np.floor(e[:-1]), np.ceil(e[1:])
    m = np.zeros((n_out, n_in))
    for i in range(n_out):
        for j in range(int(lo[i]), int(hi[i])):
            m[i, j] = max(0.0, min(e[i + 1], j + 1) - max(e[i], j))
    return m / m.sum(1, keepdims=True)


def resize_area(img, h, w):
    """Area average of an (H, W, 3) float picture to (h, w)."""
    return np.einsum("ay,bx,yxc->abc", _area_matrix(img.shape[0], h), _area_matrix(img.shape[1], w), img, optimize=True)
