/// Metal source for the render graph, compiled at run time (no Xcode needed).
///
/// Each layer is a textured quad. The fragment shader turns the decoded
/// picture into RGB, converts it to the project's colour space when the two
/// differ, applies opacity and returns premultiplied alpha, so layers stack
/// with plain "over" blending.
let renderShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexIn { float2 position; float2 uv; };
struct VertexOut { float4 position [[position]]; float2 uv; };

struct LayerParams {
    float3x3 yuvToRGB;   // columns: Y, Cb, Cr contributions
    float4 range;        // yOffset, yScale, cOffset, cScale
    float opacity;
    int mode;            // 0 same space, 1 SDR to HLG, 2 HLG to SDR
    int alpha;           // 1 when the source carries alpha
    int input;           // how the file's colours are read: 0 as they are, 1 D-Log M, 2 a table
    int glow;            // 1 while drawing only the light a glow spreads
    int pad[3];
};

vertex VertexOut layerVertex(uint vid [[vertex_id]], constant VertexIn *v [[buffer(0)]]) {
    VertexOut o;
    o.position = float4(v[vid].position, 0.0, 1.0);
    o.uv = v[vid].uv;
    return o;
}

// The part of a layer that shows, in output pixels: a shape's centre and half
// size; its corner radius, soft edge, kind (0 none, 1 rectangle, 2 ellipse)
// and whether it hides the inside.
struct MaskParams { float4 rect; float4 edge; };

float maskAt(float2 at, constant MaskParams &m) {
    if (m.edge.z < 0.5) return 1.0;
    float2 d = at - m.rect.xy;
    float dist;   // to the shape's edge, negative inside
    if (m.edge.z < 1.5) {
        float2 q = abs(d) - m.rect.zw + m.edge.x;
        dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - m.edge.x;
    } else {
        float2 r = max(m.rect.zw, 0.001);
        float k = length(d / r);
        dist = k < 0.0001 ? -min(r.x, r.y) : k * (k - 1.0) / length(d / (r * r));
    }
    float soft = max(m.edge.y, 1.0) * 0.5;
    float inside = 1.0 - smoothstep(-soft, soft, dist);
    return m.edge.w > 0.5 ? 1.0 - inside : inside;
}

// HLG (ITU-R BT.2100)
constant float hlgA = 0.17883277, hlgB = 0.28466892, hlgC = 0.55991073;
float hlgOETF(float e) { return e <= 1.0/12.0 ? sqrt(3.0 * e) : hlgA * log(12.0 * e - hlgB) + hlgC; }
float hlgInverse(float s) { return s <= 0.5 ? s * s / 3.0 : (exp((s - hlgC) / hlgA) + hlgB) / 12.0; }

// SDR and HLG meet as BT.2408 says: SDR diffuse white is 203 cd/m² on the
// 1000 cd/m² reference display (0.203), and the HLG system gamma (1.2 there)
// is undone on the way in and applied on the way out, on luminance only, so
// a picture shown on an HLG display looks as it did in SDR: same brightness,
// contrast and colour, not darker and harsher.
constant float sdrWhite = 0.203;
constant float hlgGamma = 1.2;
constant float3 lum2020 = float3(0.2627, 0.6780, 0.0593);

constant float3x3 rec709To2020 = float3x3(float3(0.6274, 0.0691, 0.0164),
                                          float3(0.3293, 0.9195, 0.0880),
                                          float3(0.0433, 0.0114, 0.8956));
constant float3x3 rec2020To709 = float3x3(float3(1.6605, -0.1246, -0.0182),
                                          float3(-0.5876, 1.1329, -0.1006),
                                          float3(-0.0728, -0.0083, 1.1187));

float3 convertSpace(float3 rgb, int mode) {
    if (mode == 1) {
        float3 d = rec709To2020 * pow(max(rgb, 0.0), 2.4) * sdrWhite;   // BT.1886 display light
        float yd = max(dot(d, lum2020), 1e-6);
        float3 e = max(d * pow(yd, 1.0 / hlgGamma - 1.0), 0.0);       // inverse OOTF: scene light
        return float3(hlgOETF(e.r), hlgOETF(e.g), hlgOETF(e.b));
    }
    if (mode == 2) {
        float3 e = float3(hlgInverse(rgb.r), hlgInverse(rgb.g), hlgInverse(rgb.b));
        float ys = max(dot(e, lum2020), 1e-6);
        float3 lin = e * pow(ys, hlgGamma - 1.0) / sdrWhite;           // OOTF: display light
        lin = max(rec2020To709 * lin, 0.0);
        // Soft shoulder above 80% so highlights roll off instead of clipping.
        float3 over = max(lin - 0.8, 0.0);
        lin = min(lin, 0.8) + over / (1.0 + over * 5.0);
        return pow(min(lin, 1.0), 1.0 / 2.4);
    }
    return rgb;
}

