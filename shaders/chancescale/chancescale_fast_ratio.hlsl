// ChanceScale FAST-RATIO: the small model (3x3 patch, 8 angles, 3x3 buckets, structure-tensor hash at INPUT resolution
// with a 3-tap blur, 5^8 pattern table, 2x2 phase classes) for ANY ratio >= ~1.2 in ONE compute pass.
// Trained with mixed ratios (tools/chancescale/fastratio/train_fr.py); numpy reference: fastratio/frmodel.py (FR).
// Exact x2 gives the same output as chancescale_v2fast.hlsl for the same model (phase = O % 2, n = O / 2).
//
// One thread = one OUTPUT pixel, 16x16 group = 16x16 output tile. Everything between input and output is groupshared:
//   20x20 input halo (luma, Cb, Cr), per-column / per-row cubic weights of the 18x18 output halo, 18x18 gradient products,
//   16x16 bucket tile (3x3 blur -> bucket of the input pixel), separable cubic luma of the output halo (HL 20x18, CL 18x18).
// Ratio handling as chancescale_ratio.hlsl: s = (O + 0.5) / Ratio - 0.5, nearest input n = floor(s + 0.5), phase bit = (s - n >= 0),
// phase = 2 * bitY + bitX; bucket and pattern key are taken at n. Supports Ratio >= 1.2 (tile limits, see tools/chancescale/fastratio/NOTES.md);
// below that skip the filter in the host.
// Filter table (FT=3, default): one constant buffer Tab (binding 8), 2 uint4 per (bucket, phase): uint4 #0 = taps 0..7 (two halves per
// uint, low first), uint4 #1 .x = tap 8 (low half). Index ((bucket * 4 + phase) * 2). NB_MAX = 72 buckets -> 576 uint4 (9 KB).
// Dispatch ceil(OutW/16) x ceil(OutH/16). Units / InMode as in chancescale_ratio.hlsl (InScale 255, OutScale 1/255, InMode 1: linear input).
// GPL-3.0.

#ifdef __spirv__
#define VKB(n) [[vk::binding(n, 0)]]
#define VKF [[vk::image_format("rgba32f")]]
#else
#define VKB(n)
#define VKF
#endif

#ifndef NB_MAX
#define NB_MAX 72
#endif

cbuffer Params : register(b0)
{
    uint  OutW;
    uint  OutH;
    uint  InW;
    uint  InH;
    uint  NA;
    uint  NS;
    uint  NC;
    uint  UseLut;
    float4 StrEdges;
    float4 CohEdges;
    uint  NSE;
    uint  NCE;
    float InScale;
    float OutScale;
    float RatioX;    // OutW / InW
    float RatioY;    // OutH / InH
    uint  InMode;    // 0 identity, 1 linear via sRGB, 2 linear via sRGB with HDR highlights
    uint  Pad0;
};

VKB(1) Texture2D<float4>             InColor : register(t0);
VKB(8) cbuffer Tab : register(b1) { uint4 TabC[NB_MAX * 8]; };
VKB(5) StructuredBuffer<float>       Lut     : register(t2);   // 5^8 keys x 4 phases
#ifdef CS_OUT_BUFFER
VKB(6) RWStructuredBuffer<float4>    OutBuf  : register(u2);
#define STORE_OUT(x, y, v) OutBuf[(uint)(y) * OutW + (uint)(x)] = (v)
#else
VKB(6) VKF RWTexture2D<float4>      Out     : register(u2);
#define STORE_OUT(x, y, v) Out[uint2((uint)(x), (uint)(y))] = (v)
#endif

static const float PI = 3.14159265358979323846;
static const float K3[3] = { 0.25, 0.5, 0.25 };

float Kc(float x)
{
    x = abs(x);
    const float a = -0.5;
    float inner = (a + 2.0) * x * x * x - (a + 3.0) * x * x + 1.0;
    float outer = a * x * x * x - 5.0 * a * x * x + 8.0 * a * x - 4.0 * a;
    return x <= 1.0 ? inner : (x < 2.0 ? outer : 0.0);
}

float3 SrgbEnc(float3 c)
{
    c = saturate(c);
    return lerp(1.055 * pow(c, 1.0 / 2.4) - 0.055, 12.92 * c, step(c, 0.0031308));
}

