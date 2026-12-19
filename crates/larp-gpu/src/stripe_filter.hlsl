// Optional SDR repair for alternating magenta columns in contrast mode.
// The green channel collapses as both red and blue rise. Take the nearest
// lower-chroma sample on either side. A flat coloured fill is left alone.
float stripeChroma(float3 c)
{
    return min(c.r, c.b) - c.g;
}

float3 lessMagenta(float3 a, float3 b)
{
    return stripeChroma(a) < stripeChroma(b) ? a : b;
}

float3 reduceStripes(float3 center, float3 l4, float3 l3, float3 l2, float3 l1,
                      float3 r1, float3 r2, float3 r3, float3 r4)
{
    float chroma = stripeChroma(center);
    float3 l = lessMagenta(lessMagenta(l4, l3), lessMagenta(l2, l1));
    float3 r = lessMagenta(lessMagenta(r4, r3), lessMagenta(r2, r1));
    float dl = chroma - stripeChroma(l);
    float dr = chroma - stripeChroma(r);
    // Treat peaks and their slopes separately. A uniform edge has neither.
    float both = min(dl, dr);
    float strength = smoothstep(0.055, 0.17, chroma) * smoothstep(0.005, 0.03, both);
    // A shoulder must have a peak that falls off again. A steep monotone
    // ramp into a solid high-contrast highlight has no such turning point.
    float lPeak = max(stripeChroma(l1), stripeChroma(l2));
    float rPeak = max(stripeChroma(r1), stripeChroma(r2));
    float leftTurn = lPeak - max(chroma, min(stripeChroma(l3), stripeChroma(l4)));
    float rightTurn = rPeak - max(chroma, min(stripeChroma(r3), stripeChroma(r4)));
    float higher = max(leftTurn, rightTurn);
    float shoulder = smoothstep(0.035, 0.10, higher) * smoothstep(0.07, 0.18, max(dl, dr));
    strength = max(strength, shoulder * smoothstep(0.055, 0.17, chroma));
    float3 nearby = lerp(l, r, saturate(0.5 + 6.0 * (dr - dl)));
    // A partially contaminated neighbour still retains useful intensity.
    float gray = dot(nearby, float3(0.26, 0.62, 0.12));
    float3 repaired = lerp(nearby, gray.xxx, smoothstep(0.02, 0.18, stripeChroma(nearby)));
    float3 simple = lerp(center, repaired, strength);

    // In a wide, filtered band the valley between adjacent peaks may
    // itself still contain magenta. A non-monotone excursion is required
    // on a varying background to distinguish a comb from a coloured edge.
    float4 lc = float4(stripeChroma(l4), stripeChroma(l3), stripeChroma(l2), stripeChroma(l1));
    float4 rc = float4(stripeChroma(r4), stripeChroma(r3), stripeChroma(r2), stripeChroma(r1));
    float4 stepL = abs(lc - float4(lc.yzw, chroma));
    float4 stepR = abs(rc - float4(rc.yzw, chroma));
    float travel = dot(stepL + stepR, float4(1, 1, 1, 1)) - abs(lc.x - rc.x);
    float spanL = max(max(lc.x, lc.y), max(lc.z, lc.w)) - stripeChroma(l);
    float spanR = max(max(rc.x, rc.y), max(rc.z, rc.w)) - stripeChroma(r);
    float comb = smoothstep(0.075, 0.18, travel) * smoothstep(0.012, 0.060, min(spanL, spanR))
               * smoothstep(0.055, 0.080, chroma);
    float3 valley = lessMagenta(center, nearby);
    float3 cleaned = lerp(valley, dot(valley, float3(0.26, 0.62, 0.12)).xxx,
                          smoothstep(0.0, 0.06, stripeChroma(valley)));
    return lerp(simple, cleaned, comb);
}