// An HLG picture as an HLG display shows it, in SDR, for preview on displays
// without HDR. A frame holding HLG material rolls its highlights off as in an
// SDR project; one of only SDR material stops at white, so it looks as stored.
// The exact inverse of rec709To2020: at four digits a pure primary comes back
// with the other channels several levels up.
constant float3x3 rec709From2020 = float3x3(float3(1.6605112, -0.1245614, -0.0181677),
                                            float3(-0.5877106, 1.1329605, -0.1005606),
                                            float3(-0.0728006, -0.0083991, 1.1187283));

float3 sdrView(float3 rgb, bool rollOff) {
    if (rollOff) return convertSpace(rgb, 2);
    float3 e = float3(hlgInverse(rgb.r), hlgInverse(rgb.g), hlgInverse(rgb.b));
    float3 lin = rec709From2020 * (e * pow(max(dot(e, lum2020), 1e-6), hlgGamma - 1.0) / sdrWhite);
    return pow(saturate(lin), 1.0 / 2.4);
}

// MARK: colour look (Adjust, White Balance, HSL, Style)

struct LookParams {
    float4 a0;        // exposure, brightness, contrast, saturation (each -1..1)
    float4 a1;        // highlights, shadows, whites, blacks
    float4 a2;        // vibrance, clarity, temperature, tint
    float4 s0;        // sharpen, noise reduction, fade, vignette (each 0..1)
    float4 s1;        // grain (its spread), enabled, frame seed, unused
    float4 texel;     // one source pixel in texture units (x, y), clarity radius in pixels (z)
    float4 bands[8];  // hue, saturation, luminance per HSL band (-1..1)
    float4 pick[4];   // picked colour: hue 0..1, saturation, value, reach (0..1 of the hue circle)
    float4 pickAdj[4];// hue, saturation, luminance (-1..1), active
    float4 film;      // LUT amount, curves on, grain size (1 = one pixel of a 1080 frame), how much its colours differ
    float4 glow;      // strength, threshold, blur (parts of the shorter side), unused
    float4 glowTint;
};

constant float bandHue[8] = {0.0, 30.0/360.0, 60.0/360.0, 120.0/360.0, 180.0/360.0, 240.0/360.0, 270.0/360.0, 300.0/360.0};

float lum(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

float3 rgb2hsv(float3 c) {
    float4 K = float4(0.0, -1.0/3.0, 2.0/3.0, -1.0);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + 1e-6)), d / (q.x + 1e-6), q.x);
}

