// chanceframe.hlsl - ChanceFrame: frame generation from the past only (the frame half a step AFTER the last real
// one). LITERAL PORT of ChanceLM's numpy reference (chancelm.framegen.flow.predict_pixels, HudMask) and of its
// GLSL port (gpu.py), pass by pass, same rounding, same order of candidates, same clamping at the picture edges,
// so tools/chanceframe/test_gpu.py can compare the two directly. The fast variants are in chanceframe_fast.hlsl.
//
// Written for D3DCompile cs_5_1 (the engine compiles at run time) and dxc cs_6_6 -spirv (the test harness).
// One file, one entry point per pass. Every buffer is a RWStructuredBuffer<float> (u0..u5); pictures are
// (H * W * 3) floats 0..255, one-channel images (H * W), vector fields (rows * cols * 2) as (dy, dx).
// Vectors follow flow.py: the content at (y, x) of the NEWER frame was at (y - vy, x - vx) in the older one.

cbuffer C : register(b0)
{
    uint H;     // size of the image this pass works on (the level, for the pyramid passes)
    uint W;
    uint BS;    // block size of the level
    int R;      // search radius
    float LAM;  // price per pixel of difference from the neighbours' median
    uint FIRST; // coarsest level: no parent vectors
    uint PH;    // parent grid rows / columns
    uint PW;
    uint SUB;   // sub-pixel step (finest level only)
    uint WIN;   // half window of the per-pixel choice
    uint TURN;  // 1: a camera turn is applied
    uint MOVED; // 1: the picture moved enough to teach the interface mask
    float ANG;  // camera turn (radians), horizon change (pixels), focal length (pixels)
    float DY;
    float F;
    float PART; // how far on to go (0.5: half a step after the last real frame)
    float TOL;  // interface mask: brightness tolerance, evidence needed
    uint NEED;
    uint RAD;   // growing radius
    float FS;   // fast variant: full size / analysis size
    uint ITER;  // final sampling: how often the vector is read again where the moving thing will be (1 = old behaviour)
    uint STRIDE; // CSMoved: every STRIDE-th pixel in x and y is looked at
    float FRAC; // CSMoved: share of looked-at pixels that must have changed for the picture to count as moving
    uint PAD0;
};

RWStructuredBuffer<float> A0 : register(u0);
RWStructuredBuffer<float> A1 : register(u1);
RWStructuredBuffer<float> A2 : register(u2);
RWStructuredBuffer<float> A3 : register(u3);
RWStructuredBuffer<float> A4 : register(u4);
RWStructuredBuffer<float> A5 : register(u5);

// bilinear fetch with flow._sample's clamping, from buffer BUF with CC channels (image H x W)
#define DEFSAMP(NAME, BUF, CC)                                                                                   \
    float NAME(int ch, float y, float x)                                                                         \
    {                                                                                                            \
        y = clamp(y, 0.0, float(H - 1));                                                                         \
        x = clamp(x, 0.0, float(W - 1));                                                                         \
        int y0 = int(floor(y)), x0 = int(floor(x));                                                              \
        int y1 = min(y0 + 1, int(H) - 1), x1 = min(x0 + 1, int(W) - 1);                                          \
        float fy = y - float(y0), fx = x - float(x0);                                                            \
        float v00 = BUF[(y0 * int(W) + x0) * CC + ch], v01 = BUF[(y0 * int(W) + x1) * CC + ch];                  \
        float v10 = BUF[(y1 * int(W) + x0) * CC + ch], v11 = BUF[(y1 * int(W) + x1) * CC + ch];                  \
        return (v00 * (1.0 - fx) + v01 * fx) * (1.0 - fy) + (v10 * (1.0 - fx) + v11 * fx) * fy;                  \
    }
DEFSAMP(samp_a0_1, A0, 1)
DEFSAMP(samp_a0_3, A0, 3)
DEFSAMP(samp_a3_2, A3, 2)

// flow.turn_coords: where output pixel (yy, xx) takes its value from after a camera turn (ANG, DY, F)
float2 turned(float yy, float xx, float dy)
{
    yy = yy - dy;
    float x = xx - float(W) / 2.0 + 0.5, y = yy - float(H) / 2.0 + 0.5;
    float a0 = atan(x / F), a = a0 + ANG;
    return float2(y * cos(a0) / cos(a) + float(H) / 2.0 - 0.5, F * tan(a) + float(W) / 2.0 - 0.5);
}

