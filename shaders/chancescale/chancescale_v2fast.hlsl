// ChanceScale V2-FAST: the small model (3x3 patch, 8 angles, 3 strength x 3 coherence buckets, tensor hash at INPUT
// resolution with a 3-tap binomial blur, 3x3-pattern correction table kept) fused into ONE compute pass.
// Model + numpy reference: tools/chancescale/small/variants.py (CS, patch 3, angles 8, hash "low", blur 3), trained
// by tools/chancescale/small/exp.py. Packing of the filter table: tools/chancescale/export_model.py (pack_v2fast).
// Notes and measurements: tools/chancescale/v2fast/NOTES.md.
//
// One thread = one INPUT pixel = a 2x2 block of output pixels. A 16x16 group covers a 32x32 output tile:
//   1. loads the 20x20 input luma/chroma halo tile into groupshared memory (one texture read per element),
//   2. builds the structure-tensor products (18x18), blurs them 3x3 and gets the (angle,strength,coherence) bucket
//      of its input pixel  (all 4 output phases share it),
//   3. builds the cubic x2 luma of the 34x34 output halo tile separably in groupshared memory (the cubic x2
//      weights are constant per output phase: 0.75 / 0.25 fractions),
//   4. applies the 4 phase filters (9 taps each), adds the pattern-table value (one float4 read = the 4 phases),
//      cubic chroma from the groupshared tile, back to RGB, writes 2x2 pixels.
// Dispatch ceil(InW/16) x ceil(InH/16) groups. Entry points: CSV2 (fused, default) or, with -DHASH_PASS=1,
// CSHashV2 (input-resolution pass writing Bkt) then CSV2 (reads Bkt, no tensor work).
//
// Compile-time options:
//   FT=0  filters as float4 in a global buffer (36 floats per bucket = 9 float4, exact)
//   FT=1  half-packed filters, global uint4 (20 uints = 5 uint4 per bucket)      
//   FT=2  half-packed filters copied once per group into groupshared memory
//   FT=3  half-packed filters in a constant buffer (binding 8, 360 uint4)   (default, fastest)
//   HASH_PASS=0|1, NB_MAX (buckets, default 72 = 8*3*3), GRP (group edge, 16 only).
// Half packing: bucket b, phase ph (= (y%2)*2 + x%2), tap t (row-major 3x3): half index h = ph*9 + t, two halves per
// uint (low half first), 20 uints per bucket (the last 2 are zero).
// Units as in chancescale.hlsl: InScale turns the input to 0..255, OutScale back (1/255). Input display-referred.
// GPL-3.0, derived from chancescale.hlsl and the opt/small variants.

#ifdef __spirv__
#define VKB(n) [[vk::binding(n, 0)]]
#define VKF [[vk::image_format("rgba32f")]]
#else
#define VKB(n)
#define VKF
#endif

#ifndef FT
#define FT 3
#endif
#ifndef HASH_PASS
#define HASH_PASS 0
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
    uint  NA;        // angle buckets (8)
    uint  NS;        // strength buckets (3)
    uint  NC;        // coherence buckets (3)
    uint  UseLut;    // 1: add the pattern-table correction
    float4 StrEdges;
    float4 CohEdges;
    uint  NSE;
    uint  NCE;
    float InScale;
    float OutScale;
};

VKB(1) Texture2D<float4>             InColor : register(t0);
#if FT == 0
VKB(4) StructuredBuffer<float4>      Filters : register(t1);
#elif FT == 1 || FT == 2
VKB(4) StructuredBuffer<uint4>       Filters : register(t1);
#endif
#if FT == 3
VKB(8) cbuffer Tab : register(b1) { uint4 TabC[NB_MAX * 5]; };
#endif
VKB(5) StructuredBuffer<float4>      Lut     : register(t2);   // 5^8 keys x 4 phases
#ifdef CS_OUT_BUFFER
VKB(6) RWStructuredBuffer<float4>    OutBuf  : register(u2);
#define STORE_OUT(x, y, v) OutBuf[(uint)(y) * OutW + (uint)(x)] = (v)
#else
VKB(6) VKF RWTexture2D<float4>      Out     : register(u2);
#define STORE_OUT(x, y, v) Out[uint2((uint)(x), (uint)(y))] = (v)
#endif
VKB(7) RWStructuredBuffer<uint>      Bkt     : register(u3);   // HASH_PASS: tensor bucket per input pixel