float3 hsv2rgb(float3 c) {
    float3 p = abs(fract(c.xxx + float3(1.0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0);
    return c.z * mix(float3(1.0), clamp(p - 1.0, 0.0, 1.0), c.y);
}

float hueDist(float a, float b) { float d = abs(a - b); return min(d, 1.0 - d); }

/// Weight of band `i` at hue `h`: 1 at its centre, falling linearly to 0 at
/// the centres of the bands on either side, so the weights of all bands add
/// up to 1 and a band's own colour is touched by that band alone.
float bandWeight(float h, int i) {
    float c = bandHue[i];
    float d = fract(h - c + 0.5) - 0.5;                       // signed offset, -0.5..0.5
    float span = d >= 0.0 ? fract(bandHue[(i + 1) % 8] - c + 1.0) : fract(c - bandHue[(i + 7) % 8] + 1.0);
    return max(0.0, 1.0 - abs(d) / span);
}

// A well mixed hash of three whole numbers (pcg3d, Jarzynski and Olano 2020).
uint3 pcg3d(uint3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
    return v;
}

/// Three bell-curved random numbers for one grain, new in every frame.
float3 grainCell(int2 at, uint seed) {
    uint3 a = pcg3d(uint3(uint(at.x + 65536), uint(at.y + 65536), seed));
    float3 u = (float3(a >> 8u) + 0.5) / 16777216.0, v = float3(pcg3d(a ^ 0x9e3779b9u) >> 8u) / 16777216.0;
    return clamp(sqrt(-2.0 * log(u)) * cos(6.2831853 * v), -3.5, 3.5);
}

/// Grain at a place given in pixels of a 1080 frame: coarser grain is smooth
/// between its cells and just as strong.
float3 grainAt(float2 at, float size, uint seed) {
    if (size <= 1.01) return grainCell(int2(floor(at)), seed);
    float2 p = at / size - 0.5, i = floor(p), f = p - i;
    f = f * f * (3.0 - 2.0 * f);
    float4 w = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y);
    int2 c = int2(i);
    return (grainCell(c, seed) * w.x + grainCell(c + int2(1, 0), seed) * w.y
            + grainCell(c + int2(0, 1), seed) * w.z + grainCell(c + int2(1, 1), seed) * w.w) / length(w);
}

/// A colour through a table, between the four nearest points of a
/// tetrahedron, as colour programs do; a 1D table is one row.
float3 throughTable(float3 c, texture3d<float> t) {
    int n = int(t.get_width());
    float3 p = saturate(c) * float(n - 1), a = min(floor(p), float(max(n - 2, 0))), f = p - a;
    uint3 i = uint3(a);
    if (t.get_height() == 1) {
        float3 o;
        for (int k = 0; k < 3; k++) o[k] = mix(t.read(uint3(i[k], 0, 0))[k], t.read(uint3(i[k] + 1, 0, 0))[k], f[k]);
        return o;
    }
    bool3 g = f.xyz >= f.yzx;    // r >= g, g >= b, b >= r
    uint3 one, two;              // the corners on the way from the near one to the far one
    float3 s;                    // fractions, largest first
    if (g.x) {
        if (g.y) { one = uint3(1, 0, 0); two = uint3(1, 1, 0); s = f.xyz; }
        else if (g.z) { one = uint3(0, 0, 1); two = uint3(1, 0, 1); s = f.zxy; }
        else { one = uint3(1, 0, 0); two = uint3(1, 0, 1); s = f.xzy; }
    } else {
        if (!g.y) { one = uint3(0, 0, 1); two = uint3(0, 1, 1); s = f.zyx; }
        else if (g.z) { one = uint3(0, 1, 0); two = uint3(0, 1, 1); s = f.yzx; }
        else { one = uint3(0, 1, 0); two = uint3(1, 1, 0); s = f.yxz; }
    }
    return t.read(i).rgb * (1.0 - s.x) + t.read(i + one).rgb * (s.x - s.y)
        + t.read(i + two).rgb * (s.y - s.z) + t.read(i + 1).rgb * s.z;
}

/// D-Log M to a normal picture. DJI publishes no formula; this is a log
/// curve fitted by others to DJI's own table (light = 10^((code - 0.652) /
/// 0.35) - 0.0193, 18 % grey at code 0.41), then a plain picture: mid grey
/// stays, and the highlights roll off to white at the top of the curve.
float3 fromDLogM(float3 c) {
    float3 light = max(pow(10.0, (c - 0.652) / 0.35) - 0.0193, 0.0);
    float3 x = light * 1.217;
    x = min(x * (1.0 + x / (11.99 * 11.99)) / (1.0 + x), 1.0);
    return select(1.099 * pow(x, 0.45) - 0.099, 4.5 * x, x < 0.018);
}

float3 fromCamera(float3 c, int input, texture3d<float> table) {
    return input == 0 ? c : input == 1 ? fromDLogM(c) : throughTable(c, table);
}

float max3(float3 c) { return max(c.r, max(c.g, c.b)); }

/// Gives a colour the luma `y2` (it has `y`), keeping its hue and how
/// colourful it is: the channels are scaled together. Next to black, where
/// scaling would only multiply noise, the change is added as grey instead.
/// A colour pushed past white moves toward grey of the same luma until it
/// fits, so no channel clips on its own and the hue never turns.
float3 withLuma(float3 rgb, float y, float y2) {
    float3 scaled = rgb * (y2 / max(y, 1e-4));
    float3 o = max(mix(rgb + (y2 - y), scaled, smoothstep(0.0, 0.04, y)), 0.0);
    float m = max3(o);
    if (m > 1.0) o = y2 >= 1.0 ? float3(1.0) : mix(o, float3(y2), (m - 1.0) / (m - y2));
    return o;
}

/// The tone controls as one curve on luma, each a monotone step on a range
/// of its own, applied one after another: tones never swap places, however
/// the sliders are combined.
float toneCurve(float y, constant LookParams &k) {
    float hi = k.a1.x, sh = k.a1.y, wh = k.a1.z, bl = k.a1.w;
    float t = (y - 0.4) / 0.6;                                     // highlights: 40 % to white, white stays
    if (t > 0.0 && t < 1.0) y += hi * 0.5 * t * t * (1.0 - t);
    t = y / 0.5;                                                   // shadows: black to 50 %, black stays
    if (t > 0.0 && t < 1.0) y += sh * 0.45 * t * (1.0 - t) * (1.0 - t);
    t = clamp((y - 0.55) / 0.45, 0.0, 1.0);                        // whites: moves the white point
    y += wh * 0.1 * t * t;
    t = clamp(y / 0.3, 0.0, 1.0);                                  // blacks: moves the black point
    y = max(0.0, y + bl * 0.14 * (1.0 - t) * (1.0 - t));
    if (k.a0.y != 0.0) {                                           // brightness: mid tones, ends stay
        float c = clamp(y, 0.0, 1.0);
        y += pow(c, exp2(-k.a0.y * 0.5)) - c;
    }
    if (k.a0.z != 0.0) {                                           // contrast: an S-curve about 50 %
        float c = clamp(y, 0.0, 1.0), p = exp2(k.a0.z * 0.6);
        float s = c < 0.5 ? 0.5 * pow(2.0 * c, p) : 1.0 - 0.5 * pow(2.0 - 2.0 * c, p);
        y += s - c;
    }
    return y;
}

/// `l0`, `blurSmall` and `blurBig` are the source luma at the pixel and
/// averaged around it, for sharpen, noise reduction and clarity.
float3 applyLook(float3 rgb, float l0, float blurSmall, float blurBig, constant LookParams &k) {
    float fineDetail = l0 - blurSmall, broadDetail = l0 - blurBig;
    rgb -= k.s0.y * 0.9 * fineDetail;                       // noise reduction
    rgb += k.s0.x * 1.3 * fineDetail;                       // sharpen
    if (k.a2.y != 0.0) {                                    // clarity: broad local contrast, mostly mid tones
        rgb = max(rgb, 0.0);
        float y = lum(rgb);
        float w = 1.0 - smoothstep(0.25, 0.5, abs(y - 0.5));
        rgb = withLuma(rgb, y, max(0.0, y + k.a2.y * 0.9 * broadDetail * w));
    }

    if (k.a0.x != 0.0) {                                    // exposure: a gain in light, ±1.5 stops
        float g = exp2(k.a0.x * 1.5);
        float3 lin = pow(max(rgb, 0.0), 2.2) * g;
        float m = max3(lin);
        if (g > 1.0) {
            // A shoulder instead of a hard clip, the same for all three
            // channels, so bright colours roll toward white with their hue.
            float knee = 1.0 - 0.25 * saturate(g - 1.0);
            if (m > knee) {
                float m2 = knee + (1.0 - knee) * (1.0 - exp(-(m - knee) / max(1.0 - knee, 1e-3)));
                // Toward white in the picture's own encoding, so the hue holds.
                rgb = mix(pow(lin * (m2 / m), 1.0 / 2.2), float3(pow(m2, 1.0 / 2.2)), 0.5 * saturate((m - knee) / 2.0));
            } else {
                rgb = pow(lin, 1.0 / 2.2);
            }
        } else {
            rgb = pow(lin, 1.0 / 2.2);
        }
    }
    // White balance: warmer is more red and less blue, tint trades green for magenta.
    rgb *= float3(1.0 + 0.16 * k.a2.z, 1.0, 1.0 - 0.16 * k.a2.z);
    rgb *= float3(1.0 + 0.06 * k.a2.w, 1.0 - 0.12 * k.a2.w, 1.0 + 0.06 * k.a2.w);

    // Each stage runs only when its sliders are set, so a look at 0 gives
    // back the source exactly, even values a little outside 0-1 from video.
    if (any(k.a1 != 0.0) || k.a0.y != 0.0 || k.a0.z != 0.0) {
        rgb = max(rgb, 0.0);
        float y0 = lum(rgb);
        rgb = withLuma(rgb, y0, toneCurve(y0, k));
    }

    if (k.a0.w != 0.0 || k.a2.x != 0.0) {
        float L = lum(rgb);
        float3 hsv0 = rgb2hsv(max(rgb, 0.0));
        // Saturation and vibrance scale colour away from grey. Vibrance works
        // mostly on weak colours. A boost stops at the edge of the colour range,
        // so no channel clips and brightness stays.
        float s0 = clamp(hsv0.y, 0.0, 1.0);
        float vib = k.a2.x > 0.0 ? 1.0 + 1.2 * k.a2.x * (1.0 - s0) : 1.0 + k.a2.x * (1.0 - 0.5 * s0);
        float f = (1.0 + k.a0.w) * vib;
        float3 chroma = rgb - L;
        if (f > 1.0) {
            float room = 1e6;
            for (int c = 0; c < 3; c++) {
                if (chroma[c] < -1e-5) room = min(room, max(L, 0.0) / -chroma[c]);
                if (chroma[c] > 1e-5) room = min(room, max(1.0 - L, 0.0) / chroma[c]);
            }
            f = min(f, max(room, 1.0));
        }
        rgb = L + chroma * f;
    }

    // HSL: each band and each picked colour shifts hue, scales saturation and value.
    float3 hsv = rgb2hsv(max(rgb, 0.0));
    float colourful = smoothstep(0.04, 0.2, hsv.y);
    float dh = 0.0, ds = 0.0, dv = 0.0;
    for (int i = 0; i < 8; i++) {
        float w = bandWeight(hsv.x, i) * colourful;
        dh += w * k.bands[i].x; ds += w * k.bands[i].y; dv += w * k.bands[i].z;
    }
    for (int i = 0; i < 4; i++) {
        if (k.pickAdj[i].w < 0.5) continue;
        float w = max(0.0, 1.0 - hueDist(hsv.x, k.pick[i].x) / max(k.pick[i].w, 0.01));
        w *= max(0.0, 1.0 - abs(hsv.y - k.pick[i].y) / 0.6) * colourful;
        dh += w * k.pickAdj[i].x; ds += w * k.pickAdj[i].y; dv += w * k.pickAdj[i].z;
    }
    if (dh != 0.0 || ds != 0.0 || dv != 0.0) {
        hsv.x = fract(hsv.x + dh * (30.0 / 360.0) + 1.0);
        hsv.y = clamp(hsv.y * (1.0 + ds), 0.0, 1.0);
        hsv.z = max(0.0, hsv.z * (1.0 + dv * 0.5));
        rgb = hsv2rgb(hsv);
    }

    return rgb;
}

/// What happens to the finished picture as a whole, in the order of a
/// camera and its film: spilled light, a lifted black, grain, dark corners.
float3 applyFilm(float3 rgb, float2 uv, float3 light, constant LookParams &k) {
    if (k.glow.x != 0.0) rgb += light * (1.0 - min(rgb, 1.0));   // laid over like a second exposure
    rgb = rgb * (1.0 - 0.2 * k.s0.z) + 0.1 * k.s0.z;
    float2 px = 1.0 / k.texel.xy;                                // the picture's size
    if (k.s1.x != 0.0) {
        float3 n = grainAt(uv * px * (1080.0 / min(px.x, px.y)), k.film.z, as_type<uint>(k.s1.z));
        rgb += k.s1.x * mix(float3(n.g), n, k.film.w);
    }
    if (k.s0.w != 0.0) {                                         // a lens's own falloff: cos to the 4th of the angle
        float c = cos(k.s0.w * length((uv - 0.5) * px) / (0.5 * length(px)));
        rgb *= c * c * c * c;
    }
    return rgb;
}

/// The light a glow takes from one colour: nothing up to the threshold, then
/// a curve that sets in softly and reaches the full strength at white.
float3 glowLight(float3 c, constant LookParams &k) {
    float room = 1.0 - k.glow.y;
    float3 u = saturate((saturate(c) - k.glow.y) / room), d = 1.0 - u;
    return saturate(u - 0.5 * room * (d - d * d * d)) * k.glow.x * k.glowTint.rgb;
}

float4 finish(float3 rgbIn, float a, constant LayerParams &p) {
    float3 rgb = convertSpace(rgbIn, p.mode);
    float alpha = (p.alpha == 1 ? a : 1.0) * p.opacity;
    return float4(rgb * alpha, alpha);
}

// Solid boxes over the picture: how many, whether the canvas is HLG, then
// each box's edges in the stored frame and its colour. They replace the
// picture outright: no pixel of what is under them takes part in anything.
struct BoxParams { float4 head; float4 box[32]; };

bool covered(float2 uv, constant BoxParams &b, constant LayerParams &p, thread float4 &out) {
    for (int i = int(b.head.x) - 1; i >= 0; i--) {
        float4 e = b.box[i * 2];
        if (uv.x >= e.x && uv.y >= e.y && uv.x <= e.z && uv.y <= e.w) {
            float3 c = b.box[i * 2 + 1].rgb;
            out = float4(b.head.y > 0.5 ? convertSpace(c, 1) : c, 1.0) * p.opacity;
            return true;
        }
    }
    return false;
}

float3 yuv(float3 ycc, constant LayerParams &p) {
    float y = (ycc.x - p.range.x) * p.range.y;
    float2 c = (ycc.yz - p.range.z) * p.range.w;
    return p.yuvToRGB * float3(y, c.x, c.y);
}

// The kinds of decoded picture, each read at a place as colour with alpha.
struct Biplanar {     // 4:2:0 two-plane, 8 or 10 bit (420v, 420f, x420, xf20)
    texture2d<float> y, c; sampler s;
    float luma(float2 uv, constant LayerParams &p) const { return (y.sample(s, uv).r - p.range.x) * p.range.y; }
    float4 color(float2 uv, constant LayerParams &p) const { return float4(yuv(float3(y.sample(s, uv).r, c.sample(s, uv).rg), p), 1.0); }
};
struct AYUV {         // 4:4:4:4 16-bit, ordered A Y Cb Cr (y416): ProRes 4444 and HEVC with alpha
    texture2d<float> t; sampler s;
    float luma(float2 uv, constant LayerParams &p) const { return (t.sample(s, uv).g - p.range.x) * p.range.y; }
    float4 color(float2 uv, constant LayerParams &p) const { float4 v = t.sample(s, uv); return float4(yuv(v.gba, p), v.r); }
};
struct Packed {       // already RGB (BGRA 8-bit)
    texture2d<float> t; sampler s;
    float luma(float2 uv, constant LayerParams &p) const { return lum(t.sample(s, uv).rgb); }
    float4 color(float2 uv, constant LayerParams &p) const { return t.sample(s, uv); }
};

struct Tables {
    texture3d<float> look, input;
    constant float4 *curves;
};

template <typename Source>
float lumaAt(Source src, float2 uv, constant LayerParams &p, Tables t) {
    float y = src.luma(uv, p);
    return p.input == 0 ? y : lum(fromCamera(float3(y), p.input, t.input));
}

/// The graded colour at a place, before what belongs to the whole picture.
template <typename Source>
float4 graded(Source src, float2 uv, constant LayerParams &p, constant LookParams &look, Tables tables) {
    float4 v = src.color(uv, p);
    float3 rgb = fromCamera(v.rgb, p.input, tables.input);
    if (look.s1.y > 0.5) {
        float small = 0.0, big = 0.0, here = 0.0;
        // Neighbourhood luma: 4 neighbours one pixel away; for clarity two
        // rings of 8 samples, at the clarity radius (texel.z, in pixels) and
        // half of it, turned against each other.
        if (look.s0.x != 0.0 || look.s0.y != 0.0 || look.a2.y != 0.0) {
            float2 t = look.texel.xy;
            #define L(at) lumaAt(src, at, p, tables)
            here = L(uv);
            small = 0.25 * (L(uv + float2(t.x, 0)) + L(uv - float2(t.x, 0)) + L(uv + float2(0, t.y)) + L(uv - float2(0, t.y)));
            if (look.a2.y != 0.0) {
                for (int i = 0; i < 8; i++) {
                    float a1 = float(i) * 0.785398, a2 = a1 + 0.392699;
                    big += 0.6 * L(uv + float2(cos(a1), sin(a1)) * t * look.texel.z);
                    big += 0.4 * L(uv + float2(cos(a2), sin(a2)) * t * look.texel.z * 0.5);
                }
                big *= 0.125;
            }
        }
        rgb = applyLook(rgb, here, small, big, look);
        if (look.film.x > 0.0) rgb = mix(rgb, throughTable(rgb, tables.look), look.film.x);
        if (look.film.y > 0.5) {
            float3 at = saturate(rgb) * 255.0, i = min(floor(at), 254.0), f = at - i;
            for (int c = 0; c < 3; c++) rgb[c] = mix(tables.curves[int(i[c])][c], tables.curves[int(i[c]) + 1][c], f[c]);
        }
    }
    return float4(rgb, v.a);
}

template <typename Source>
float4 drawSource(VertexOut in, Source src, constant LayerParams &p, constant LookParams &look, constant MaskParams &mask,
                  constant BoxParams &boxes, Tables tables, texture2d<float> light, sampler s, float2 dx, float2 dy) {
    float4 box;
    if (p.glow == 1) {
        // Drawn small: four places in each pixel, so a small bright spot
        // does not come and go as it moves. What is under a box gives no light.
        float3 sum = 0.0;
        for (int k = 0; k < 4; k++) {
            float2 uv = in.uv + dx * (k % 2 == 0 ? -0.25 : 0.25) + dy * (k < 2 ? -0.25 : 0.25);
            if (covered(uv, boxes, p, box)) continue;
            float4 c = graded(src, uv, p, look, tables);
            sum += glowLight(c.rgb, look) * (p.alpha == 1 ? c.a : 1.0);
        }
        return float4(sum * 0.25, 1.0);
    }
    if (covered(in.uv, boxes, p, box)) return box * maskAt(in.position.xy, mask);
    float4 c = graded(src, in.uv, p, look, tables);
    if (look.s1.y > 0.5) c.rgb = applyFilm(c.rgb, in.uv, look.glow.x > 0.0 ? light.sample(s, in.uv).rgb : float3(0.0), look);
    return finish(c.rgb, c.a, p) * maskAt(in.position.xy, mask);
}

#define SOURCE_ARGUMENTS \
    sampler s [[sampler(0)]], \
    texture3d<float> lookTable [[texture(2)]], \
    texture3d<float> inputTable [[texture(3)]], \
    texture2d<float> light [[texture(4)]], \
    constant LayerParams &p [[buffer(0)]], \
    constant LookParams &look [[buffer(1)]], \
    constant MaskParams &mask [[buffer(2)]], \
    constant BoxParams &boxes [[buffer(3)]], \
    constant float4 *curves [[buffer(4)]]
#define DRAW(SOURCE) drawSource(in, SOURCE, p, look, mask, boxes, Tables{lookTable, inputTable, curves}, light, s, dfdx(in.uv), dfdy(in.uv))

fragment float4 biplanarFragment(VertexOut in [[stage_in]], texture2d<float> lumaTex [[texture(0)]],
                                 texture2d<float> chromaTex [[texture(1)]], SOURCE_ARGUMENTS) {
    return DRAW((Biplanar{lumaTex, chromaTex, s}));
}

fragment float4 ayuvFragment(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]], SOURCE_ARGUMENTS) {
    return DRAW((AYUV{tex, s}));
}