float3 SrgbDec(float3 c)
{
    c = saturate(c);
    return lerp(pow((c + 0.055) / 1.055, 2.4), c / 12.92, step(c, 0.04045));
}

#define LT_N 20
#define JT_N 18
#define CT_N 18

groupshared float LY[LT_N * LT_N];
groupshared float CBt[LT_N * LT_N];
groupshared float CRt[LT_N * LT_N];
groupshared float JX[JT_N * JT_N];
groupshared float JY[JT_N * JT_N];
groupshared float JZ[JT_N * JT_N];
groupshared uint  BK[256];
groupshared float HL[LT_N * CT_N];
groupshared float CL[CT_N * CT_N];
groupshared float4 WXw[CT_N];
groupshared float4 WYw[CT_N];
groupshared int WXb[CT_N];
groupshared int WYb[CT_N];

#ifdef SAMOGON_HDR_FAST
// Keep the input's half-float RGB in the same clamped halo as the filter.
// Recover the excess in linear space, without extra texture reads or a second dispatch.
groupshared uint2 Scene[LT_N * LT_N];
float3 Excess(int index)
{
    uint2 packed = Scene[index];
    return max(0.0, f16tof32(uint3(packed.x & 0xFFFFu, packed.x >> 16, packed.y)) - 1.0);
}
#endif

uint TensorBucket(float3 J)
{
    float tr = J.x + J.y;
    float dif = sqrt((J.x - J.y) * (J.x - J.y) + 4.0 * J.z * J.z);
    float l1 = (tr + dif) * 0.5, l2 = (tr - dif) * 0.5;
    // A flat or perfectly isotropic patch has no dominant direction.
    // Avoid atan2(0,0) and a negative table index at the -PI endpoint.
    float ang = dif > 1e-10 ? 0.5 * atan2(2.0 * J.z, J.x - J.y) : 0.0;
    int bin = max(0, (int)floor((ang + 0.5 * PI) / PI * (float)NA));
    int a = bin >= (int)NA ? 0 : bin;
    float sq1 = sqrt(max(l1, 0.0)), sq2 = sqrt(max(l2, 0.0));
    int st = 0;
    float se[4] = { StrEdges.x, StrEdges.y, StrEdges.z, StrEdges.w };
    [unroll] for (int ks = 0; ks < 4; ks++) if ((uint)ks < NSE && se[ks] < sq1) st++;
    float coh = (sq1 - sq2) / (sq1 + sq2 + 1e-9);
    int c = 0;
    float ce[4] = { CohEdges.x, CohEdges.y, CohEdges.z, CohEdges.w };
    [unroll] for (int kc = 0; kc < 4; kc++) if ((uint)kc < NCE && ce[kc] < coh) c++;
    return (uint)((a * (int)NS + st) * (int)NC + c);
}

float SrcPos(int O, float ratio) { return ((float)O + 0.5) / ratio - 0.5; }

// cubic weights (normalised) of output coordinate O and the local index of the first tap in a tile starting at t0
void AxisWeights(int O, int n, float ratio, int t0, out float4 w, out int b0)
{
    int Oc = clamp(O, 0, n - 1);
    float s = SrcPos(Oc, ratio);
    int b = (int)floor(s);
    float4 k = float4(Kc(s - (float)(b - 1)), Kc(s - (float)b), Kc(s - (float)(b + 1)), Kc(s - (float)(b + 2)));
    w = k / (k.x + k.y + k.z + k.w);
    b0 = clamp(b - 1 - t0, 0, LT_N - 4);
}

float H16(uint u, uint hi) { return f16tof32(hi ? (u >> 16) : (u & 0xFFFF)); }