static const float PI = 3.14159265358979323846;

float Kc(float x)
{
    x = abs(x);
    const float a = -0.5;
    if (x <= 1.0) return (a + 2.0) * x * x * x - (a + 3.0) * x * x + 1.0;
    if (x < 2.0)  return a * x * x * x - 5.0 * a * x * x + 8.0 * a * x - 4.0 * a;
    return 0.0;
}

// cubic x2 weights per output phase (even output column: fraction 0.75, odd: 0.25), normalised like the reference
static const float WSUM0 = Kc(1.75) + Kc(0.75) + Kc(0.25) + Kc(1.25);
static const float4 CW0 = float4(Kc(1.75), Kc(0.75), Kc(0.25), Kc(1.25)) / WSUM0;
static const float4 CW1 = float4(Kc(1.25), Kc(0.25), Kc(0.75), Kc(1.75)) / WSUM0;

#define LT_N 20
#define JT_N 18
#define CT_N 34
#if HASH_PASS == 0 || defined(K_HASH)
#define NEED_J 1
#endif
#ifndef K_HASH
#define NEED_CUBIC 1
#endif

groupshared float LY[LT_N * LT_N];
#ifdef NEED_CUBIC
groupshared float CBt[LT_N * LT_N];
groupshared float CRt[LT_N * LT_N];
groupshared float HL[LT_N * CT_N];
groupshared float CL[CT_N * CT_N];
#endif
#ifdef NEED_J
groupshared float JX[JT_N * JT_N];
groupshared float JY[JT_N * JT_N];
groupshared float JZ[JT_N * JT_N];
#endif
#if FT == 2
groupshared uint TabL[NB_MAX * 20];
#endif

static const float K3[3] = { 0.25, 0.5, 0.25 };

// (angle, strength, coherence) bucket of a blurred structure tensor J = (Jxx, Jyy, Jxy)
uint TensorBucket(float3 J)
{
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
    return (uint)((a * (int)NS + st) * (int)NC + c);
}

// 20x20 input halo tile (input pixels ix0-2 .. ix0+17, clamped to the picture): luma (+ chroma when needed)
void LoadInputTile(uint f, int ix0, int iy0)
{
    int w = (int)InW, h = (int)InH;
    for (uint i = f; i < LT_N * LT_N; i += 256)
    {
        int x = clamp(ix0 - 2 + (int)(i % LT_N), 0, w - 1);
        int y = clamp(iy0 - 2 + (int)(i / LT_N), 0, h - 1);
        float3 c = InColor.Load(int3(x, y, 0)).rgb * InScale;
        LY[i] = dot(c, float3(0.299, 0.587, 0.114));
#ifdef NEED_CUBIC
        CBt[i] = dot(c, float3(-0.168736, -0.331264, 0.5));
        CRt[i] = dot(c, float3(0.5, -0.418688, -0.081312));
#endif
    }
}

#ifdef NEED_J
#define LYT(yy, xx) LY[(yy) * LT_N + (xx)]
// gradient products of the 18x18 tile (input pixels ix0-1 .. ix0+16, edge padded), np.gradient at the borders
void BuildTensorTile(uint f, int ix0, int iy0)
{
    int w = (int)InW, h = (int)InH;
    for (uint i = f; i < JT_N * JT_N; i += 256)
    {
        int cx = clamp(ix0 - 1 + (int)(i % JT_N), 0, w - 1);
        int cy = clamp(iy0 - 1 + (int)(i / JT_N), 0, h - 1);
        int lx = cx - (ix0 - 2), ly = cy - (iy0 - 2);
        float gy = (cy == 0) ? LYT(ly + 1, lx) - LYT(ly, lx)
                 : (cy == h - 1) ? LYT(ly, lx) - LYT(ly - 1, lx)
                 : 0.5 * (LYT(ly + 1, lx) - LYT(ly - 1, lx));
        float gx = (cx == 0) ? LYT(ly, lx + 1) - LYT(ly, lx)
                 : (cx == w - 1) ? LYT(ly, lx) - LYT(ly, lx - 1)
                 : 0.5 * (LYT(ly, lx + 1) - LYT(ly, lx - 1));
        JX[i] = gx * gx; JY[i] = gy * gy; JZ[i] = gx * gy;
    }
}

