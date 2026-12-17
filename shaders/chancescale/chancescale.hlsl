// ChanceScale x2: a counted upscaler (no neural network). HLSL port of the three passes of
// ChanceLM src/chancelm/upscale_gpu.py (MatyanKass/ChanceLM), which match the numpy reference.
//
// Pass 1 CSBase : cubic x2 (Keys a=-0.5) of the input in YCbCr           -> Ycc  (H*W*3 floats)
// Pass 2 CSGrad : gradient products gx*gx, gy*gy, gx*gy of Y             -> JJ   (H*W*3 floats)
// Pass 3 CSApply: structure-tensor hash, one 7x7 filter per pixel, the 3x3-pattern correction
//                 table, back to RGB                                     -> Out
// Dispatch each pass with ceil(OutW/16) x ceil(OutH/16) groups; put a UAV barrier between passes.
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
#ifdef PACKYCC
// Y and Cb as two halves in one uint at [p], Cr as a float at [H*W + p]
VKB(2) RWStructuredBuffer<uint>      Ycc     : register(u0);
#else
VKB(2) RWStructuredBuffer<float>     Ycc     : register(u0);
#endif
#ifdef PACKJJ
// gx*gx, gy*gy as two halves at [2p], gx*gy as a half at [2p+1]
VKB(3) RWStructuredBuffer<uint>      JJ      : register(u1);
#else
VKB(3) RWStructuredBuffer<float>     JJ      : register(u1);
#endif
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

#ifndef GROUP_X
#define GROUP_X 16
#endif
#ifndef GROUP_Y
#define GROUP_Y 16
#endif

static const float PI = 3.14159265358979323846;

float Kc(float x)
{
    x = abs(x);
    const float a = -0.5;
    if (x <= 1.0) return (a + 2.0) * x * x * x - (a + 3.0) * x * x + 1.0;
    if (x < 2.0)  return a * x * x * x - 5.0 * a * x * x + 8.0 * a * x - 4.0 * a;
    return 0.0;
}

float3 YccAt(int y, int x)
{
    float3 c = InColor.Load(int3(x, y, 0)).rgb * InScale;
    return float3(dot(c, float3(0.299, 0.587, 0.114)),
                  dot(c, float3(-0.168736, -0.331264, 0.5)),
                  dot(c, float3(0.5, -0.418688, -0.081312)));
}

float LumAt(int y, int x)
{
    float3 c = InColor.Load(int3(x, y, 0)).rgb * InScale;
    return dot(c, float3(0.299, 0.587, 0.114));
}


// ---- storage accessors (float or packed half) ----
void StoreYcc(uint p, float3 v)
{
#ifdef PACKYCC
    Ycc[p] = f32tof16(v.x) | (f32tof16(v.y) << 16);
    Ycc[OutW * OutH + p] = asuint(v.z);
#else
    Ycc[p * 3] = v.x; Ycc[p * 3 + 1] = v.y; Ycc[p * 3 + 2] = v.z;
#endif
}
float LoadY(uint p)
{
#ifdef PACKYCC
    return f16tof32(Ycc[p] & 0xFFFF);
#else
    return Ycc[p * 3];
#endif
}
float2 LoadCbCr(uint p)
{
#ifdef PACKYCC
    return float2(f16tof32(Ycc[p] >> 16), asfloat(Ycc[OutW * OutH + p]));
#else
    return float2(Ycc[p * 3 + 1], Ycc[p * 3 + 2]);
#endif
}
void StoreJJ(uint p, float3 v)
{
#ifdef PACKJJ
    JJ[p * 2] = f32tof16(v.x) | (f32tof16(v.y) << 16);
    JJ[p * 2 + 1] = f32tof16(v.z);
#else
    JJ[p * 3] = v.x; JJ[p * 3 + 1] = v.y; JJ[p * 3 + 2] = v.z;
#endif
}
float3 LoadJJ(uint p)
{
#ifdef PACKJJ
    uint a = JJ[p * 2], b = JJ[p * 2 + 1];
    return float3(f16tof32(a & 0xFFFF), f16tof32(a >> 16), f16tof32(b & 0xFFFF));
#else
    return float3(JJ[p * 3], JJ[p * 3 + 1], JJ[p * 3 + 2]);
#endif
}
float YvClamped(int y, int x)
{
    return LoadY((uint)clamp(y, 0, (int)OutH - 1) * OutW + (uint)clamp(x, 0, (int)OutW - 1));
}
float3 JJClamped(int y, int x)
{
    return LoadJJ((uint)clamp(y, 0, (int)OutH - 1) * OutW + (uint)clamp(x, 0, (int)OutW - 1));
}