fragment float4 rgbFragment(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]], SOURCE_ARGUMENTS) {
    return DRAW((Packed{tex, s}));
}

// A layer that already went through its effects: premultiplied RGBA in the
// output space, placed with the layer's quad.
fragment float4 compositeFragment(VertexOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  sampler s [[sampler(0)]],
                                  constant float &opacity [[buffer(0)]],
                                  constant MaskParams &mask [[buffer(2)]]) {
    return tex.sample(s, in.uv) * opacity * maskAt(in.position.xy, mask);
}

// The whole HLG frame, finished, turned into its SDR preview.
fragment float4 sdrViewFragment(VertexOut in [[stage_in]],
                                texture2d<float> tex [[texture(0)]],
                                sampler s [[sampler(0)]],
                                constant float &rollOff [[buffer(0)]]) {
    return float4(sdrView(tex.sample(s, in.uv).rgb, rollOff > 0.5), 1.0);
}

// MARK: person matte and depth layers

// Normal cumulative distribution: a step edge blurred by a Gaussian of
// sigma 1 is phi(distance), so cutting and softening need no filtering.
float phi(float x) { x = clamp(x, -6.0, 6.0); return 0.5 * (1.0 + tanh(0.7978845608 * (x + 0.044715 * x * x * x))); }

struct MatteParams {
    float4 range;    // yOffset, yScale (from the stored codes to 0..1), output pixels per matte pixel, unused
};