// bucket of the input pixel (tx, ty) of the group: 3x3 blur of the products
uint HashOfPixel(int tx, int ty)
{
    float3 J = 0.0;
    [unroll] for (int j = 0; j < 3; j++)
        [unroll] for (int i = 0; i < 3; i++)
        {
            uint o = (uint)((ty + j) * JT_N + tx + i);
            J += K3[j] * K3[i] * float3(JX[o], JY[o], JZ[o]);
        }
    return TensorBucket(J);
}
#endif

#ifdef K_HASH
[numthreads(16, 16, 1)]
void CSHashV2(uint3 gid : SV_GroupID, uint3 tid : SV_GroupThreadID)
{
    int ix0 = (int)gid.x * 16, iy0 = (int)gid.y * 16;
    uint f = tid.y * 16 + tid.x;
    LoadInputTile(f, ix0, iy0);
    GroupMemoryBarrierWithGroupSync();
    BuildTensorTile(f, ix0, iy0);
    GroupMemoryBarrierWithGroupSync();
    int ix = ix0 + (int)tid.x, iy = iy0 + (int)tid.y;
    uint b = HashOfPixel((int)tid.x, (int)tid.y);
    if (ix < (int)InW && iy < (int)InH) Bkt[(uint)iy * InW + (uint)ix] = b;
}
#endif

#ifdef NEED_CUBIC
float FH(uint u, uint hi) { return f16tof32(hi ? (u >> 16) : (u & 0xFFFF)); }

