// ChanceScale x2: a counted upscaler (no neural network). HLSL port of the three passes of
// ChanceLM src/chancelm/upscale_gpu.py (MatyanKass/ChanceLM), which match the numpy reference.
//
// FUSED variant: one entry point CSMain, no Ycc / JJ buffers. A group of GS x GS output pixels keeps
// in groupshared memory: the input YCbCr tile, the cubic-upscaled luma tile (GS+6)^2 (the 7x7 patch
// needs +-3) and, with TILE_GRAD, the gradient-product tile (GS+4)^2 (the 5x5 blur needs +-2).
// Defines: GS (8 or 16, default 16), TILE_GRAD (tile the gradient products).
// Dispatch ceil(OutW/GS) x ceil(OutH/GS) groups, one pass.
//
// Units: the model was trained on 0..255 pictures. InScale turns the input into 0..255 (255 for a
// 0..1 input) and OutScale turns the result back (1/255). The input must be display-referred (after
// tone mapping); do not feed linear HDR.

#ifdef __spirv__
#define VKB(n) [[vk::binding(n, 0)]]
#define VKF [[vk::image_format("rgba32f")]]
#else
#define VKB(n)
#define VKF
#endif

cbuffer Params : register(b0)
{
    uint  OutW;
    uint  OutH;
    uint  InW;
    uint  InH;
    uint  NA;        // angle buckets (16)
    uint  NS;        // strength buckets (5 in the shipped models)
    uint  NC;        // coherence buckets (3)
    uint  UseLut;    // 1: add the pattern-table correction
    float4 StrEdges; // strength bucket edges (up to 4 used, count in NSE)
    float4 CohEdges; // coherence bucket edges (count in NCE)
    uint  NSE;
    uint  NCE;
    float InScale;
    float OutScale;
};

VKB(1) Texture2D<float4>             InColor : register(t0);
// bindings 2 and 3 (Ycc, JJ) are not used by the fused shader
VKB(4) StructuredBuffer<float>       Filters : register(t1);
VKB(5) StructuredBuffer<float>       Lut     : register(t2);
#ifdef CS_OUT_BUFFER
// Test build (tools/chancescale/test_gpu.py): write the result to a buffer instead of a texture.
VKB(6) RWStructuredBuffer<float4>    OutBuf  : register(u2);
#define STORE_OUT(x, y, v) OutBuf[(uint)(y) * OutW + (uint)(x)] = (v)
#else
VKB(6) VKF RWTexture2D<float4>      Out     : register(u2);
#define STORE_OUT(x, y, v) Out[uint2((uint)(x), (uint)(y))] = (v)
#endif


#ifndef GS
#define GS 16
#endif
#define LT (GS + 6)       // luma tile side
#define GT (GS + 4)       // gradient tile side
#define IT (GS / 2 + 6)   // input tile side

static const float PI = 3.14159265358979323846;

groupshared float  sY[LT * LT];   // cubic luma tile, origin (ox0-3, oy0-3), clamped coordinates
groupshared float3 sIn[IT * IT];  // input YCbCr tile, origin (ox0/2-3, oy0/2-3), clamped coordinates
#ifdef TILE_GRAD
groupshared float3 sJ[GT * GT];   // gradient products, origin (ox0-2, oy0-2), clamped coordinates
#endif

float3 YccAt(int y, int x)
{
    float3 c = InColor.Load(int3(x, y, 0)).rgb * InScale;
    return float3(dot(c, float3(0.299, 0.587, 0.114)),
                  dot(c, float3(-0.168736, -0.331264, 0.5)),
                  dot(c, float3(0.5, -0.418688, -0.081312)));
}

// Keys a=-0.5 weights at the x2 phases (weights sum to exactly 1): even output row/col uses taps
// k-2..k+1 and odd uses k-1..k+2 of input index k = out>>1.
static const float4 CW[2] = { float4(-0.0234375, 0.2265625, 0.8671875, -0.0703125),
                              float4(-0.0703125, 0.8671875, 0.2265625, -0.0234375) };

