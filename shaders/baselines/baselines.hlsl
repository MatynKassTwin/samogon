// Baseline upscalers for comparison with ChanceScale (arbitrary scale factor, display-referred input).
//   BicubicUp   : Keys cubic (a = -0.5), 4x4 taps, one pass         (same kernel as ChanceLM "cubic")
//   Lanczos3Up  : Lanczos-3, 6x6 taps, one pass
//   Lanczos3H/V : the same Lanczos-3 as two separable passes (H -> Mid, V -> Out)
//   FsrEasu     : AMD FSR 1 EASU (ffx/ffx_fsr1.h, MIT)               -> Mid
//   FsrRcas     : AMD FSR 1 RCAS sharpen, reads Mid                  -> Out
// Weights are normalised and coordinates clamped, exactly like the numpy resize() in ChanceLM, so the
// results can be compared with it. Input is read with Load (no sampler); values are 0..1 (input / 255).
// Build for the test harness: dxc -spirv -fspv-target-env=vulkan1.1 -T cs_6_6 -E <entry> -I shaders/baselines/ffx

#define A_GPU 1
#define A_HLSL 1
#define FSR_EASU_F 1
#define FSR_RCAS_F 1

#ifdef __spirv__
#define VKB(n) [[vk::binding(n, 0)]]
#else
#define VKB(n)
#endif

cbuffer Params : register(b0)
{
    uint   OutW, OutH, InW, InH;
    float  ScaleX, ScaleY, pad0, pad1;   // in / out
    uint4  EasuCon0, EasuCon1, EasuCon2, EasuCon3;
    uint4  RcasCon;
};

VKB(1) Texture2D<float4>            InColor : register(t0);
VKB(2) RWStructuredBuffer<float4>   Mid     : register(u0);   // OutW*OutH (EASU / Lanczos V) or OutW*InH (Lanczos H)
VKB(3) RWStructuredBuffer<float4>   OutBuf  : register(u1);   // OutW*OutH

float3 LoadIn(int x, int y)
{
    return InColor.Load(int3(clamp(x, 0, (int)InW - 1), clamp(y, 0, (int)InH - 1), 0)).rgb;
}

float KCubic(float x)
{
    x = abs(x);
    const float a = -0.5;
    if (x <= 1.0) return (a + 2.0) * x * x * x - (a + 3.0) * x * x + 1.0;
    if (x < 2.0)  return a * x * x * x - 5.0 * a * x * x + 8.0 * a * x - 4.0 * a;
    return 0.0;
}

float KLanczos(float x)
{
    x = abs(x);
    if (x < 1e-6) return 1.0;
    if (x >= 3.0) return 0.0;
    float px = 3.14159265358979 * x;
    return 3.0 * sin(px) * sin(px / 3.0) / (px * px);
}

#define NUMT [numthreads(16, 16, 1)]

NUMT void BicubicUp(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    float2 src = (float2(id.xy) + 0.5) * float2(ScaleX, ScaleY) - 0.5;
    int2 b = (int2)floor(src);
    float wx[4], wy[4], sx = 0, sy = 0;
    [unroll] for (int i = 0; i < 4; i++) {
        wx[i] = KCubic(src.x - (b.x + i - 1)); sx += wx[i];
        wy[i] = KCubic(src.y - (b.y + i - 1)); sy += wy[i];
    }
    float3 acc = 0;
    [unroll] for (int j = 0; j < 4; j++) {
        float3 row = 0;
        [unroll] for (int k = 0; k < 4; k++) row += wx[k] * LoadIn(b.x + k - 1, b.y + j - 1);
        acc += wy[j] * row;
    }
    OutBuf[id.y * OutW + id.x] = float4(acc / (sx * sy), 1);
}

