// ======================================================================================================
// chanceframe_fast.hlsl: the same algorithm with the work spread over the card. Same cbuffer and buffers as
// chanceframe.hlsl (u0..u5, RWStructuredBuffer<float>); standalone so the engine can compile it from one string.
//   CSWithoutPix   interface cut out, one thread per pixel (exact as the literal one)
//   CSLumaHalf     brightness of the picture without interface, at HALF size (mean of 2 x 2), fused
//   CSSearchWG     block search, one 64-thread group per block, argmin by a reduction in groupshared (exact:
//                  the smallest cost wins, ties go to the first candidate, as the literal loop)
//   CSPickFused    per-pixel vector choice, tile 16 x 16 + halo, error of each candidate in groupshared and the
//                  window sum done separably (rows, then columns); window fixed at 5 (WINC)
//   CSFinalH       final sampling with the field at analysis size (FS = full size / analysis size)
// Passes of chanceframe.hlsl that are reused as they are: CSHud, CSGrow, CSTurn, CSShiftY, CSHalf, CSFinal.
// ======================================================================================================
// chanceframe.hlsl - ChanceFrame: frame generation from the past only (the frame half a step AFTER the last real
// one). FAST VARIANTS of the passes of chanceframe.hlsl (a literal port of ChanceLM's numpy reference (chancelm.framegen.flow.predict_pixels, HudMask) and of its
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
    uint ITER;  // final sampling: vector read again where the moving thing will be (1 = old behaviour)
    uint STRIDE;
    float FRAC;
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


#ifndef WINC
#define WINC 5
#endif
#define TILE (16 + 2 * WINC)

float lumaat(int y, int x) { int i = (y * int(W) + x) * 3; return A0[i] * 0.299 + A0[i + 1] * 0.587 + A0[i + 2] * 0.114; }
// the column a masked pixel takes its colour from: the nearest free pixel to the left, else the right one
int src_col(int y, int x)
{
    if (A1[y * int(W) + x] < 0.5) return x;
    int l = x - 1;
    while (l >= 0 && A1[y * int(W) + l] >= 0.5) l--;
    if (l >= 0) return l;
    int r = x + 1;
    while (r < int(W) && A1[y * int(W) + r] >= 0.5) r++;
    return min(r, int(W) - 1);
}

// u0 picture, u1 mask, u2 out (H x W x 3)
[numthreads(16, 16, 1)] void CSWithoutPix(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int s = src_col(int(id.y), int(id.x));
    for (int c = 0; c < 3; c++) A2[(id.y * W + id.x) * 3 + c] = A0[(id.y * W + s) * 3 + c];
}

// u0 picture, u1 mask, u2 out brightness (H/2 x W/2). Brightness first, then the mean of 2 x 2.
[numthreads(16, 16, 1)] void CSLumaHalf(uint3 id : SV_DispatchThreadID)
{
    uint h2 = H / 2, w2 = W / 2;
    if (id.x >= w2 || id.y >= h2) return;
    float s = 0.0;
    for (int j = 0; j < 2; j++)
        for (int i = 0; i < 2; i++)
        {
            int y = int(2 * id.y) + j, x = int(2 * id.x) + i;
            s += lumaat(y, src_col(y, x));
        }
    A2[id.y * w2 + id.x] = s / 4.0;
}

