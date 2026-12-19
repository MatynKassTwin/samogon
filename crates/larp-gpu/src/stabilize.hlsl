// Optional render-size temporal anti-shimmer for ChanceScale, before
// spatial reconstruction. Motion goes from this pixel back to history.
// Only RGB goes to the spatial filter. Alpha stores sqrt(reverse depth)
// for disocclusion checks with good FP16 precision even far from camera.
cbuffer Frame : register(b0)
{
    uint2 size;
    float2 motionScale;
    float strength;
    uint inverted;
    float exposureRatio;
    uint reuse;
};
Texture2D<float4> Scene : register(t0);
Texture2D<float> Depth : register(t1);
Texture2D<float2> Motion : register(t2);
Texture2D<float4> Previous : register(t3);
RWTexture2D<float4> Filtered : register(u0);

float peak3(float3 x)
{
    return max(x.r, max(x.g, x.b));
}

void stabilize_history(int2 at, inout float3 current, float z)
{
    if (!reuse || z < 0.0) return;
    float2 mv = Motion.Load(int3(at, 0)) * motionScale;
    float2 old = float2(at) + mv;
    int2 last = int2(size) - 1;
    if (BadHalf(float3(mv, 0)) || any(old < 0) || any(old > last)) return;
    float speed = max(abs(mv.x), abs(mv.y));
    if (speed >= 48.0) return;

    // Filter the four taps by depth before interpolation. A nearest-depth
    // test followed by an unguarded bilinear read would leak silhouettes.
    int2 base = int2(floor(old));
    float2 part = frac(old);
    float3 accum = 0;
    float weight = 0;
    [unroll] for (int i = 0; i < 4; i++) {
        int2 d = int2(i & 1, i >> 1);
        float2 tap = lerp(1.0 - part, part, float2(d));
        float4 p = Previous.Load(int3(min(base + d, last), 0));
        float w = tap.x * tap.y;
        if (!BadHalf(p.rgb) && p.a >= 0.0 && abs(p.a - z) <= max(0.00006, 0.055 * z)) {
            weight += w;
            accum += p.rgb * w;
        }
    }
    if (weight < 0.4) return;
    float3 oldRgb = accum * (exposureRatio / weight);
    float3 lo = current;
    float3 hi = current;
    [unroll] for (int q = 0; q < 4; q++) {
        int2 d = q < 2 ? int2(q * 2 - 1, 0) : int2(0, q * 2 - 5);
        float3 v = Scene.Load(int3(clamp(at + d, 0, last), 0)).rgb;
        if (!BadHalf(v)) {
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }

    // Large changes and fast pans should show the new frame. A small
    // allowance on flat surfaces still helps with quantization flicker.
    float extent = max(0.006, max(peak3(abs(oldRgb)), peak3(abs(current))));
    float change = peak3(abs(oldRgb - current)) / extent;
    float quiet = saturate((0.85 - change) * 2.0);
    float moving = saturate(1.0 - speed / 48.0) / (1.0 + speed * 0.18);
    float radius = 0.035 * extent * quiet * moving;
    float3 safe = clamp(oldRgb, lo - radius, hi + radius);
    current = lerp(current, safe, strength * weight * quiet * moving);
}

[numthreads(8, 8, 1)]
void Stabilize(uint3 id : SV_DispatchThreadID)
{
    if (any(id.xy >= size)) return;
    int2 at = int2(id.xy);
    float3 current = ReadScene(Scene, at, int2(size) - 1);
    float d = Depth.Load(int3(at, 0));
    float z = d >= 0 && d <= 1 ? sqrt(saturate(inverted ? d : 1.0 - d)) : -1;
    stabilize_history(at, current, z);
    Filtered[at] = float4(clamp(current, -65504.0, 65504.0), z);
}
