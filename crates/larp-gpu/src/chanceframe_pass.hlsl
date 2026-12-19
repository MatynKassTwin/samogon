// Single-dispatch interpolation strictly between two finished pictures.
// t0 = A (history), t1 = B (current). Only B's vectors connect this pair.
// mA describes an older interval. Even as a hint it lags starts and turns.
// u9 receives t=1/2 or 1/3; in 3x, u2 receives t=2/3 in the same dispatch.

bool cfInside(float2 uv)
{
    return all(uv >= 0.0) && all(uv < 1.0);
}

bool cfValid(float2 velocity)
{
    return all(abs(velocity) <= 0.5);
}

float cfPeak(float3 c)
{
    return max(c.r, max(c.g, c.b));
}

struct CfPair
{
    float2 uv;
    float2 motion;
    float3 a;
    float3 b;
    float gain;
    float error;
    float za;
    float zb;
    bool contour;
};

float cfZA(float2 uv) { return meters(rzA(int2(saturate(uv) * rszA))); }
float cfZB(float2 uv) { return meters(rzB(int2(saturate(uv) * rsz))); }

// One depth threshold for seed validation and both phases. The absolute
// allowance covers quantisation close to the camera, the relative part
// allows a gently sloped surface to move along the viewing direction.
float cfTolerance(float z) { return 0.025 + 0.14 * z; }

// A thin moving part can pass through u even if both real colours there
// are background. Share one nearest moving layer per 8x8 group. Every
// candidate is a real sample of B; an individual pixel accepts it only
// after testing its own reprojected endpoints. No extra frame or UAV.
groupshared uint cfKey;
groupshared float2 cfVectors[64];

float3 cfTile(uint2 group, uint lane)
{
    if (lane == 0u)
        cfKey = 0u;
    GroupMemoryBarrierWithGroupSync();
    // A coprime stride spreads exactly 64 samples over the tile and
    // its surroundings. Keep the centre dense and search up to 30 px
    // around it so a fast, thin foreground is less likely to slip by.
    const float2 rank = float2(lane, (lane * 39u) & 63u) - 31.5;
    const float2 offset = rank * (0.55 + abs(rank) * 0.013);
    const float2 uv = (float2(group * 8u) + 4.0 + offset) / float2(osz);
    const int2 q = int2(saturate(uv) * rsz);
    const float2 v = mB(q) / float2(rsz);
    cfVectors[lane] = v;
    const float2 speed = v * float2(osz);
    const float rz = rzB(q);
    const float z = meters(rz);
    const float2 prev = (float2(q) + 0.5) / float2(rsz) + v;
    // Positive reversed depth sorts nearest first. Reserve the low six
    // bits for a deterministic lane index, including on equal depths.
    if (cfInside(uv) && cfValid(v) && dot(speed, speed) >= 1.0 && rz > 0.0 &&
        cfInside(prev) && abs(cfZA(prev) - z) <= cfTolerance(z))
        InterlockedMax(cfKey, (asuint(rz) & ~63u) | lane);
    GroupMemoryBarrierWithGroupSync();
    const uint key = cfKey;
    return key != 0u ? float3(cfVectors[key & 63u], meters(asfloat(key & ~63u))) : float3(0, 0, 1e9);
}

// A 2x2 footprint in the *real* lower-resolution depth image
// covers the boundary between two higher-resolution colour samples.
bool cfTouchB(float2 uv, float z, float tol)
{
    int2 q = int2(floor(uv * float2(rsz) - 0.5));
    float rq = max(max(rzB(q), rzB(q + int2(1,0))),
                   max(rzB(q + int2(0,1)), rzB(q + int2(1,1))));
    return abs(meters(rq) - z) <= tol;
}