// ---- 1. the interface cut out of a picture: a masked pixel takes the nearest free one to its left (else right).
// u0 picture, u1 mask (1 = interface), u2 out. One thread per row.
[numthreads(64, 1, 1)] void CSWithout(uint3 id : SV_DispatchThreadID)
{
    int y = int(id.x);
    if (y >= int(H)) return;
    int last = -1;
    for (int x = 0; x < int(W); x++)
    {
        if (A1[y * int(W) + x] < 0.5) last = x;
        int src = last;
        if (src < 0)
        {
            src = int(W) - 1;
            for (int k = x; k < int(W); k++)
                if (A1[y * int(W) + k] < 0.5) { src = k; break; }
        }
        for (int c = 0; c < 3; c++) A2[(y * int(W) + x) * 3 + c] = A0[(y * int(W) + src) * 3 + c];
    }
}

// ---- 2. brightness (flow.luma). u0 picture, u1 out
[numthreads(16, 16, 1)] void CSLuma(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int i = int(id.y * W + id.x) * 3;
    A1[id.y * W + id.x] = A0[i] * 0.299 + A0[i + 1] * 0.587 + A0[i + 2] * 0.114;
}

// ---- 3. the camera turn on brightness (flow.turn), then the horizon shift (flow.shift_y(-dy)), two samplings as
// numpy does. u0 in, u1 out.
[numthreads(16, 16, 1)] void CSTurn(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    float2 s = turned(float(id.y), float(id.x), 0.0); // flow.turn has no horizon shift of its own
    A1[id.y * W + id.x] = samp_a0_1(0, s.x, s.y);
}
[numthreads(16, 16, 1)] void CSShiftY(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    A1[id.y * W + id.x] = samp_a0_1(0, float(id.y) - DY, float(id.x));
}

// ---- 4. pyramid: mean of 2 x 2. u0 level (H x W), u1 half level (H/2 x W/2)
[numthreads(16, 16, 1)] void CSHalf(uint3 id : SV_DispatchThreadID)
{
    uint h2 = H / 2, w2 = W / 2;
    if (id.x >= w2 || id.y >= h2) return;
    uint y = 2 * id.y, x = 2 * id.x;
    A1[id.y * w2 + id.x] = (A0[y * W + x] + A0[y * W + x + 1] + A0[(y + 1) * W + x] + A0[(y + 1) * W + x + 1]) / 4.0;
}

// ---- 5. block search at one level (flow.motion_pyramid). One thread per block.
// u0 older level, u1 newer level, u2 parent vectors (PH x PW x 2), u3 out vectors (bh x bw x 2)
float sad(int by, int bx, int vy, int vx)
{
    float s = 0.0;
    for (int j = 0; j < int(BS); j++)
        for (int i = 0; i < int(BS); i++)
        {
            int y = by * int(BS) + j, x = bx * int(BS) + i;
            int sy = clamp(y - vy, 0, int(H) - 1), sx = clamp(x - vx, 0, int(W) - 1);
            s += abs(A1[y * int(W) + x] - A0[sy * int(W) + sx]);
        }
    return s;
}
int2 base_at(int by, int bx, int BH, int BW)
{
    if (FIRST == 1u) return int2(0, 0);
    by = (by % BH + BH) % BH; // np.roll wraps around
    bx = (bx % BW + BW) % BW;
    int yi = min(by * int(BS) * int(PH) / int(H), int(PH) - 1), xi = min(bx * int(BS) * int(PW) / int(W), int(PW) - 1);
    return int2(int(round(A2[(yi * int(PW) + xi) * 2] * 2.0)), int(round(A2[(yi * int(PW) + xi) * 2 + 1] * 2.0)));
}
float med5(float a, float b, float c, float d, float e)
{
    float v[5] = { a, b, c, d, e };
    for (int i = 0; i < 5; i++)
        for (int j = i + 1; j < 5; j++)
            if (v[j] < v[i]) { float t = v[i]; v[i] = v[j]; v[j] = t; }
    return v[2];
}
[numthreads(8, 8, 1)] void CSSearch(uint3 id : SV_DispatchThreadID)
{
    int BH = int(H / BS), BW = int(W / BS);
    int bx = int(id.x), by = int(id.y);
    if (bx >= BW || by >= BH) return;
    int2 c[5];
    c[0] = base_at(by, bx, BH, BW); c[1] = base_at(by, bx - 1, BH, BW); c[2] = base_at(by, bx + 1, BH, BW);
    c[3] = base_at(by - 1, bx, BH, BW); c[4] = base_at(by + 1, bx, BH, BW);
    float my = med5(float(c[0].x), float(c[1].x), float(c[2].x), float(c[3].x), float(c[4].x));
    float mx = med5(float(c[0].y), float(c[1].y), float(c[2].y), float(c[3].y), float(c[4].y));
    float best = 1e30;
    int2 outv = c[0];
    for (int k = 0; k < 5; k++)
        for (int oy = -R; oy <= R; oy++)
            for (int ox = -R; ox <= R; ox++)
            {
                int vy = c[k].x + oy, vx = c[k].y + ox;
                float s = sad(by, bx, vy, vx) + LAM * float(BS) * (abs(float(vy) - my) + abs(float(vx) - mx));
                if (s < best) { best = s; outv = int2(vy, vx); }
            }
    float2 v = float2(outv);
    if (SUB == 1u)
    {
        // parabola through the costs around the best, one axis at a time (axis 0: dy, axis 1: dx)
        float c0 = sad(by, bx, outv.x, outv.y);
        float cmy = sad(by, bx, outv.x - 1, outv.y), cpy = sad(by, bx, outv.x + 1, outv.y);
        float cmx = sad(by, bx, outv.x, outv.y - 1), cpx = sad(by, bx, outv.x, outv.y + 1);
        float dy_ = cmy - 2.0 * c0 + cpy, dx_ = cmx - 2.0 * c0 + cpx;
        v.x += clamp(dy_ > 1e-9 ? 0.5 * (cmy - cpy) / max(dy_, 1e-9) : 0.0, -0.5, 0.5);
        v.y += clamp(dx_ > 1e-9 ? 0.5 * (cmx - cpx) / max(dx_, 1e-9) : 0.0, -0.5, 0.5);
    }
    A3[(by * BW + bx) * 2] = v.x;
    A3[(by * BW + bx) * 2 + 1] = v.y;
}

