// Optional desktop protection for the linear FP16 image. Keep finite
// scene values and real highlights, including coloured neon. Only pull
// in neighbours for a nonfinite texel or an extreme isolated spike.
#define SAMOGON_CLEAN_HDR 1
bool BadHalf(float3 c)
{
    return any((asuint(c) & 0x7f800000u) == 0x7f800000u);
}

float3 ReadScene(Texture2D<float4> image, int2 at, int2 last)
{
    float3 c = image.Load(int3(at, 0)).rgb;
    bool broken = BadHalf(c);
    float peak = max(c.x, max(c.y, c.z));
    float violet = min(c.x, c.z);
    bool neon = violet > 8.0 && c.y < 0.03 * violet;
    float3 result = c;
    [branch] if (broken || peak >= 4096.0 || neon)
    {
        float3 total = 0.0;
        float count = 0.0, localPeak = 0.0;
        [unroll] for (int i = 0; i < 4; ++i)
        {
            int2 delta = i < 2 ? int2(i * 2 - 1, 0) : int2(0, i * 2 - 5);
            int2 q = at + delta;
            float3 v = image.Load(int3(clamp(q, 0, last), 0)).rgb;
            if (all(q >= 0) && all(q <= last) && !BadHalf(v))
            {
                total += v;
                localPeak = max(localPeak, max(v.x, max(v.y, v.z)));
                count += 1.0;
            }
        }
        // Leave broad light sources and saturated signs intact. A single
        // invalid value must not poison a whole filter footprint.
        float limit = max(1.0, localPeak) * (neon ? 16.0 : 128.0);
        result = broken || (count > 0.0 && peak > limit) ? total / max(1.0, count) : c;
    }
    return result;
}