// The layer crosses this pixel only where both endpoints describe it.
// At the edge of the screen one endpoint can be outside the viewport.
float3 cfCover(CfPair pair, float3 layer, float phase, float3 base)
{
    const float2 qa = pair.uv + phase * layer.xy;
    const float2 qb = pair.uv - (1.0 - phase) * layer.xy;
    const bool inA = cfInside(qa), inB = cfInside(qb);
    const float tol = cfTolerance(layer.z);
    const bool a = inA && abs(cfZA(qa) - layer.z) <= tol;
    const bool b = inB && abs(cfZB(qb) - layer.z) <= tol;
    float3 result = base;
    [branch] if ((a && b) || (a && !inB) || (b && !inA))
    {
        const float3 ca = frameA.SampleLevel(linearClamp, qa, 0).rgb;
        const float3 cb = frameB.SampleLevel(linearClamp, qb, 0).rgb;
        const float2 velocity = mB(int2(saturate(qb) * rsz)) / float2(rsz);
        const float2 delta = (velocity - layer.xy) * float2(rsz);
        if (!inB || (cfValid(velocity) && dot(delta, delta) <= 2.25))
            result = inA && inB ? lerp(ca, cb, phase) : (a ? ca : cb);
    }
    // At a fractional scale a single output pixel at the rim may have
    // foreground colour but background depth in both real pictures.
    // In that case prefer a matching measured pair, never extrapolate.
    else if (inA && inB && any(osz != rsz))
    {
        float3 ca = frameA.SampleLevel(linearClamp, qa, 0).rgb;
        float3 cb = frameB.SampleLevel(linearClamp, qb, 0).rgb;
        float error = cfPeak(abs(ca - cb)) * pair.gain;
        float3 candidate = lerp(ca, cb, phase);
        float shift = cfPeak(abs(candidate - base)) * pair.gain;
        bool clearEdge = pair.error > 46.0 && error + 16.0 < pair.error * .5;
        bool overlap = shift >= 72.0 && error < 8.0;
        [branch] if (clearEdge || overlap)
        {
            // Require a real depth sample close to the displaced point
            // before introducing colour absent at both original pixels.
            float nearColor = min(cfPeak(abs(candidate-pair.a)), cfPeak(abs(candidate-pair.b))) * pair.gain;
            if ((clearEdge && nearColor < 27.0) || a || b || cfTouchB(qb, layer.z, tol))
                result = candidate;
        }
    }
    else if (inA != inB && any(osz != rsz) && pair.error > 46.0)
    {
        float3 c = inA ? frameA.SampleLevel(linearClamp, qa, 0).rgb : frameB.SampleLevel(linearClamp, qb, 0).rgb;
        if (cfPeak(abs(c - (inA ? pair.a : pair.b))) * pair.gain < pair.error*.47)
            result=c;
    }
    return result;
}

// When A is nearer at u, B(u) carries background motion. Find a vector
// *measured in B* on the foreground layer. Where B is nearer, this also
// repairs missing, reversed or diluted vectors on silhouette texels.
// Search once per changed pixel, not once per intermediate frame.
bool cfFindMotion(CfPair pair, float3 layer, out float2 motion)
{
    const bool oldFront = pair.za < pair.zb;
    const float z = min(pair.za, pair.zb);
    const float tol = cfTolerance(z);
    motion = pair.motion;
    const float2 a = pair.uv + motion;
    bool found = !oldFront && cfValid(motion) && cfInside(a) && cfZA(a) <= z + tol;
    const int2 center = int2(pair.uv * rsz);
    const int2 dirs[4] = {int2(1,0), int2(-1,0), int2(0,1), int2(0,-1)};
    [loop] for (uint i = 0; !found && i < (oldFront ? 16u : 4u); ++i)
    {
        const int radius = (i < 4u) ? (oldFront ? 10 : 4) : (i < 8u ? 4 : (i < 12u ? 22 : 46));
        const int2 q = center + dirs[i & 3] * radius;
        if (any(q < 0) || any(q >= int2(rsz)) || abs(meters(rzB(q)) - z) > tol)
            continue;
        const float2 v = mB(q) / float2(rsz);
        if (!cfValid(v))
            continue;
        // A foreground point must map back onto its own layer. A still
        // closer surface can hide that point, a more distant one cannot.
        const float2 endpoint = pair.uv + (oldFront ? -v : v);
        if ((!oldFront && !cfInside(endpoint)) ||
            (cfInside(endpoint) && (oldFront ? cfZB(endpoint) : cfZA(endpoint)) > z + tol))
            continue;
        motion = v;
        found = true;
    }
    if (!found && abs(layer.z - z) <= tol)
    {
        const float2 endpoint = pair.uv + (oldFront ? -layer.xy : layer.xy);
        if (!cfInside(endpoint) || (oldFront ? cfZB(endpoint) : cfZA(endpoint)) <= z + tol || any(osz != rsz))
        {
            motion = layer.xy;
            found = true;
        }
    }
    // Off-screen motion is only a last resort for an entering surface.
    // Prefer a supported sample from the same layer inside the viewport.
    if (!found && !oldFront && cfValid(pair.motion) && !cfInside(a))
    {
        motion = pair.motion;
        found = true;
    }
    return found;
}

