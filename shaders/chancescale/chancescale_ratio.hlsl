// ChanceScale for any ratio >= 1 (RatioX, RatioY = output / input per axis; exactly x2 is bit-identical to
// chancescale.hlsl): a counted upscaler (no neural network). HLSL port of the three passes of
// ChanceLM src/chancelm/upscale_gpu.py (MatyanKass/ChanceLM), which match the numpy reference.
//
// Pass 1 CSBase : cubic x2 (Keys a=-0.5) of the input in YCbCr           -> Ycc  (H*W*3 floats)
// Pass 2 CSGrad : gradient products gx*gx, gy*gy, gx*gy of Y             -> JJ   (H*W*3 floats)
// Pass 3 CSApply: structure-tensor hash, one 7x7 filter per pixel, the 3x3-pattern correction
//                 table, back to RGB                                     -> Out
// Ratio handling: source position s = (O + 0.5) / Ratio - 0.5. The four filter phases (x2 trained) are picked by
// the nearest input pixel n = floor(s + 0.5) and the side of it the output pixel lies on: phase bit = (s - n >= 0).
// The pattern-table key is taken at that nearest input pixel n. At Ratio = 2 this is O % 2 and O / 2, i.e. the old code.
// InMode: 0 identity; 1 the input is linear 0..1: sRGB-encode before the filter, decode after (InScale 255, OutScale 1/255).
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
    float RatioX;    // OutW / InW
    float RatioY;    // OutH / InH
    uint  InMode;    // 0 identity, 1 sRGB encode/decode around the filter
    uint  Pad0;
};

VKB(1) Texture2D<float4>             InColor : register(t0);
VKB(2) RWStructuredBuffer<float>     Ycc     : register(u0);
VKB(3) RWStructuredBuffer<float>     JJ      : register(u1);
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

static const float PI = 3.14159265358979323846;

float Kc(float x)
{
    x = abs(x);
    const float a = -0.5;
    if (x <= 1.0) return (a + 2.0) * x * x * x - (a + 3.0) * x * x + 1.0;
    if (x < 2.0)  return a * x * x * x - 5.0 * a * x * x + 8.0 * a * x - 4.0 * a;
    return 0.0;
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

float3 LoadIn(int y, int x)
{
    float3 c = InColor.Load(int3(x, y, 0)).rgb;
    if (InMode == 1) c = SrgbEnc(c);
    return c * InScale;
}

// nearest input pixel and phase bit of output coordinate O along one axis
void Near(int O, float ratio, int n, out int nn, out int bit)
{
    float s = ((float)O + 0.5) / ratio - 0.5;
    float f = floor(s + 0.5);
    nn = clamp((int)f, 0, n - 1);
    bit = (s - f >= 0.0) ? 1 : 0;
}

float3 YccAt(int y, int x)
{
    float3 c = LoadIn(y, x);
    return float3(dot(c, float3(0.299, 0.587, 0.114)),
                  dot(c, float3(-0.168736, -0.331264, 0.5)),
                  dot(c, float3(0.5, -0.418688, -0.081312)));
}

float LumAt(int y, int x)
{
    float3 c = LoadIn(y, x);
    return dot(c, float3(0.299, 0.587, 0.114));
}

[numthreads(16, 16, 1)]
void CSBase(uint3 id : SV_DispatchThreadID)
{
    int X = (int)id.x, Y = (int)id.y;
    if (X >= (int)OutW || Y >= (int)OutH) return;
    int h = (int)InH, w = (int)InW;
    float sy = ((float)Y + 0.5) / RatioY - 0.5, sx = ((float)X + 0.5) / RatioX - 0.5;
    int by = (int)floor(sy), bx = (int)floor(sx);
    float wy[4], wx[4];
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
    uint o = ((uint)Y * OutW + (uint)X) * 3;
    Ycc[o] = acc.x; Ycc[o + 1] = acc.y; Ycc[o + 2] = acc.z;
}

float YvAt(int y, int x) { return Ycc[((uint)y * OutW + (uint)x) * 3]; }

[numthreads(16, 16, 1)]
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
    uint o = ((uint)y * OutW + (uint)x) * 3;
    JJ[o] = gx * gx; JJ[o + 1] = gy * gy; JJ[o + 2] = gx * gy;
}