[numthreads(GROUP_X, GROUP_Y, 1)]
void CSBase(uint3 id : SV_DispatchThreadID)
{
    int X = (int)id.x, Y = (int)id.y;
    if (X >= (int)OutW || Y >= (int)OutH) return;
    int h = (int)InH, w = (int)InW;
    float sy = ((float)Y + 0.5) * 0.5 - 0.5, sx = ((float)X + 0.5) * 0.5 - 0.5;
    int by = (int)floor(sy), bx = (int)floor(sx);
    float wy[4], wx[4];
#ifdef PRECW
    // scale 2: the fractional phase is 0.75 for even and 0.25 for odd output coordinates; the Keys
    // (a=-0.5) weights sum to exactly 1, so the final division is dropped.
    {
        const float4 W25 = float4(-0.0703125, 0.8671875, 0.2265625, -0.0234375);
        const float4 W75 = float4(-0.0234375, 0.2265625, 0.8671875, -0.0703125);
        float4 vy = (Y & 1) ? W25 : W75, vx = (X & 1) ? W25 : W75;
        wy[0] = vy.x; wy[1] = vy.y; wy[2] = vy.z; wy[3] = vy.w;
        wx[0] = vx.x; wx[1] = vx.y; wx[2] = vx.z; wx[3] = vx.w;
    }
    // output (X,Y) -> by = (Y-1)/2 style base: floor(((Y+0.5)*0.5-0.5)) = (Y>>1) - 1 + (Y&1)
    by = (Y >> 1) - 1 + (Y & 1);
    bx = (X >> 1) - 1 + (X & 1);
    float3 acc = 0.0;
    [unroll] for (int j = 0; j < 4; j++)
        [unroll] for (int i = 0; i < 4; i++)
            acc += wy[j] * wx[i] * YccAt(clamp(by - 1 + j, 0, h - 1), clamp(bx - 1 + i, 0, w - 1));
#else
    float ty = 0.0, tx = 0.0;
    [unroll] for (int k = 0; k < 4; k++)
    {
        wy[k] = Kc(sy - (float)(by - 1 + k));
        wx[k] = Kc(sx - (float)(bx - 1 + k));
        ty += wy[k];
        tx += wx[k];
    }
    float3 acc = 0.0;
    [unroll] for (int j = 0; j < 4; j++)
        [unroll] for (int i = 0; i < 4; i++)
            acc += wy[j] * wx[i] * YccAt(clamp(by - 1 + j, 0, h - 1), clamp(bx - 1 + i, 0, w - 1));
    acc /= ty * tx;
#endif
    StoreYcc((uint)Y * OutW + (uint)X, acc);
}

#define YvAt(y, x) YvClamped(y, x)

[numthreads(GROUP_X, GROUP_Y, 1)]
void CSGrad(uint3 id : SV_DispatchThreadID)
{
    int x = (int)id.x, y = (int)id.y;
    int W = (int)OutW, H = (int)OutH;
    if (x >= W || y >= H) return;
    // np.gradient: central differences inside, one-sided at the border
    float gy = (y == 0) ? YvAt(1, x) - YvAt(0, x)
             : (y == H - 1) ? YvAt(H - 1, x) - YvAt(H - 2, x)
             : 0.5 * (YvAt(y + 1, x) - YvAt(y - 1, x));
    float gx = (x == 0) ? YvAt(y, 1) - YvAt(y, 0)
             : (x == W - 1) ? YvAt(y, W - 1) - YvAt(y, W - 2)
             : 0.5 * (YvAt(y, x + 1) - YvAt(y, x - 1));
    StoreJJ((uint)y * OutW + (uint)x, float3(gx * gx, gy * gy, gx * gy));
}

#ifdef TILE
// Y needs a halo of 3, JJ a halo of 2 around the group; both tiles are filled with the same clamped loads.
#define TY_W (GROUP_X + 6)
#define TY_H (GROUP_Y + 6)
groupshared float sY[TY_H * TY_W];
groupshared float3 sJ[(GROUP_Y + 4) * (GROUP_X + 4)];
#endif