float3 cfResolve(CfPair pair, float phase)
{
    float2 motion = pair.motion;
    // Invert the motion field at B. Never let a neighbouring foreground
    // texel take over the background (or vice versa) in the second step.
    [branch] if (!pair.contour)
    {
        const float2 first = pair.uv - (1.0 - phase) * motion;
        const int2 q = int2(saturate(first) * rsz);
        const float2 next = mB(q) / float2(rsz);
        const float2 delta = (next - motion) * float2(rsz);
        const float2 seed = motion * float2(rsz);
        if (cfInside(first) && cfValid(next) && dot(delta, delta) <= 1.0 + 0.04 * dot(seed, seed))
            motion = next;
    }
    const float2 qa = pair.uv + phase * motion;
    const float2 qb = pair.uv - (1.0 - phase) * motion;
    const bool inA = cfInside(qa);
    const bool inB = cfInside(qb);
    const float za = cfZA(qa);
    const float zb = cfZB(qb);
    const float3 a = frameA.SampleLevel(linearClamp, qa, 0).rgb;
    const float3 b = frameB.SampleLevel(linearClamp, qb, 0).rgb;
    const float3 fixedColor = lerp(pair.a, pair.b, phase);

    // Check coverage at this phase, including where both endpoints are
    // background but a camera pan pulls qB onto a stationary character.
    const float z = min(pair.za, pair.zb);
    const float tol = cfTolerance(z);
    const bool matchA = inA && abs(za - z) <= tol;
    const bool matchB = inB && abs(zb - z) <= tol;
    const float warpError = cfPeak(abs(a - b)) * pair.gain;
    float3 result;
    if (pair.contour)
    {
        const float3 background = pair.za < pair.zb ? pair.b : pair.a;
        result = background;
        // A screen boundary or a nearer occluder can hide a valid endpoint.
        if (matchA && (!inB || zb < z - tol))
            result = a;
        if (matchB && (!inA || za < z - tol))
            result = b;
        // At non-integral scales one depth texel can straddle a silhouette.
        if ((matchA && matchB) || (inA && inB && warpError < 5.0))
            result = lerp(a, b, phase);
    }
    else
    {
        // A fractional bilinear tap can pick up the colour of the adjacent
        // foreground object even when the centre depth is valid. Compare
        // both warped endpoints against the real, unwarped pair.
        const float stationary = saturate((warpError - pair.error - 4.0) / 16.0);
        result = lerp(lerp(a, b, phase), fixedColor, stationary);
        if (matchA != matchB)
            result = matchA ? a : b;
        // A bilinear tap over a contour has no second reference at
        // the viewport boundary. Use the actual nearest pixel there.
        if (matchA && !inB)
            result = frameA.Load(int3(int2(qa * osz), 0)).rgb;
        if (matchB && !inA)
            result = frameB.Load(int3(int2(qb * osz), 0)).rgb;
        if (!matchA && !matchB)
            result = phase < 0.5 ? pair.a : pair.b;
    }
    return result;
}