// ---- block search, one group per block. u0 older level, u1 newer level, u2 parent vectors, u3 out vectors.
// dispatch (blocks across, blocks down, 1)
groupshared float gv[64];
groupshared int gi[64];
groupshared float gs[8];
float sadw(int by, int bx, int vy, int vx)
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
int2 base_atw(int by, int bx, int BH, int BW)
{
    if (FIRST == 1u) return int2(0, 0);
    by = (by % BH + BH) % BH;
    bx = (bx % BW + BW) % BW;
    int yi = min(by * int(BS) * int(PH) / int(H), int(PH) - 1), xi = min(bx * int(BS) * int(PW) / int(W), int(PW) - 1);
    return int2(int(round(A2[(yi * int(PW) + xi) * 2] * 2.0)), int(round(A2[(yi * int(PW) + xi) * 2 + 1] * 2.0)));
}
float med5w(float a, float b, float c, float d, float e)
{
    float v[5] = { a, b, c, d, e };
    for (int i = 0; i < 5; i++)
        for (int j = i + 1; j < 5; j++)
            if (v[j] < v[i]) { float t = v[i]; v[i] = v[j]; v[j] = t; }
    return v[2];
}
[numthreads(64, 1, 1)] void CSSearchWG(uint3 gid : SV_GroupID, uint gt : SV_GroupIndex)
{
    int BH = int(H / BS), BW = int(W / BS);
    int bx = int(gid.x), by = int(gid.y);
    int2 c[5];
    c[0] = base_atw(by, bx, BH, BW); c[1] = base_atw(by, bx - 1, BH, BW); c[2] = base_atw(by, bx + 1, BH, BW);
    c[3] = base_atw(by - 1, bx, BH, BW); c[4] = base_atw(by + 1, bx, BH, BW);
    float my = med5w(float(c[0].x), float(c[1].x), float(c[2].x), float(c[3].x), float(c[4].x));
    float mx = med5w(float(c[0].y), float(c[1].y), float(c[2].y), float(c[3].y), float(c[4].y));
    int side = 2 * R + 1, per = side * side;
    int n = FIRST == 1u ? per : 5 * per; // at the coarsest level all five candidates are (0, 0): the first wins
    float best = 1e30;
    int bi = 0x7fffffff;
    for (int idx = int(gt); idx < n; idx += 64)
    {
        int k = idx / per, r = idx % per;
        int vy = c[k].x + r / side - R, vx = c[k].y + r % side - R;
        float s = sadw(by, bx, vy, vx) + LAM * float(BS) * (abs(float(vy) - my) + abs(float(vx) - mx));
        if (s < best) { best = s; bi = idx; }
    }
    gv[gt] = best; gi[gt] = bi;
    GroupMemoryBarrierWithGroupSync();
    for (uint st = 32; st > 0; st >>= 1)
    {
        if (gt < st)
        {
            uint o = gt + st;
            if (gv[o] < gv[gt] || (gv[o] == gv[gt] && gi[o] < gi[gt])) { gv[gt] = gv[o]; gi[gt] = gi[o]; }
        }
        GroupMemoryBarrierWithGroupSync();
    }
    int w = gi[0];
    int k = w / per, r = w % per;
    int2 outv = int2(c[k].x + r / side - R, c[k].y + r % side - R);
    if (SUB == 0u)
    {
        if (gt == 0) { A3[(by * BW + bx) * 2] = float(outv.x); A3[(by * BW + bx) * 2 + 1] = float(outv.y); }
        return;
    }
    // sub-pixel: the cost at the best and at +-1 along each axis, five threads
    if (gt < 5)
    {
        int2 o = gt == 0 ? int2(0, 0) : gt == 1 ? int2(-1, 0) : gt == 2 ? int2(1, 0) : gt == 3 ? int2(0, -1) : int2(0, 1);
        gs[gt] = sadw(by, bx, outv.x + o.x, outv.y + o.y);
    }
    GroupMemoryBarrierWithGroupSync();
    if (gt == 0)
    {
        float c0 = gs[0], cmy = gs[1], cpy = gs[2], cmx = gs[3], cpx = gs[4];
        float dy_ = cmy - 2.0 * c0 + cpy, dx_ = cmx - 2.0 * c0 + cpx;
        A3[(by * BW + bx) * 2] = float(outv.x) + clamp(dy_ > 1e-9 ? 0.5 * (cmy - cpy) / max(dy_, 1e-9) : 0.0, -0.5, 0.5);
        A3[(by * BW + bx) * 2 + 1] = float(outv.y) + clamp(dx_ > 1e-9 ? 0.5 * (cmx - cpx) / max(dx_, 1e-9) : 0.0, -0.5, 0.5);
    }
}