// ---- 6. per-pixel vectors (flow.pixel_field): 10 candidates (the smooth field, the vectors of the own and the 8
// neighbouring blocks), the one whose window of (2 WIN + 1)^2 pixels matches best. Level 0 only.
float2 mvat(int yi, int xi)
{
    int bw = int(W / BS);
    return float2(A2[(yi * bw + xi) * 2], A2[(yi * bw + xi) * 2 + 1]);
}
float2 cand(int k, int y, int x)
{
    int bh = int(H / BS), bw = int(W / BS);
    if (k == 0) // flow.dense: bilinear between block centres
    {
        float cy = (float(y) + 0.5) / float(BS) - 0.5, cx = (float(x) + 0.5) / float(BS) - 0.5;
        int y0 = clamp(int(floor(cy)), 0, bh - 1), x0 = clamp(int(floor(cx)), 0, bw - 1);
        int y1 = min(y0 + 1, bh - 1), x1 = min(x0 + 1, bw - 1);
        float fy = clamp(cy - float(y0), 0.0, 1.0), fx = clamp(cx - float(x0), 0.0, 1.0);
        float2 a = mvat(y0, x0) * (1.0 - fx) + mvat(y0, x1) * fx;
        float2 b = mvat(y1, x0) * (1.0 - fx) + mvat(y1, x1) * fx;
        return a * (1.0 - fy) + b * fy;
    }
    int dy = (k - 1) / 3 - 1, dx = (k - 1) % 3 - 1;
    int by = min(y / int(BS), bh - 1), bx = min(x / int(BS), bw - 1);
    return mvat(clamp(by + dy, 0, bh - 1), clamp(bx + dx, 0, bw - 1));
}
// u0 older brightness (after the turn), u1 newer brightness, u2 block vectors, u3 out errors (10 x H x W)
[numthreads(16, 16, 1)] void CSCandErr(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int n = int(H * W), i = int(id.y * W + id.x);
    for (int k = 0; k < 10; k++)
    {
        float2 c = cand(k, int(id.y), int(id.x));
        A3[k * n + i] = abs(A1[i] - samp_a0_1(0, float(id.y) - c.x, float(id.x) - c.y));
    }
}
// u0 errors, u2 block vectors, u3 out field (H x W x 2)
[numthreads(16, 16, 1)] void CSPick(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int n = int(H * W), y = int(id.y), x = int(id.x), win = int(WIN);
    float best = 1e30;
    int bk = 0;
    for (int k = 0; k < 10; k++)
    {
        float e = 0.0;
        for (int dy = -win; dy <= win; dy++)
            for (int dx = -win; dx <= win; dx++)
                e += A0[k * n + clamp(y + dy, 0, int(H) - 1) * int(W) + clamp(x + dx, 0, int(W) - 1)];
        if (e < best) { best = e; bk = k; }
    }
    float2 c = cand(bk, y, x);
    A3[(y * int(W) + x) * 2] = c.x;
    A3[(y * int(W) + x) * 2 + 1] = c.y;
}