[numthreads(8, 8, 1)]
void main(uint3 id : SV_DispatchThreadID, uint3 group : SV_GroupID, uint lane : SV_GroupIndex)
{
    // F_SHOW_B is uniform. Never read uninitialised history on reset.
    // On partial groups all lanes must reach the two barriers in cfTile.
    const int2 p = int2(id.xy);
    if ((flags & F_SHOW_B) != 0u)
    {
        if (all(id.xy < osz))
        {
            const float4 copy = frameB.Load(int3(p, 0));
            outImg[p] = copy;
            if (level == 2u)
                cfSecond[p] = copy;
        }
        return;
    }
    const float3 layer = cfTile(group.xy, lane);
    if (any(id.xy >= osz))
        return;
    const float4 current = frameB.Load(int3(p, 0));

    CfPair pair;
    pair.uv = (float2(p) + 0.5) / float2(osz);
    pair.motion = mB(int2(pair.uv * rsz)) / float2(rsz);
    pair.a = frameA.Load(int3(p, 0)).rgb;
    pair.b = current.rgb;
    const float peak = cfPeak(max(abs(pair.a), abs(pair.b)));
    pair.gain = (flags & F_HDR) != 0u ? 255.0 / max(1.0, peak) : 255.0;
    pair.error = cfPeak(abs(pair.a - pair.b)) * pair.gain;
    pair.za = cfZA(pair.uv);
    pair.zb = cfZB(pair.uv);
    pair.contour = abs(pair.za - pair.zb) > cfTolerance(min(pair.za, pair.zb));
    [branch] if (pair.contour)
    {
        float2 candidate;
        if (!cfFindMotion(pair, layer, candidate))
        {
            float4 exposed = float4(pair.za < pair.zb ? pair.b : pair.a, current.a);
            outImg[p] = exposed;
            if (level == 2u)
                cfSecond[p] = exposed;
            return;
        }
        pair.motion = candidate;
    }

    // Static areas and cuts. Reset, HDR range and alpha follow real B.
    const float2 px = pair.motion * float2(osz);
    const bool valid = cfValid(pair.motion);
    float3 c1, c2 = pair.b;
    [branch] if (!valid || dot(px, px) < 0.0625)
    {
        // At non-integral scales the output colour can be one pixel
        // inside a moving silhouette while depth still says background.
        [branch] if (pair.error > 48.0 && !pair.contour && any(osz != rsz)
                     && layer.z + cfTolerance(layer.z) < min(pair.za, pair.zb))
        {
            const float2 dv = layer.xy / max(1.0, length(layer.xy * float2(rsz)));
            const bool oldEdge = abs(cfZA(pair.uv - dv) - layer.z) <= cfTolerance(layer.z);
            const bool newEdge = abs(cfZB(pair.uv + dv) - layer.z) <= cfTolerance(layer.z);
            if (oldEdge != newEdge)
            {
                if (oldEdge) pair.a = pair.b;
                else pair.b = pair.a;
            }
        }
        const bool hold = !valid || pair.error > 48.0;
        const float first = level == 2u ? (hold ? 0.0 : 1.0 / 3.0) : (hold ? 1.0 : 0.5);
        c1 = lerp(pair.a, pair.b, first);
        if (level == 2u)
            c2 = hold ? pair.b : lerp(pair.a, pair.b, 2.0 / 3.0);
    }
    else
    {
        c1 = cfResolve(pair, level == 2u ? 1.0 / 3.0 : 0.5);
        if (level == 2u)
            c2 = cfResolve(pair, 2.0 / 3.0);
    }
    [branch] if (layer.z + cfTolerance(layer.z) < min(pair.za, pair.zb))
    {
        c1 = cfCover(pair, layer, level == 2u ? 1.0 / 3.0 : 0.5, c1);
        if (level == 2u)
            c2 = cfCover(pair, layer, 2.0 / 3.0, c2);
    }
    outImg[p] = float4(c1, current.a);
    if (level == 2u)
        cfSecond[p] = float4(c2, current.a);
}
