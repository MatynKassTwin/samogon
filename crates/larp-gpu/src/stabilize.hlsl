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
    uint flags; // bit 0: valid history, bit 1: reduce isolated flashes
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

// A coarse shading block can flash as a 2x2 square. Look for an exact
// isolated square only after the history has already ruled out a cut,
// an unreliable reprojection or a fast pan. Thin edges remain untouched.
float4 block_outlier(int2 at, float z, float threshold, float3 oldRgb)
{
    int2 last = int2(size) - 1;
    int2 dir = int2(0, 0);
    bool valid = true;
    [unroll] for (int k = 0; k < 4; ++k)
    {
        int2 off = k < 2 ? int2(k * 2 - 1, 0) : int2(0, k * 2 - 5);
        float3 v = Scene.Load(int3(at + off, 0)).rgb;
        valid = valid && !BadHalf(v);
        if (peak3(v) > threshold) dir += off;
    }
    // One bright neighbour on each axis, plus a bright diagonal.
    int2 origin = at + min(dir, 0);
    float4 answer = 0.0;
    [branch] if (valid && all(dir != 0) && all(origin >= 2) && all(origin + 3 <= last))
    {
        float3 corner = Scene.Load(int3(at + dir, 0)).rgb;
        valid = !BadHalf(corner) && peak3(corner) > threshold;

        [loop] for (int j = 1; j < 4; ++j)
        {
            float raw = Depth.Load(int3(at + int2(j & 1, j >> 1) * dir, 0));
            if (!(raw >= 0.0 && raw <= 1.0) ||
                abs(sqrt(saturate(inverted ? raw : 1.0 - raw)) - z) > max(0.00006, 0.055 * z)) valid = false;
        }

        // Include all eight surrounding edge neighbours. One extra hot texel
        // disqualifies a broader light or a line. Reject a foreground step, too.
        float3 lo = 65504.0, hi = -65504.0;
        [loop] for (int i = 0; i < 8; ++i)
        {
            int side = (i & 2) != 0 ? 2 : -1;
            int2 off = i < 4 ? int2(i & 1, side) : int2(side, i & 1);
            int2 pos = at + dir * off;
            float3 c = Scene.Load(int3(pos, 0)).rgb;
            float raw = Depth.Load(int3(pos, 0));
            float altZ = inverted ? raw : 1.0 - raw;
            if (BadHalf(c) || !(raw >= 0.0 && raw <= 1.0) ||
                abs(sqrt(saturate(altZ)) - z) > max(0.00006, 0.055 * z)) valid = false;
            lo = min(lo, c);
            hi = max(hi, c);
        }
        float3 mid = (lo + hi) * 0.5;
        float ref = max(0.025, peak3(abs(mid)));
        bool quiet = peak3(hi - lo) < 0.55 * ref && peak3(abs(oldRgb - mid)) < 0.16 * ref;
        answer = float4(mid, valid && quiet ? 1.0 : 0.0);
    }
    return answer;
}

void stabilize_history(int2 at, inout float3 current, float z)
{
    if ((flags & 1u) == 0 || z < 0.0) return;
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
    float3 lo = 65504.0;
    float3 hi = -65504.0;
    [unroll] for (int q = 0; q < 4; q++) {
        int2 d = q < 2 ? int2(q * 2 - 1, 0) : int2(0, q * 2 - 5);
        float3 v = Scene.Load(int3(clamp(at + d, 0, last), 0)).rgb;
        // A missing neighbour, including an out-of-bounds offset clamped
        // to the centre, must not strengthen evidence of a bad centre.
        if (BadHalf(v)) v = current;
        lo = min(lo, v);
        hi = max(hi, v);
    }

    // Use the very same taps as the history clamp. Lightning, lit edges
    // and emissive areas have neighbouring support. Suppress only an
    // isolated bright or saturated sample against a quiet neighbourhood
    // that also agrees with the reprojected surface. Leave a residual in
    // history so that a real, persistent point can return on frame two.
    [branch] if ((flags & 2u) != 0 && weight >= 0.9 && speed < 6.0)
    {
        float3 mid = (lo + hi) * 0.5;
        float ref = max(0.025, peak3(abs(mid)));
        float spread = peak3(hi - lo);
        float drift = peak3(abs(oldRgb - mid));
        float peak = peak3(current);
        float bottom = min(current.x, min(current.y, current.z));
        float isolation = peak3(abs(current - mid));
        bool flash = peak > max(0.15, 3.5 * ref);
        bool coloured = peak - bottom > max(0.16, 0.85 * ref) && isolation > 0.92 * ref;
        if ((flash || coloured) && spread < 0.55 * ref && drift < 0.16 * ref)
        {
            float keep = min(0.48, 0.24 * ref / max(isolation, 0.001));
            current = lerp(mid, current, keep);
            return;
        }
        float threshold = max(0.35, 3.5 * peak3(abs(oldRgb)));
        [branch] if (peak > threshold && spread > 0.5 * peak && all(at >= 2) && all(at + 2 <= last))
        {
            float4 candidate = block_outlier(at, z, threshold, oldRgb);
            if (candidate.w > 0.0)
            {
                float3 block = candidate.rgb;
                float blockRef = max(0.025, peak3(abs(block)));
                float delta = max(0.001, peak3(abs(current - block)));
                current = lerp(block, current, min(0.48, 0.24 * blockRef / delta));
                return;
            }
        }
    }

    lo = min(lo, current);
    hi = max(hi, current);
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
