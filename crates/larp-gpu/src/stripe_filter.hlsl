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
    return lerp(center, repaired, strength);
}