// ---- 7. one sampling: the field read at the turned place, the picture taken from there minus PART x field,
// the interface kept from the real frame. u0 picture without interface, u1 mask, u2 real newer frame, u3 field, u4 out
[numthreads(16, 16, 1)] void CSFinal(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int i = int(id.y * W + id.x);
    float2 t = TURN == 1u ? turned(float(id.y), float(id.x), DY) : float2(float(id.y), float(id.x));
    float2 q = t; // the vector is read where the moving thing will be: q = t - PART * field(q), ITER times
    for (uint it = 0; it < max(ITER, 1u); it++)
        q = float2(t.x - PART * samp_a3_2(0, q.x, q.y), t.y - PART * samp_a3_2(1, q.x, q.y));
    for (int c = 0; c < 3; c++) A4[i * 3 + c] = A1[i] > 0.5 ? A2[i * 3 + c] : samp_a0_3(c, q.x, q.y);
}

// ---- 8. the interface mask (flow.HudMask): u0 older picture, u1 newer, u2 score (H x W, kept between frames),
// u3 mask before growing
[numthreads(16, 16, 1)] void CSHud(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int i = int(id.y * W + id.x);
    float s = A2[i];
    if (MOVED == 1u)
    {
        float lp = A0[i * 3] * 0.299 + A0[i * 3 + 1] * 0.587 + A0[i * 3 + 2] * 0.114;
        float lc = A1[i * 3] * 0.299 + A1[i * 3 + 1] * 0.587 + A1[i * 3 + 2] * 0.114;
        s = abs(lc - lp) < TOL ? min(s + 1.0, 3.0 * float(NEED)) : s - 2.0;
        s = max(s, 0.0);
        A2[i] = s;
    }
    A3[i] = s >= float(NEED) ? 1.0 : 0.0;
}
// ---- 8b. did the picture move? u0 older picture, u1 newer, u2 out (1 float: 1 / 0). One group of 256 threads over
// every STRIDE-th pixel; moving = at least FRAC of them changed brightness by TOL or more (improve.HudMask2).
groupshared float gs_moved[256];
[numthreads(256, 1, 1)] void CSMoved(uint3 tid : SV_GroupThreadID)
{
    uint cols = (W + STRIDE - 1) / STRIDE, rows = (H + STRIDE - 1) / STRIDE, n = rows * cols;
    float cnt = 0.0;
    for (uint k = tid.x; k < n; k += 256)
    {
        int i = int((k / cols) * STRIDE * W + (k % cols) * STRIDE);
        float lp = A0[i * 3] * 0.299 + A0[i * 3 + 1] * 0.587 + A0[i * 3 + 2] * 0.114;
        float lc = A1[i * 3] * 0.299 + A1[i * 3 + 1] * 0.587 + A1[i * 3 + 2] * 0.114;
        cnt += abs(lc - lp) >= TOL ? 1.0 : 0.0;
    }
    gs_moved[tid.x] = cnt;
    GroupMemoryBarrierWithGroupSync();
    for (uint st = 128; st > 0; st >>= 1)
    {
        if (tid.x < st) gs_moved[tid.x] += gs_moved[tid.x + st];
        GroupMemoryBarrierWithGroupSync();
    }
    if (tid.x == 0) A2[0] = gs_moved[0] >= FRAC * float(n) ? 1.0 : 0.0;
}
// u0 older, u1 newer, u2 score, u3 mask before growing, u4 moved flag (CSMoved): CSHud with the picture's own idea of "moved"
[numthreads(16, 16, 1)] void CSHud2(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int i = int(id.y * W + id.x);
    float s = A2[i];
    if (A4[0] > 0.5)
    {
        float lp = A0[i * 3] * 0.299 + A0[i * 3 + 1] * 0.587 + A0[i * 3 + 2] * 0.114;
        float lc = A1[i * 3] * 0.299 + A1[i * 3 + 1] * 0.587 + A1[i * 3 + 2] * 0.114;
        s = abs(lc - lp) < TOL ? min(s + 1.0, 3.0 * float(NEED)) : s - 2.0;
        s = max(s, 0.0);
        A2[i] = s;
    }
    A3[i] = s >= float(NEED) ? 1.0 : 0.0;
}
// u0 mask, u1 grown by RAD pixels (flow.grow)
[numthreads(16, 16, 1)] void CSGrow(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    float m = 0.0;
    for (int dy = -int(RAD); dy <= int(RAD); dy++)
        for (int dx = -int(RAD); dx <= int(RAD); dx++)
        {
            int yy = int(id.y) + dy, xx = int(id.x) + dx;
            if (yy >= 0 && yy < int(H) && xx >= 0 && xx < int(W)) m = max(m, A0[yy * int(W) + xx]);
        }
    A1[id.y * W + id.x] = m;
}