[numthreads(GROUP_X, GROUP_Y, 1)]
void CSApply(uint3 id : SV_DispatchThreadID, uint3 gid : SV_GroupID, uint gi : SV_GroupIndex)
{
    int x = (int)id.x, y = (int)id.y;
    int W = (int)OutW, H = (int)OutH;
#ifdef TILE
    {
        int ox = (int)gid.x * GROUP_X - 3, oy = (int)gid.y * GROUP_Y - 3;
        for (uint t = gi; t < (uint)(TY_W * TY_H); t += GROUP_X * GROUP_Y)
            sY[t] = YvClamped(oy + (int)(t / TY_W), ox + (int)(t % TY_W));
        for (uint u = gi; u < (uint)((GROUP_X + 4) * (GROUP_Y + 4)); u += GROUP_X * GROUP_Y)
            sJ[u] = JJClamped(oy + 1 + (int)(u / (GROUP_X + 4)), ox + 1 + (int)(u % (GROUP_X + 4)));
        GroupMemoryBarrierWithGroupSync();
    }
#endif
    if (x >= W || y >= H) return;
#ifdef TILE
    int lx = (int)(id.x - gid.x * GROUP_X), ly = (int)(id.y - gid.y * GROUP_Y);
#endif

    // 5-tap binomial blur of the gradient products (edge pixels repeat)
    static const float k5[5] = { 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };
    float3 J = 0.0;
    [unroll] for (int j = -2; j <= 2; j++)
        [unroll] for (int i = -2; i <= 2; i++)
        {
#ifdef TILE
            J += k5[j + 2] * k5[i + 2] * sJ[(ly + 2 + j) * (GROUP_X + 4) + (lx + 2 + i)];
#else
            J += k5[j + 2] * k5[i + 2] * JJClamped(y + j, x + i);
#endif
        }
    float tr = J.x + J.y;
    float dif = sqrt((J.x - J.y) * (J.x - J.y) + 4.0 * J.z * J.z);
    float l1 = (tr + dif) * 0.5, l2 = (tr - dif) * 0.5;
#ifdef CMPBUCKET
    // same bucket as floor((atan2(2Jxy, Jxx-Jyy)/2 + pi/2)/pi*16) % 16 (NA == 16), by comparisons only
    int a;
    {
        float bx_ = J.x - J.y, by_ = 2.0 * J.z, ax_ = abs(bx_), ay_ = abs(by_);
        const float T1 = 0.41421356237, T3 = 2.41421356237; // tan(22.5), tan(67.5)
        if (by_ >= 0.0)
        {
            int c;
            if (bx_ > 0.0) c = (ay_ >= T1 * bx_ ? 1 : 0) + (ay_ >= bx_ ? 1 : 0) + (ay_ >= T3 * bx_ ? 1 : 0);
            else if (bx_ == 0.0 && ay_ == 0.0) c = 0;
            else c = 4 + (ay_ <= T3 * ax_ ? 1 : 0) + (ay_ <= ax_ ? 1 : 0) + (ay_ <= T1 * ax_ ? 1 : 0) + (ay_ == 0.0 ? 1 : 0);
            a = (8 + c) & 15;
        }
        else
        {
            int c;
            if (bx_ >= 0.0) c = (ay_ > T1 * bx_ ? 1 : 0) + (ay_ > bx_ ? 1 : 0) + (ay_ > T3 * bx_ ? 1 : 0);
            else c = 4 + (ay_ < T3 * ax_ ? 1 : 0) + (ay_ < ax_ ? 1 : 0) + (ay_ < T1 * ax_ ? 1 : 0);
            a = 7 - c;
        }
    }
#else
    float ang = 0.5 * atan2(2.0 * J.z, J.x - J.y);
    int a = (int)floor((ang + 0.5 * PI) / PI * (float)NA) % (int)NA;
#endif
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
#ifdef HALFDOT
    min16float v16 = 0.0;
    [unroll] for (int fj = 0; fj < 7; fj++)
        [unroll] for (int fi = 0; fi < 7; fi++)
#ifdef TILE
            v16 += (min16float)Filters[b * 49 + (uint)(fj * 7 + fi)] * (min16float)sY[(ly + fj) * TY_W + lx + fi];
#else
            v16 += (min16float)Filters[b * 49 + (uint)(fj * 7 + fi)] * (min16float)YvClamped(y + fj - 3, x + fi - 3);
#endif
    float v = (float)v16;
#else
    float v = 0.0;
    [unroll] for (int fj = 0; fj < 7; fj++)
        [unroll] for (int fi = 0; fi < 7; fi++)
#ifdef TILE
            v += Filters[b * 49 + (uint)(fj * 7 + fi)] * sY[(ly + fj) * TY_W + lx + fi];
#else
            v += Filters[b * 49 + (uint)(fj * 7 + fi)] * YvClamped(y + fj - 3, x + fi - 3);
#endif
#endif

#ifdef LUTBRANCH
    [branch]
#endif
    if (UseLut == 1)
    {
        int h = (int)InH, w = (int)InW, ly = y / 2, lx = x / 2;
        float c0 = LumAt(ly, lx);
        static const int2 off[8] = { int2(-1, 0), int2(0, -1), int2(0, 1), int2(1, 0),
                                     int2(-1, -1), int2(-1, 1), int2(1, -1), int2(1, 1) };
        uint key = 0;
        [unroll] for (int k = 0; k < 8; k++)
        {
            float d = LumAt(clamp(ly + off[k].x, 0, h - 1), clamp(lx + off[k].y, 0, w - 1)) - c0;
            uint q = (d >= -16.0 ? 1 : 0) + (d >= -4.0 ? 1 : 0) + (d >= 4.0 ? 1 : 0) + (d >= 16.0 ? 1 : 0);
            key = key * 5 + q;
        }
        v += Lut[key * 4 + (uint)ph];
    }

    float2 cbcr = LoadCbCr((uint)y * OutW + (uint)x);
    float cb = cbcr.x, cr = cbcr.y;
    float3 rgb = float3(v + 1.402 * cr,
                        v - 0.344136 * cb - 0.714136 * cr,
                        v + 1.772 * cb);
    STORE_OUT(x, y, float4(clamp(rgb, 0.0, 255.0) * OutScale, 1.0));
}