[numthreads(16, 16, 1)]
void CSV2(uint3 gid : SV_GroupID, uint3 tid : SV_GroupThreadID)
{
    int w = (int)InW, h = (int)InH;
    int ix0 = (int)gid.x * 16, iy0 = (int)gid.y * 16;
    int tx = (int)tid.x, ty = (int)tid.y;
    uint f = tid.y * 16 + tid.x;

#if FT == 2
    for (uint i = f; i < NB_MAX * 5; i += 256)
    {
        uint4 u = Filters[i];
        TabL[i * 4] = u.x; TabL[i * 4 + 1] = u.y; TabL[i * 4 + 2] = u.z; TabL[i * 4 + 3] = u.w;
    }
#endif
    LoadInputTile(f, ix0, iy0);
    GroupMemoryBarrierWithGroupSync();
#if HASH_PASS == 0
    BuildTensorTile(f, ix0, iy0);
#endif

    // cubic x2 luma, horizontal pass: HL[row 0..19][col 0..33]; col c is output column 2*ix0 - 1 + c (clamped)
    for (uint i = f; i < LT_N * CT_N; i += 256)
    {
        int r = (int)(i / CT_N), c = (int)(i % CT_N);
        int X = clamp(2 * ix0 - 1 + c, 0, (int)OutW - 1);
        int bx = (X >> 1) - 1 + (X & 1);
        int l0 = r * LT_N + (bx - 1 - (ix0 - 2));
        float4 wx = (X & 1) ? CW1 : CW0;
        HL[i] = wx.x * LY[l0] + wx.y * LY[l0 + 1] + wx.z * LY[l0 + 2] + wx.w * LY[l0 + 3];
    }
    GroupMemoryBarrierWithGroupSync();
    // vertical pass: CL[row 0..33][col 0..33]; row r is output row 2*iy0 - 1 + r (clamped)
    for (uint i = f; i < CT_N * CT_N; i += 256)
    {
        int r = (int)(i / CT_N), c = (int)(i % CT_N);
        int Y = clamp(2 * iy0 - 1 + r, 0, (int)OutH - 1);
        int by = (Y >> 1) - 1 + (Y & 1);
        int r0 = (by - 1 - (iy0 - 2)) * CT_N + c;
        float4 wy = (Y & 1) ? CW1 : CW0;
        CL[i] = wy.x * HL[r0] + wy.y * HL[r0 + CT_N] + wy.z * HL[r0 + 2 * CT_N] + wy.w * HL[r0 + 3 * CT_N];
    }

#if HASH_PASS == 0
    uint b = HashOfPixel(tx, ty);
#else
    int ixc = min(ix0 + tx, w - 1), iyc = min(iy0 + ty, h - 1);
    uint b = Bkt[(uint)iyc * InW + (uint)ixc];
#endif
    b = min(b, (uint)(NB_MAX - 1));

    // pattern-table key from the 3x3 input luma neighbourhood
    float4 lutv = 0.0;
    if (UseLut == 1)
    {
        int lc = (ty + 2) * LT_N + tx + 2;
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
        lutv = Lut[key];
    }

    // filters of the bucket, all 4 phases: fl[ph * 9 + t]
    float fl[36];
#if FT == 0
    [unroll] for (int q = 0; q < 9; q++)
    {
        float4 v4 = Filters[b * 9 + (uint)q];
        fl[q * 4] = v4.x; fl[q * 4 + 1] = v4.y; fl[q * 4 + 2] = v4.z; fl[q * 4 + 3] = v4.w;
    }
#else
    uint fu[20];
#if FT == 1
    [unroll] for (int q = 0; q < 5; q++)
    {
        uint4 u = Filters[b * 5 + (uint)q];
        fu[q * 4] = u.x; fu[q * 4 + 1] = u.y; fu[q * 4 + 2] = u.z; fu[q * 4 + 3] = u.w;
    }
#elif FT == 2
    [unroll] for (int q = 0; q < 20; q++) fu[q] = TabL[b * 20 + (uint)q];
#else
    [unroll] for (int q = 0; q < 5; q++)
    {
        uint4 u = TabC[b * 5 + (uint)q];
        fu[q * 4] = u.x; fu[q * 4 + 1] = u.y; fu[q * 4 + 2] = u.z; fu[q * 4 + 3] = u.w;
    }
#endif
    [unroll] for (int hh = 0; hh < 36; hh++) fl[hh] = f16tof32((hh & 1) ? (fu[hh >> 1] >> 16) : (fu[hh >> 1] & 0xFFFF));
#endif

    GroupMemoryBarrierWithGroupSync();   // CL complete

    float3 res[4];
    [unroll] for (int ph = 0; ph < 4; ph++)
    {
        int px = ph & 1, py = ph >> 1;
        int cy0 = 2 * ty + py, cx0 = 2 * tx + px;
        float v = 0.0;
        [unroll] for (int fj = 0; fj < 3; fj++)
            [unroll] for (int fi = 0; fi < 3; fi++)
                v += fl[ph * 9 + fj * 3 + fi] * CL[(cy0 + fj) * CT_N + cx0 + fi];
        v += lutv[ph];
        // cubic chroma (same fractions as luma), from the input tile: taps tx+px .. tx+px+3
        float4 wx = px ? CW1 : CW0, wy = py ? CW1 : CW0;
        float cb = 0.0, cr = 0.0;
        [unroll] for (int j = 0; j < 4; j++)
        {
            float sb = 0.0, sr = 0.0;
            int base = (ty + py + j) * LT_N + tx + px;
            [unroll] for (int i2 = 0; i2 < 4; i2++) { sb += wx[i2] * CBt[base + i2]; sr += wx[i2] * CRt[base + i2]; }
            cb += wy[j] * sb; cr += wy[j] * sr;
        }
        res[ph] = float3(v + 1.402 * cr, v - 0.344136 * cb - 0.714136 * cr, v + 1.772 * cb);
    }

    int ix = ix0 + tx, iy = iy0 + ty;
    if (ix < w && iy < h)
    {
        [unroll] for (int ph = 0; ph < 4; ph++)
            STORE_OUT(2 * ix + (ph & 1), 2 * iy + (ph >> 1), float4(clamp(res[ph], 0.0, 255.0) * OutScale, 1.0));
    }
}
#endif
