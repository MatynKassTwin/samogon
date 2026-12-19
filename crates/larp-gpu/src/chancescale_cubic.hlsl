// Cubic scaling on the title render grid. The first four root constants match ChanceScale's Params.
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

// Cache a clamped, one-pixel leading and two-pixel trailing halo. At
// any supported scale (up to 1x input) the 16 destinations along an
// axis have at most 16 distinct integer bases, so 19 taps suffice.
groupshared float3 tile[19 * 19];

[numthreads(16, 16, 1)]
void CSCubic(uint3 id : SV_DispatchThreadID, uint lane : SV_GroupIndex, uint3 group : SV_GroupID)
{
    float2 stepIn = float2(InSize) / float2(OutSize);
    int2 first = int2(floor((float2(group.xy * 16) + 0.5) * stepIn - 0.5)) - 1;
    int2 last = int2(InSize) - 1;
    uint2 span = min((uint2)ceil(15.0 * stepIn) + 4, 19u);
    for (uint i = lane; i < 19 * 19; i += 256)
    {
        uint2 q = uint2(i % 19, i / 19);
        if (all(q < span)) {
            int2 at = clamp(first + int2(q), int2(0, 0), last);
#ifdef SAMOGON_CLEAN_HDR
            tile[i] = ReadScene(InColor, at, last);
#else
            float3 c = InColor.Load(int3(at, 0)).rgb;
            tile[i] = any((asuint(c) & 0x7f800000u) == 0x7f800000u) ? 0.0 : c;
#endif
        }
    }
    GroupMemoryBarrierWithGroupSync();
    if (any(id.xy >= OutSize)) return;
    float2 p = (float2(id.xy) + 0.5) * stepIn - 0.5;
    int2 base = clamp(int2(floor(p)) - first - 1, 0, int2(span) - 4);
    float4 wx = weights(frac(p.x)), wy = weights(frac(p.y));
    float3 rgb = 0.0, lo = 0.0, hi = 0.0;
#ifdef SAMOGON_CLEAN_HDR
    float3 centre[4];
#endif
    [unroll] for (int y = 0; y < 4; ++y)
    {
        float3 row = 0.0;
        [unroll] for (int x = 0; x < 4; ++x)
        {
            float3 c = tile[(base.y + y) * 19 + base.x + x];
            row += wx[x] * c;
#ifdef SAMOGON_CLEAN_HDR
            if (x >= 1 && x <= 2 && y >= 1 && y <= 2)
                centre[(y - 1) * 2 + x - 1] = c;
#endif
            if (x == 1 && y == 1) { lo = c; hi = c; }
            else if (x >= 1 && x <= 2 && y >= 1 && y <= 2) { lo = min(lo, c); hi = max(hi, c); }
        }
        rgb += wy[y] * row;
    }
    float3 bounded = clamp(rgb, lo, hi);
#ifdef SAMOGON_CLEAN_HDR
    // A very bright colour outside the central box can carve its complement
    // into an otherwise neutral edge through the negative cubic weights.
    // Constrain the hue excursion, preserving ordinary luminance sharpening.
    float2 t = frac(p);
    float3 linearRgb = lerp(lerp(centre[0], centre[1], t.x), lerp(centre[2], centre[3], t.x), t.y);
    float3 diff = bounded - linearRgb;
    float shift = max(diff.r, max(diff.g, diff.b)) - min(diff.r, min(diff.g, diff.b));
    float3 rangeRgb = max(abs(lo), abs(hi));
    float level = max(0.06, max(rangeRgb.r, max(rangeRgb.g, rangeRgb.b)));
    bounded = lerp(bounded, linearRgb, smoothstep(0.10 * level, 0.24 * level, shift));
#endif
    Out[id.xy] = float4(bounded, 1.0);
}