// luma at output pixel (Y, X) (inside the image), from the input tile
float CubicY(int Y, int X, int iy0, int ix0)
{
    int py = Y & 1, px = X & 1;
    int r0 = (Y >> 1) - 2 + py - iy0, c0 = (X >> 1) - 2 + px - ix0;
    float4 wy = CW[py], wx = CW[px];
    float acc = 0.0;
    [unroll] for (int j = 0; j < 4; j++)
    {
        float row = 0.0;
        [unroll] for (int i = 0; i < 4; i++) row += wx[i] * sIn[(r0 + j) * IT + c0 + i].x;
        acc += wy[j] * row;
    }
    return acc;
}

float3 CubicYcc(int Y, int X, int iy0, int ix0)
{
    int py = Y & 1, px = X & 1;
    int r0 = (Y >> 1) - 2 + py - iy0, c0 = (X >> 1) - 2 + px - ix0;
    float4 wy = CW[py], wx = CW[px];
    float3 acc = 0.0;
    [unroll] for (int j = 0; j < 4; j++)
    {
        float3 row = 0.0;
        [unroll] for (int i = 0; i < 4; i++) row += wx[i] * sIn[(r0 + j) * IT + c0 + i];
        acc += wy[j] * row;
    }
    return acc;
}

// gradient products at image pixel (cy, cx) from the luma tile (origin ty0, tx0), np.gradient rules
float3 GradAt(int cy, int cx, int ty0, int tx0, int H, int W)
{
    int r = cy - ty0, c = cx - tx0;
    float gy = (cy == 0) ? sY[(r + 1) * LT + c] - sY[r * LT + c]
             : (cy == H - 1) ? sY[r * LT + c] - sY[(r - 1) * LT + c]
             : 0.5 * (sY[(r + 1) * LT + c] - sY[(r - 1) * LT + c]);
    float gx = (cx == 0) ? sY[r * LT + c + 1] - sY[r * LT + c]
             : (cx == W - 1) ? sY[r * LT + c] - sY[r * LT + c - 1]
             : 0.5 * (sY[r * LT + c + 1] - sY[r * LT + c - 1]);
    return float3(gx * gx, gy * gy, gx * gy);
}