// A stored matte (tight on top, wide below, distance codes) placed like its
// clip, as distances in output pixels: r tight, g wide.
fragment float4 matteFragment(VertexOut in [[stage_in]],
                              texture2d<float> luma [[texture(0)]],
                              sampler s [[sampler(0)]],
                              constant MatteParams &m [[buffer(0)]]) {
    float halfRow = 0.5 / float(luma.get_height());
    float2 top = float2(in.uv.x, clamp(in.uv.y * 0.5, 0.0, 0.5 - halfRow));
    float2 bottom = float2(in.uv.x, clamp(0.5 + in.uv.y * 0.5, 0.5 + halfRow, 1.0));
    float t = (luma.sample(s, top).r - m.range.x) * m.range.y * 255.0;
    float w = (luma.sample(s, bottom).r - m.range.x) * m.range.y * 255.0;
    return float4((t - 128.0) * 0.25 * m.range.z, (w - 128.0) * 0.25 * m.range.z, 0.0, 1.0);
}

struct DepthParams {
    float4 edge;     // edge colour (SDR RGB), strength 0..1
    float4 a;        // edge radius (output px), softness, cut inset, cut softness
    float4 b;        // profile full to, profile zero at (fractions of the height), output width, height
    float4 c;        // output is HLG (1), cut by the wide matte (1) or the tight one (0), opacity, unused
    float4 shadow;   // shadow colour (SDR RGB), opacity (0 off)
    float4 shadowAt; // shadow offset in layer texture units (x, y)
};