float YvClamped(int y, int x)
{
    return Ycc[((uint)clamp(y, 0, (int)OutH - 1) * OutW + (uint)clamp(x, 0, (int)OutW - 1)) * 3];
}

[numthreads(16, 16, 1)]
void CSApply(uint3 id : SV_DispatchThreadID)
{
    int x = (int)id.x, y = (int)id.y;
    int W = (int)OutW, H = (int)OutH;
    if (x >= W || y >= H) return;

    // 5-tap binomial blur of the gradient products (edge pixels repeat)
    static const float k5[5] = { 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };
    float3 J = 0.0;
    [unroll] for (int j = -2; j <= 2; j++)
        [unroll] for (int i = -2; i <= 2; i++)
        {
            uint o = ((uint)clamp(y + j, 0, H - 1) * OutW + (uint)clamp(x + i, 0, W - 1)) * 3;
            J += k5[j + 2] * k5[i + 2] * float3(JJ[o], JJ[o + 1], JJ[o + 2]);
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
    int ny, nx, pby, pbx;
    Near(y, RatioY, (int)InH, ny, pby);
    Near(x, RatioX, (int)InW, nx, pbx);
    int ph = pby * 2 + pbx;
    uint b = (uint)((((a * (int)NS + st) * (int)NC + c) * 4) + ph);

    // one 7x7 filter on the cubic-upscaled luma
    float v = 0.0;
    [unroll] for (int fj = 0; fj < 7; fj++)
        [unroll] for (int fi = 0; fi < 7; fi++)
            v += Filters[b * 49 + (uint)(fj * 7 + fi)] * YvClamped(y + fj - 3, x + fi - 3);

    if (UseLut == 1)
    {
        int h = (int)InH, w = (int)InW, ly = ny, lx = nx;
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

    uint o = ((uint)y * OutW + (uint)x) * 3;
    float cb = Ycc[o + 1], cr = Ycc[o + 2];
    float3 rgb = float3(v + 1.402 * cr,
                        v - 0.344136 * cb - 0.714136 * cr,
                        v + 1.772 * cb);
    rgb = clamp(rgb, 0.0, 255.0);
    if (InMode == 1) rgb = SrgbDec(rgb * (1.0 / 255.0)) * 255.0;
    STORE_OUT(x, y, float4(rgb * OutScale, 1.0));
}

// Pass 0 CSBlit: not part of the model. A plain bilinear stretch of the input over the output, with no scaling of the
// values and no InMode: what the layer records where the dispatch's ratio is outside the range the model runs at (or the
// tables are not on the card yet), so that the output holds the current frame and not an old one.
[numthreads(16, 16, 1)]
void CSBlit(uint3 id : SV_DispatchThreadID)
{
    if (id.x >= OutW || id.y >= OutH) return;
    float2 s = (float2(id.xy) + 0.5) * float2(InW, InH) / float2(OutW, OutH) - 0.5;
    float2 f = floor(s);
    float2 t = s - f;
    int2 a = clamp(int2(f), int2(0, 0), int2(InW - 1, InH - 1));
    int2 b = clamp(int2(f) + 1, int2(0, 0), int2(InW - 1, InH - 1));
    float3 c00 = InColor.Load(int3(a.x, a.y, 0)).rgb;
    float3 c10 = InColor.Load(int3(b.x, a.y, 0)).rgb;
    float3 c01 = InColor.Load(int3(a.x, b.y, 0)).rgb;
    float3 c11 = InColor.Load(int3(b.x, b.y, 0)).rgb;
    float3 c = lerp(lerp(c00, c10, t.x), lerp(c01, c11, t.x), t.y);
    STORE_OUT(id.x, id.y, float4(c, 1.0));
}
