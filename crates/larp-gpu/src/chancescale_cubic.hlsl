// Explicit 90% render scale. The first four root constants match ChanceScale's Params.
// Interpolate in the source space, preserving values above 1 in HDR.
cbuffer Params : register(b0)
{
    uint2 OutSize;
    uint2 InSize;
};
Texture2D<float4> InColor : register(t0);
RWTexture2D<float4> Out : register(u2);

// Catmull-Rom weights for the samples at floor(p) + {-1, 0, 1, 2}.
float4 weights(float t)
{
    float t2 = t * t, t3 = t2 * t;
    return 0.5 * float4(-t + 2.0 * t2 - t3, 2.0 - 5.0 * t2 + 3.0 * t3,
                        t + 4.0 * t2 - 3.0 * t3, t3 - t2);
}

[numthreads(16, 16, 1)]
void CSCubic(uint3 id : SV_DispatchThreadID)
{
    if (any(id.xy >= OutSize)) return;
    float2 p = (float2(id.xy) + 0.5) * float2(InSize) / float2(OutSize) - 0.5;
    int2 base = int2(floor(p));
    float4 wx = weights(frac(p.x)), wy = weights(frac(p.y));
    float3 rgb = 0.0, lo = 0.0, hi = 0.0;
    [unroll] for (int y = 0; y < 4; ++y)
    {
        float3 row = 0.0;
        [unroll] for (int x = 0; x < 4; ++x)
        {
            int2 at = clamp(base + int2(x, y) - 1, int2(0, 0), int2(InSize) - 1);
            float3 c = InColor.Load(int3(at, 0)).rgb;
            row += wx[x] * c;
            // Limit ringing to the colour range of the central 2x2 neighbourhood.
            if (x == 1 && y == 1) { lo = c; hi = c; }
            else if (x >= 1 && x <= 2 && y >= 1 && y <= 2) { lo = min(lo, c); hi = max(hi, c); }
        }
        rgb += wy[y] * row;
    }
    Out[id.xy] = float4(clamp(rgb, lo, hi), 1.0);
}