// A depth composition from its two passes, each already drawn alone and
// through the clip's effects (premultiplied, output space): the shadow the
// elements cast on the wall and the back pass, both cut by the person's
// tight matte; the lit outline in the band between the tight matte and the
// grown wide one; then the front pass.
fragment float4 depthFragment(VertexOut in [[stage_in]],
                              texture2d<float> back [[texture(0)]],
                              texture2d<float> matte [[texture(1)]],
                              texture2d<float> front [[texture(2)]],
                              texture2d<float> shadow [[texture(3)]],
                              sampler s [[sampler(0)]],
                              constant DepthParams &d [[buffer(1)]],
                              constant MaskParams &mask [[buffer(2)]]) {
    int mode = d.c.x > 0.5 ? 1 : 0;
    float4 pb = back.sample(s, in.uv);
    float4 pf = front.sample(s, in.uv);
    float2 st = in.position.xy / d.b.zw;
    float2 m = matte.sample(s, st).rg;
    float cut = phi(((d.c.y > 0.5 ? m.y : m.x) - d.a.z) / max(d.a.w, 0.001));
    float3 C = float3(0.0);
    float A = 0.0;
    if (d.shadow.w > 0.0) {
        float2 su = in.uv - d.shadowAt.xy;
        float sa = (su.x < 0.0 || su.y < 0.0 || su.x > 1.0 || su.y > 1.0) ? 0.0 : shadow.sample(s, su).r;
        A = sa * d.shadow.w * (1.0 - cut);
        C = convertSpace(d.shadow.rgb, mode) * A;
    }
    float ab = pb.a * (1.0 - cut);
    C = pb.rgb * (1.0 - cut) + C * (1.0 - ab);
    A = ab + A * (1.0 - ab);
    if (d.edge.w > 0.0) {
        float prof = st.y < d.b.x ? 1.0 : max(0.0, (d.b.y - st.y) / max(d.b.y - d.b.x, 0.001));
        float soft = max(d.a.y, 0.001);
        float e = phi((m.y + d.a.x) / soft) * (1.0 - phi(m.x / soft)) * prof * d.edge.w;
        C = convertSpace(d.edge.rgb, mode) * e + C * (1.0 - e);
        A = e + A * (1.0 - e);
    }
    C = pf.rgb + C * (1.0 - pf.a);
    A = pf.a + A * (1.0 - pf.a);
    return float4(C, A) * d.c.z * maskAt(in.position.xy, mask);
}