NUMT void Lanczos3Up(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    float2 src = (float2(id.xy) + 0.5) * float2(ScaleX, ScaleY) - 0.5;
    int2 b = (int2)floor(src);
    float wx[6], wy[6], sx = 0, sy = 0;
    [unroll] for (int i = 0; i < 6; i++) {
        wx[i] = KLanczos(src.x - (b.x + i - 2)); sx += wx[i];
        wy[i] = KLanczos(src.y - (b.y + i - 2)); sy += wy[i];
    }
    float3 acc = 0;
    [unroll] for (int j = 0; j < 6; j++) {
        float3 row = 0;
        [unroll] for (int k = 0; k < 6; k++) row += wx[k] * LoadIn(b.x + k - 2, b.y + j - 2);
        acc += wy[j] * row;
    }
    OutBuf[id.y * OutW + id.x] = float4(acc / (sx * sy), 1);
}

// Separable: horizontal pass writes OutW x InH into Mid, vertical pass reads it.
NUMT void Lanczos3H(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= InH) return;
    float src = (id.x + 0.5) * ScaleX - 0.5;
    int b = (int)floor(src);
    float w[6], s = 0;
    [unroll] for (int i = 0; i < 6; i++) { w[i] = KLanczos(src - (b + i - 2)); s += w[i]; }
    float3 acc = 0;
    [unroll] for (int k = 0; k < 6; k++) acc += w[k] * LoadIn(b + k - 2, (int)id.y);
    Mid[id.y * OutW + id.x] = float4(acc / s, 1);
}

NUMT void Lanczos3V(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    float src = (id.y + 0.5) * ScaleY - 0.5;
    int b = (int)floor(src);
    float w[6], s = 0;
    [unroll] for (int i = 0; i < 6; i++) { w[i] = KLanczos(src - (b + i - 2)); s += w[i]; }
    float3 acc = 0;
    [unroll] for (int k = 0; k < 6; k++) acc += w[k] * Mid[clamp(b + k - 2, 0, (int)InH - 1) * OutW + id.x].rgb;
    OutBuf[id.y * OutW + id.x] = float4(acc / s, 1);
}

// ---- FSR 1 -------------------------------------------------------------------------------------
// FSR gathers 4 texels around a texel corner. Emulated with 4 clamped Loads (no sampler in the
// harness); order matches textureGather: x=(i,j+1) y=(i+1,j+1) z=(i+1,j) w=(i,j).
float4 GatherCh(float2 p, int ch)
{
    int2 i = (int2)floor(p * float2(InW, InH) - 0.5);
    float4 v;
    v.x = LoadIn(i.x,     i.y + 1)[ch];
    v.y = LoadIn(i.x + 1, i.y + 1)[ch];
    v.z = LoadIn(i.x + 1, i.y    )[ch];
    v.w = LoadIn(i.x,     i.y    )[ch];
    return v;
}

#include "ffx_a.h"
AF4 FsrEasuRF(AF2 p) { return GatherCh(p, 0); }
AF4 FsrEasuGF(AF2 p) { return GatherCh(p, 1); }
AF4 FsrEasuBF(AF2 p) { return GatherCh(p, 2); }
#include "ffx_fsr1.h"

AF4 FsrRcasLoadF(ASU2 p)
{
    p = clamp(p, int2(0, 0), int2((int)OutW - 1, (int)OutH - 1));
    return Mid[p.y * OutW + p.x];
}
void FsrRcasInputF(inout AF1 r, inout AF1 g, inout AF1 b) {}

[numthreads(16, 16, 1)]
void FsrEasu(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    AF3 c = AF3(0, 0, 0);
    FsrEasuF(c, id.xy, EasuCon0, EasuCon1, EasuCon2, EasuCon3);
    Mid[id.y * OutW + id.x] = float4(c, 1);
}

[numthreads(16, 16, 1)]
void FsrRcas(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    AF1 r, g, b;
    FsrRcasF(r, g, b, id.xy, RcasCon);
    OutBuf[id.y * OutW + id.x] = float4(r, g, b, 1);
}