[numthreads(GS, GS, 1)]
void CSMain(uint3 gid : SV_GroupID, uint3 tid3 : SV_GroupThreadID, uint tid : SV_GroupIndex)
{
    const int W = (int)OutW, H = (int)OutH, w = (int)InW, h = (int)InH;
    const int ox0 = (int)gid.x * GS, oy0 = (int)gid.y * GS;
    const int ix0 = ox0 / 2 - 3, iy0 = oy0 / 2 - 3;
    const int NT = GS * GS;

    // 1. input tile (clamped), YCbCr
    for (int i = (int)tid; i < IT * IT; i += NT)
    {
        int ry = i / IT, rx = i - ry * IT;
        sIn[i] = YccAt(clamp(iy0 + ry, 0, h - 1), clamp(ix0 + rx, 0, w - 1));
    }
    GroupMemoryBarrierWithGroupSync();

    // 2. cubic luma tile (clamped output coordinates)
    for (int i = (int)tid; i < LT * LT; i += NT)
    {
        int ry = i / LT, rx = i - ry * LT;
        sY[i] = CubicY(clamp(oy0 - 3 + ry, 0, H - 1), clamp(ox0 - 3 + rx, 0, W - 1), iy0, ix0);
    }
    GroupMemoryBarrierWithGroupSync();

#ifdef TILE_GRAD
    // 3. gradient-product tile
    for (int i = (int)tid; i < GT * GT; i += NT)
    {
        int ry = i / GT, rx = i - ry * GT;
        sJ[i] = GradAt(clamp(oy0 - 2 + ry, 0, H - 1), clamp(ox0 - 2 + rx, 0, W - 1), oy0 - 3, ox0 - 3, H, W);
    }
    GroupMemoryBarrierWithGroupSync();
#endif

    const int x = ox0 + (int)tid3.x, y = oy0 + (int)tid3.y;
    const int xc = min(x, W - 1), yc = min(y, H - 1);
    const int tx = (int)tid3.x, ty = (int)tid3.y;

    // 5-tap binomial blur of the gradient products (edge pixels repeat)
    static const float k5[5] = { 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };
    float3 J = 0.0;
    [unroll] for (int j = -2; j <= 2; j++)
        [unroll] for (int i = -2; i <= 2; i++)
        {
            int cy = clamp(yc + j, 0, H - 1), cx = clamp(xc + i, 0, W - 1);
#ifdef TILE_GRAD
            float3 g = sJ[(cy - (oy0 - 2)) * GT + cx - (ox0 - 2)];
#else
            float3 g = GradAt(cy, cx, oy0 - 3, ox0 - 3, H, W);
#endif
            J += k5[j + 2] * k5[i + 2] * g;
        }
    float tr = J.x + J.y;
    float dif = sqrt((J.x - J.y) * (J.x - J.y) + 4.0 * J.z * J.z);
    float l1 = (tr + dif) * 0.5, l2 = (tr - dif) * 0.5;
    float ang = 0.5 * atan2(2.0 * J.z, J.x - J.y);
    int a = (int)floor((ang + 0.5 * PI) / PI * (float)NA) % (int)NA;
    float sq1 = sqrt(max(l1, 0.0)), sq2 = sqrt(max(l2, 0.0));
    int st = 0;
    float se[4] = { StrEdges.x, StrEdges.y, StrEdges.z, StrEdges.w };
    [unroll] for (int ks = 0; ks < 4; ks++) if ((uint)ks < NSE && se[ks] < sq1) st++;
    float coh = (sq1 - sq2) / (sq1 + sq2 + 1e-9);
    int c = 0;
    float ce[4] = { CohEdges.x, CohEdges.y, CohEdges.z, CohEdges.w };
    [unroll] for (int kc = 0; kc < 4; kc++) if ((uint)kc < NCE && ce[kc] < coh) c++;
    int ph = (y % 2) * 2 + (x % 2);
    uint b = (uint)((((a * (int)NS + st) * (int)NC + c) * 4) + ph);

    // one 7x7 filter on the cubic-upscaled luma
    float v = 0.0;
    [unroll] for (int fj = 0; fj < 7; fj++)
        [unroll] for (int fi = 0; fi < 7; fi++)
            v += Filters[b * 49 + (uint)(fj * 7 + fi)] * sY[(ty + fj) * LT + tx + fi];

    if (UseLut == 1)
    {
        int ly = yc / 2, lx = xc / 2;
        float c0 = sIn[(ly - iy0) * IT + lx - ix0].x;
        static const int2 off[8] = { int2(-1, 0), int2(0, -1), int2(0, 1), int2(1, 0),
                                     int2(-1, -1), int2(-1, 1), int2(1, -1), int2(1, 1) };
        uint key = 0;
        [unroll] for (int k = 0; k < 8; k++)
        {
            int ny = clamp(ly + off[k].x, 0, h - 1), nx = clamp(lx + off[k].y, 0, w - 1);
            float d = sIn[(ny - iy0) * IT + nx - ix0].x - c0;
            uint q = (d >= -16.0 ? 1 : 0) + (d >= -4.0 ? 1 : 0) + (d >= 4.0 ? 1 : 0) + (d >= 16.0 ? 1 : 0);
            key = key * 5 + q;
        }
        v += Lut[key * 4 + (uint)ph];
    }

    if (x < W && y < H)
    {
        float3 cc = CubicYcc(y, x, iy0, ix0);
        float cb = cc.y, cr = cc.z;
        float3 rgb = float3(v + 1.402 * cr,
                            v - 0.344136 * cb - 0.714136 * cr,
                            v + 1.772 * cb);
        STORE_OUT(x, y, float4(clamp(rgb, 0.0, 255.0) * OutScale, 1.0));
    }
}