// The alpha of the passes that cast a shadow, at a quarter of the size:
// p = use back, use front, one layer texel (x, y). Four bilinear samples
// average the 4x4 layer pixels under each texel.
fragment float4 shadowAlphaFragment(VertexOut in [[stage_in]],
                                    texture2d<float> back [[texture(0)]],
                                    texture2d<float> front [[texture(1)]],
                                    sampler s [[sampler(0)]],
                                    constant float4 &p [[buffer(0)]]) {
    float ab = 0.0, af = 0.0;
    for (int k = 0; k < 4; k++) {
        float2 o = float2(k % 2 == 0 ? -1.0 : 1.0, k < 2 ? -1.0 : 1.0) * p.zw;
        ab += back.sample(s, in.uv + o).a;
        af += front.sample(s, in.uv + o).a;
    }
    float a = 1.0 - (1.0 - 0.25 * ab * p.x) * (1.0 - 0.25 * af * p.y);
    return float4(a);
}

// One direction of a Gaussian blur: p = step (x, y in texture units), sigma in texels.
fragment float4 shadowBlurFragment(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   sampler s [[sampler(0)]],
                                   constant float4 &p [[buffer(0)]]) {
    float sigma = max(p.z, 0.3);
    float stride = max(1.0, sigma / 3.0);
    float sum = 0.0, total = 0.0;
    for (int k = -9; k <= 9; k++) {
        float x = float(k) * stride;
        float w = exp(-0.5 * x * x / (sigma * sigma));
        sum += tex.sample(s, in.uv + p.xy * x).r * w;
        total += w;
    }
    return float4(sum / total);
}

// The same blur for the colours of a glow.
fragment float4 glowBlurFragment(VertexOut in [[stage_in]],
                                 texture2d<float> tex [[texture(0)]],
                                 sampler s [[sampler(0)]],
                                 constant float4 &p [[buffer(0)]]) {
    float sigma = max(p.z, 0.3), stride = max(1.0, sigma / 4.0), total = 0.0;
    float3 sum = 0.0;
    for (int k = -12; k <= 12; k++) {
        float x = float(k) * stride, w = exp(-0.5 * x * x / (sigma * sigma));
        sum += tex.sample(s, in.uv + p.xy * x).rgb * w;
        total += w;
    }
    return float4(sum / total, 1.0);
}
"""