// ---- per-pixel vectors, fused. u0 older brightness (after the turn), u1 newer brightness, u2 block vectors,
// u3 out field (H x W x 2). H, W: the size of the brightness images (the analysis size).
float2 mvatf(int yi, int xi)
{
    int bw = int(W / BS);
    return float2(A2[(yi * bw + xi) * 2], A2[(yi * bw + xi) * 2 + 1]);
}
float2 candf(int k, int y, int x)
{
    int bh = int(H / BS), bw = int(W / BS);
    if (k == 0)
    {
        float cy = (float(y) + 0.5) / float(BS) - 0.5, cx = (float(x) + 0.5) / float(BS) - 0.5;
        int y0 = clamp(int(floor(cy)), 0, bh - 1), x0 = clamp(int(floor(cx)), 0, bw - 1);
        int y1 = min(y0 + 1, bh - 1), x1 = min(x0 + 1, bw - 1);
        float fy = clamp(cy - float(y0), 0.0, 1.0), fx = clamp(cx - float(x0), 0.0, 1.0);
        float2 a = mvatf(y0, x0) * (1.0 - fx) + mvatf(y0, x1) * fx;
        float2 b = mvatf(y1, x0) * (1.0 - fx) + mvatf(y1, x1) * fx;
        return a * (1.0 - fy) + b * fy;
    }
    int dy = (k - 1) / 3 - 1, dx = (k - 1) % 3 - 1;
    int by = min(y / int(BS), bh - 1), bx = min(x / int(BS), bw - 1);
    return mvatf(clamp(by + dy, 0, bh - 1), clamp(bx + dx, 0, bw - 1));
}
groupshared float et[TILE * TILE];
groupshared float rs[TILE * 16];
[numthreads(16, 16, 1)] void CSPickFused(uint3 gid : SV_GroupID, uint3 lid : SV_GroupThreadID, uint gt : SV_GroupIndex)
{
    int ox = int(gid.x) * 16 - WINC, oy = int(gid.y) * 16 - WINC;
    int lx = int(lid.x), ly = int(lid.y);
    float best = 1e30;
    int bk = 0;
    for (int k = 0; k < 10; k++)
    {
        for (int it = 0; it < (TILE * TILE + 255) / 256; it++) // fixed trip count (a sync follows)
        {
            int idx = int(gt) + it * 256;
            if (idx >= TILE * TILE) break;
            int y = clamp(oy + idx / TILE, 0, int(H) - 1), x = clamp(ox + idx % TILE, 0, int(W) - 1);
            float2 c = candf(k, y, x);
            et[idx] = abs(A1[y * int(W) + x] - samp_a0_1(0, float(y) - c.x, float(x) - c.y));
        }
        GroupMemoryBarrierWithGroupSync();
        for (int it2 = 0; it2 < (TILE * 16 + 255) / 256; it2++)
        {
            int idx2 = int(gt) + it2 * 256;
            if (idx2 >= TILE * 16) break;
            int r = idx2 / 16, cc = idx2 % 16;
            float s = 0.0;
            for (int j = 0; j < 2 * WINC + 1; j++) s += et[r * TILE + cc + j];
            rs[idx2] = s;
        }
        GroupMemoryBarrierWithGroupSync();
        float e = 0.0;
        for (int j = 0; j < 2 * WINC + 1; j++) e += rs[(ly + j) * 16 + lx];
        if (e < best) { best = e; bk = k; }
        GroupMemoryBarrierWithGroupSync();
    }
    int y = int(gid.y) * 16 + ly, x = int(gid.x) * 16 + lx;
    if (x >= int(W) || y >= int(H)) return;
    float2 c = candf(bk, y, x);
    A3[(y * int(W) + x) * 2] = c.x;
    A3[(y * int(W) + x) * 2 + 1] = c.y;
}

// ---- final sampling with a field of analysis size. H, W: output size; PH, PW: the field's size; FS: ratio.
// u0 picture without interface, u1 mask, u2 real newer frame, u3 field (PH x PW x 2), u4 out
float sampfield(int ch, float y, float x)
{
    // field index of full-size coordinate (pixel centres: full = FS * idx + (FS - 1) / 2)
    y = clamp((y + 0.5) / FS - 0.5, 0.0, float(PH - 1)); x = clamp((x + 0.5) / FS - 0.5, 0.0, float(PW - 1));
    int y0 = int(floor(y)), x0 = int(floor(x));
    int y1 = min(y0 + 1, int(PH) - 1), x1 = min(x0 + 1, int(PW) - 1);
    float fy = y - float(y0), fx = x - float(x0);
    float v00 = A3[(y0 * int(PW) + x0) * 2 + ch], v01 = A3[(y0 * int(PW) + x1) * 2 + ch];
    float v10 = A3[(y1 * int(PW) + x0) * 2 + ch], v11 = A3[(y1 * int(PW) + x1) * 2 + ch];
    return ((v00 * (1.0 - fx) + v01 * fx) * (1.0 - fy) + (v10 * (1.0 - fx) + v11 * fx) * fy) * FS;
}
[numthreads(16, 16, 1)] void CSFinalH(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= W || id.y >= H) return;
    int i = int(id.y * W + id.x);
    float2 t = TURN == 1u ? turned(float(id.y), float(id.x), DY) : float2(float(id.y), float(id.x));
    float2 q = t;
    for (uint it = 0; it < max(ITER, 1u); it++)
        q = float2(t.x - PART * sampfield(0, q.x, q.y), t.y - PART * sampfield(1, q.x, q.y));
    for (int c = 0; c < 3; c++) A4[i * 3 + c] = A1[i] > 0.5 ? A2[i * 3 + c] : samp_a0_3(c, q.x, q.y);
}