[numthreads(16, 16, 1)]
void CSFR(uint3 gid : SV_GroupID, uint3 tid : SV_GroupThreadID)
{
    int w = (int)InW, h = (int)InH;
    int ox0 = (int)gid.x * 16, oy0 = (int)gid.y * 16;
    int tx = (int)tid.x, ty = (int)tid.y;
    uint f = tid.y * 16 + tid.x;
    int lx0 = (int)floor(SrcPos(clamp(ox0 - 1, 0, (int)OutW - 1), RatioX)) - 2;
    int ly0 = (int)floor(SrcPos(clamp(oy0 - 1, 0, (int)OutH - 1), RatioY)) - 2;

    if (f < CT_N)
    {
        float4 wv; int b0;
        AxisWeights(ox0 - 1 + (int)f, (int)OutW, RatioX, lx0, wv, b0);
        WXw[f] = wv; WXb[f] = b0;
    }
    else if (f >= 32 && f < 32 + CT_N)
    {
        uint r = f - 32;
        float4 wv; int b0;
        AxisWeights(oy0 - 1 + (int)r, (int)OutH, RatioY, ly0, wv, b0);
        WYw[r] = wv; WYb[r] = b0;
    }
    for (uint i = f; i < LT_N * LT_N; i += 256)
    {
        int x = clamp(lx0 + (int)(i % LT_N), 0, w - 1);
        int y = clamp(ly0 + (int)(i / LT_N), 0, h - 1);
#ifdef SAMOGON_CLEAN_HDR
        float3 c = ReadScene(InColor, int2(x, y), int2(w - 1, h - 1));
#else
        float3 c = InColor.Load(int3(x, y, 0)).rgb;
#endif
#ifdef SAMOGON_HDR_FAST
        if (InMode == 2)
        {
            uint3 bits = f32tof16(c);
            Scene[i] = uint2(bits.x | (bits.y << 16), bits.z);
        }
#endif
        if (InMode != 0) c = SrgbEnc(c);
        c *= InScale;
        LY[i] = dot(c, float3(0.299, 0.587, 0.114));
        CBt[i] = dot(c, float3(-0.168736, -0.331264, 0.5));
        CRt[i] = dot(c, float3(0.5, -0.418688, -0.081312));
    }
    GroupMemoryBarrierWithGroupSync();

    // gradient products of input pixels lx0+1 .. lx0+18 (edge padded, np.gradient at the border)
    for (uint grad = f; grad < JT_N * JT_N; grad += 256)
    {
        int cx = clamp(lx0 + 1 + (int)(grad % JT_N), 0, w - 1);
        int cy = clamp(ly0 + 1 + (int)(grad / JT_N), 0, h - 1);
        int lx = cx - lx0, ly = cy - ly0;
#define LYT(yy, xx) LY[(yy) * LT_N + (xx)]
        float gy = (cy == 0) ? LYT(ly + 1, lx) - LYT(ly, lx)
                 : (cy == h - 1) ? LYT(ly, lx) - LYT(ly - 1, lx)
                 : 0.5 * (LYT(ly + 1, lx) - LYT(ly - 1, lx));
        float gx = (cx == 0) ? LYT(ly, lx + 1) - LYT(ly, lx)
                 : (cx == w - 1) ? LYT(ly, lx) - LYT(ly, lx - 1)
                 : 0.5 * (LYT(ly, lx + 1) - LYT(ly, lx - 1));
        JX[grad] = gx * gx; JY[grad] = gy * gy; JZ[grad] = gx * gy;
    }
    // horizontal cubic of the luma for the 18 halo columns
    for (uint hTap = f; hTap < LT_N * CT_N; hTap += 256)
    {
        int r = (int)(hTap / CT_N), c = (int)(hTap % CT_N);
        int l0 = r * LT_N + WXb[c];
        float4 wx = WXw[c];
        HL[hTap] = wx.x * LY[l0] + wx.y * LY[l0 + 1] + wx.z * LY[l0 + 2] + wx.w * LY[l0 + 3];
    }
    GroupMemoryBarrierWithGroupSync();

    {   // bucket of input pixel (lx0 + 2 + tx, ly0 + 2 + ty): 3x3 blur of the products
        float3 J = 0.0;
        [unroll] for (int j = 0; j < 3; j++)
            [unroll] for (int i2 = 0; i2 < 3; i2++)
            {
                uint o = (uint)((ty + j) * JT_N + tx + i2);
                J += K3[j] * K3[i2] * float3(JX[o], JY[o], JZ[o]);
            }
        BK[f] = min(TensorBucket(J), (uint)(NB_MAX - 1));
    }
    for (uint vTap = f; vTap < CT_N * CT_N; vTap += 256)
    {
        int r = (int)(vTap / CT_N), c = (int)(vTap % CT_N);
        int r0 = WYb[r] * CT_N + c;
        float4 wy = WYw[r];
        CL[vTap] = wy.x * HL[r0] + wy.y * HL[r0 + CT_N] + wy.z * HL[r0 + 2 * CT_N] + wy.w * HL[r0 + 3 * CT_N];
    }
    GroupMemoryBarrierWithGroupSync();

    int X = ox0 + tx, Y = oy0 + ty;
    if (X >= (int)OutW || Y >= (int)OutH) return;

    float sx = SrcPos(X, RatioX), sy = SrcPos(Y, RatioY);
    float fx = floor(sx + 0.5), fy = floor(sy + 0.5);
    int nx = clamp((int)fx, 0, w - 1), ny = clamp((int)fy, 0, h - 1);
    uint ph = (uint)((sy - fy >= 0.0 ? 2 : 0) + (sx - fx >= 0.0 ? 1 : 0));
    int ltx = clamp(nx - lx0, 2, 17), lty = clamp(ny - ly0, 2, 17);   // n in the 20x20 tile
    uint b = BK[(lty - 2) * 16 + (ltx - 2)];

    float v;
    {
        uint idx = (b * 4 + ph) * 2;
        uint4 u0 = TabC[idx], u1 = TabC[idx + 1];
        float fl[9];
        fl[0] = H16(u0.x, 0); fl[1] = H16(u0.x, 1); fl[2] = H16(u0.y, 0); fl[3] = H16(u0.y, 1);
        fl[4] = H16(u0.z, 0); fl[5] = H16(u0.z, 1); fl[6] = H16(u0.w, 0); fl[7] = H16(u0.w, 1);
        fl[8] = H16(u1.x, 0);
        v = 0.0;
        [unroll] for (int fj = 0; fj < 3; fj++)
            [unroll] for (int fi = 0; fi < 3; fi++)
                v += fl[fj * 3 + fi] * CL[(ty + fj) * CT_N + tx + fi];
    }
    if (UseLut == 1)
    {
        int lc = lty * LT_N + ltx;
        float c0 = LY[lc];
        static const int2 off[8] = { int2(-1, 0), int2(0, -1), int2(0, 1), int2(1, 0),
                                     int2(-1, -1), int2(-1, 1), int2(1, -1), int2(1, 1) };
        uint key = 0;
        [unroll] for (int k = 0; k < 8; k++)
        {
            float d = LY[lc + off[k].x * LT_N + off[k].y] - c0;
            uint q = (d >= -16.0 ? 1 : 0) + (d >= -4.0 ? 1 : 0) + (d >= 4.0 ? 1 : 0) + (d >= 16.0 ? 1 : 0);
            key = key * 5 + q;
        }
        v += Lut[key * 4 + ph];
    }

    // cubic chroma from the tile with the weights of this output pixel (halo column tx + 1, row ty + 1)
    float4 wx = WXw[tx + 1], wy = WYw[ty + 1];
    int cx0 = WXb[tx + 1], cy0 = WYb[ty + 1];
    float cb = 0.0, cr = 0.0;
    [unroll] for (int j = 0; j < 4; j++)
    {
        float sb = 0.0, sr = 0.0;
        int base = (cy0 + j) * LT_N + cx0;
        [unroll] for (int i2 = 0; i2 < 4; i2++) { sb += wx[i2] * CBt[base + i2]; sr += wx[i2] * CRt[base + i2]; }
        cb += wy[j] * sb; cr += wy[j] * sr;
    }
    float3 rgb = float3(v + 1.402 * cr, v - 0.344136 * cb - 0.714136 * cr, v + 1.772 * cb);
    rgb = clamp(rgb, 0.0, 255.0);
    if (InMode != 0) rgb = SrgbDec(rgb * (1.0 / 255.0)) * 255.0;
    rgb *= OutScale;
#ifdef SAMOGON_HDR_FAST
    if (InMode == 2)
    {
        // Central 2x2 taps of the cubic footprint. Nonnegative weights keep
        // bright spots bounded, even when the learned filter overshoots.
        int top = (cy0 + 1) * LT_N + cx0 + 1;
        float3 a = lerp(Excess(top), Excess(top + 1), frac(sx));
        float3 d = lerp(Excess(top + LT_N), Excess(top + LT_N + 1), frac(sx));
        rgb = min(65504.0, rgb + lerp(a, d, frac(sy)));
    }
#endif
    STORE_OUT(X, Y, float4(rgb, 1.0));
}
