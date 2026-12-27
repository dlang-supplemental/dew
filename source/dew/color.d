/// Wide-gamut color science, exact ICC-compatible matrix+TRC profiles, Oklab/OKLCH,
/// 5 gamut-mapping algorithms, OS-aware ColorPipeline, and cached 17^3 tetrahedral 3D LUTs.
///
/// Deliberately separate from `dew.raster` so the `dew:raster` subpackage stays standalone.
module dew.color;

import dew.display_list : ColorRgba;
import std.algorithm : clamp, max, min;
import std.math : atan2, cbrt, cos, fabs, floor, isFinite, pow, sin, sqrt, tanh, PI;

/// Color space tag carried by policies, nodes, display commands, and images.
enum ColorSpace : ubyte
{
    inherit,
    srgb,
    linearSrgb,
    displayP3,
    adobeRgb,
    rec2020,
    scRgb,
}

/// Gamut-mapping algorithm used when source chromaticities exceed the destination gamut.
enum GamutMapping : ubyte
{
    inherit,
    oklchCss4,
    perceptualSoft,
    relativeColorimetric,
    saturation,
    clip,
}

/// App-level color management strategy.
enum ColorManagementMode : ubyte
{
    /// OS-aware: uses sRGB when Windows ACM/HDR manages SDR-to-panel (prevents double transforms),
    /// otherwise maps into the active monitor ICC profile.
    autoManaged,
    /// Always map into the probed monitor ICC profile even if OS Advanced Color is reported active.
    forceMonitorIcc,
    /// Soft-proof or lock rendering into `ColorManagementPolicy.targetSpaceOverride`.
    forceTargetSpace,
    /// Passthrough: raw values written straight to the display surface without conversion.
    unmanaged,
}

/// App-level color management policy attached to `RenderPolicy` and `DisplayList`.
struct ColorManagementPolicy
{
    ColorManagementMode mode = ColorManagementMode.autoManaged;
    ColorSpace appSourceSpace = ColorSpace.srgb;
    ColorSpace targetSpaceOverride = ColorSpace.srgb;
    GamutMapping gamutMapping = GamutMapping.oklchCss4;
    bool enableWideGamutSwapchain = true;
    bool softProofOutOfGamutWarning = false;
}

// ---------------------------------------------------------------------------
// Enum serialization & labels
// ---------------------------------------------------------------------------

string colorSpaceId(ColorSpace cs) @safe pure nothrow
{
    final switch (cs)
    {
    case ColorSpace.inherit:    return "inherit";
    case ColorSpace.srgb:       return "srgb";
    case ColorSpace.linearSrgb: return "linear-srgb";
    case ColorSpace.displayP3:  return "display-p3";
    case ColorSpace.adobeRgb:   return "adobe-rgb";
    case ColorSpace.rec2020:    return "rec2020";
    case ColorSpace.scRgb:      return "scrgb";
    }
}

string colorSpaceLabel(ColorSpace cs) @safe pure nothrow
{
    final switch (cs)
    {
    case ColorSpace.inherit:    return "Inherit";
    case ColorSpace.srgb:       return "sRGB";
    case ColorSpace.linearSrgb: return "Linear sRGB";
    case ColorSpace.displayP3:  return "Display P3";
    case ColorSpace.adobeRgb:   return "Adobe RGB";
    case ColorSpace.rec2020:    return "Rec. 2020";
    case ColorSpace.scRgb:      return "scRGB";
    }
}

ColorSpace parseColorSpace(const(char)[] raw, ColorSpace fallback = ColorSpace.srgb) @safe pure nothrow
{
    switch (raw)
    {
    case "inherit":
        return ColorSpace.inherit;
    case "srgb":
    case "sRGB":
        return ColorSpace.srgb;
    case "linear-srgb":
    case "linearSrgb":
    case "linear":
        return ColorSpace.linearSrgb;
    case "display-p3":
    case "displayP3":
    case "dci-p3":
    case "p3":
        return ColorSpace.displayP3;
    case "adobe-rgb":
    case "adobeRgb":
    case "adobergb":
        return ColorSpace.adobeRgb;
    case "rec2020":
    case "rec-2020":
    case "bt2020":
        return ColorSpace.rec2020;
    case "scrgb":
    case "sc-rgb":
    case "scRgb":
        return ColorSpace.scRgb;
    default:
        return fallback;
    }
}

string gamutMappingId(GamutMapping gm) @safe pure nothrow
{
    final switch (gm)
    {
    case GamutMapping.inherit:              return "inherit";
    case GamutMapping.oklchCss4:            return "oklch-css4";
    case GamutMapping.perceptualSoft:       return "perceptual-soft";
    case GamutMapping.relativeColorimetric: return "relative-colorimetric";
    case GamutMapping.saturation:           return "saturation";
    case GamutMapping.clip:                 return "clip";
    }
}

string gamutMappingLabel(GamutMapping gm) @safe pure nothrow
{
    final switch (gm)
    {
    case GamutMapping.inherit:              return "Inherit";
    case GamutMapping.oklchCss4:            return "OKLCH (CSS 4)";
    case GamutMapping.perceptualSoft:       return "Perceptual (Soft)";
    case GamutMapping.relativeColorimetric: return "Relative Colorimetric";
    case GamutMapping.saturation:           return "Saturation";
    case GamutMapping.clip:                 return "Clip";
    }
}

GamutMapping parseGamutMapping(const(char)[] raw, GamutMapping fallback = GamutMapping.oklchCss4) @safe pure nothrow
{
    switch (raw)
    {
    case "inherit":
        return GamutMapping.inherit;
    case "oklch-css4":
    case "oklchCss4":
    case "oklch":
    case "css4":
        return GamutMapping.oklchCss4;
    case "perceptual-soft":
    case "perceptualSoft":
    case "perceptual":
        return GamutMapping.perceptualSoft;
    case "relative-colorimetric":
    case "relativeColorimetric":
    case "relative":
        return GamutMapping.relativeColorimetric;
    case "saturation":
        return GamutMapping.saturation;
    case "clip":
        return GamutMapping.clip;
    default:
        return fallback;
    }
}

string colorManagementModeId(ColorManagementMode m) @safe pure nothrow
{
    final switch (m)
    {
    case ColorManagementMode.autoManaged:      return "auto";
    case ColorManagementMode.forceMonitorIcc:  return "monitor-icc";
    case ColorManagementMode.forceTargetSpace: return "target-space";
    case ColorManagementMode.unmanaged:        return "unmanaged";
    }
}

string colorManagementModeLabel(ColorManagementMode m) @safe pure nothrow
{
    final switch (m)
    {
    case ColorManagementMode.autoManaged:      return "Auto (OS-Aware)";
    case ColorManagementMode.forceMonitorIcc:  return "Monitor ICC";
    case ColorManagementMode.forceTargetSpace: return "Target Space";
    case ColorManagementMode.unmanaged:        return "Unmanaged";
    }
}

ColorManagementMode parseColorManagementMode(const(char)[] raw,
    ColorManagementMode fallback = ColorManagementMode.autoManaged) @safe pure nothrow
{
    switch (raw)
    {
    case "auto":
    case "auto-managed":
    case "autoManaged":
        return ColorManagementMode.autoManaged;
    case "monitor-icc":
    case "force-monitor-icc":
    case "forceMonitorIcc":
    case "icc":
        return ColorManagementMode.forceMonitorIcc;
    case "target-space":
    case "force-target-space":
    case "forceTargetSpace":
    case "proof":
        return ColorManagementMode.forceTargetSpace;
    case "unmanaged":
    case "off":
    case "none":
        return ColorManagementMode.unmanaged;
    default:
        return fallback;
    }
}

// ---------------------------------------------------------------------------
// Linear algebra (Vec3, Mat3)
// ---------------------------------------------------------------------------

struct Vec3
{
    float x = 0, y = 0, z = 0;

    Vec3 opBinary(string op)(const Vec3 rhs) const @safe @nogc pure nothrow
    if (op == "+" || op == "-")
    {
        mixin("return Vec3(x " ~ op ~ " rhs.x, y " ~ op ~ " rhs.y, z " ~ op ~ " rhs.z);");
    }

    Vec3 opBinary(string op)(float s) const @safe @nogc pure nothrow
    if (op == "*")
    {
        return Vec3(x * s, y * s, z * s);
    }
}

struct Mat3
{
    float[9] m = [1, 0, 0, 0, 1, 0, 0, 0, 1];

    Vec3 opBinary(string op : "*")(const Vec3 v) const @safe @nogc pure nothrow
    {
        return Vec3(
            m[0] * v.x + m[1] * v.y + m[2] * v.z,
            m[3] * v.x + m[4] * v.y + m[5] * v.z,
            m[6] * v.x + m[7] * v.y + m[8] * v.z,
        );
    }

    Mat3 opBinary(string op : "*")(const Mat3 b) const @safe @nogc pure nothrow
    {
        Mat3 r;
        foreach (row; 0 .. 3)
            foreach (col; 0 .. 3)
                r.m[row * 3 + col] =
                    m[row * 3 + 0] * b.m[0 * 3 + col] +
                    m[row * 3 + 1] * b.m[1 * 3 + col] +
                    m[row * 3 + 2] * b.m[2 * 3 + col];
        return r;
    }

    double determinant() const @safe @nogc pure nothrow
    {
        return cast(double) m[0] * (cast(double) m[4] * m[8] - cast(double) m[5] * m[7])
             - cast(double) m[1] * (cast(double) m[3] * m[8] - cast(double) m[5] * m[6])
             + cast(double) m[2] * (cast(double) m[3] * m[7] - cast(double) m[4] * m[6]);
    }

    bool invert(out Mat3 inv) const @safe @nogc pure nothrow
    {
        const double det = determinant();
        if (fabs(det) < 1e-12 || !isFinite(det))
            return false;
        const double idet = 1.0 / det;
        inv.m[0] = cast(float)((cast(double) m[4] * m[8] - cast(double) m[5] * m[7]) * idet);
        inv.m[1] = cast(float)((cast(double) m[2] * m[7] - cast(double) m[1] * m[8]) * idet);
        inv.m[2] = cast(float)((cast(double) m[1] * m[5] - cast(double) m[2] * m[4]) * idet);
        inv.m[3] = cast(float)((cast(double) m[5] * m[6] - cast(double) m[3] * m[8]) * idet);
        inv.m[4] = cast(float)((cast(double) m[0] * m[8] - cast(double) m[2] * m[6]) * idet);
        inv.m[5] = cast(float)((cast(double) m[2] * m[3] - cast(double) m[0] * m[5]) * idet);
        inv.m[6] = cast(float)((cast(double) m[3] * m[7] - cast(double) m[4] * m[6]) * idet);
        inv.m[7] = cast(float)((cast(double) m[1] * m[6] - cast(double) m[0] * m[7]) * idet);
        inv.m[8] = cast(float)((cast(double) m[0] * m[4] - cast(double) m[1] * m[3]) * idet);
        return true;
    }

    static Mat3 fromColumns(Vec3 c0, Vec3 c1, Vec3 c2) @safe @nogc pure nothrow
    {
        return Mat3([c0.x, c1.x, c2.x, c0.y, c1.y, c2.y, c0.z, c1.z, c2.z]);
    }
}

/// Compute exact 3x3 linear RGB -> CIE XYZ matrix from CIE 1931 xy primaries and white point.
Mat3 rgbToXyzFromPrimaries(double rx, double ry, double gx, double gy,
    double bx, double by, double wx, double wy) @safe @nogc pure nothrow
{
    const Vec3 cr = Vec3(cast(float)(rx / ry), 1.0f, cast(float)((1.0 - rx - ry) / ry));
    const Vec3 cg = Vec3(cast(float)(gx / gy), 1.0f, cast(float)((1.0 - gx - gy) / gy));
    const Vec3 cb = Vec3(cast(float)(bx / by), 1.0f, cast(float)((1.0 - bx - by) / by));
    const Mat3 prim = Mat3.fromColumns(cr, cg, cb);
    Mat3 primInv;
    if (!prim.invert(primInv))
        return Mat3.init;
    const Vec3 wxyz = Vec3(cast(float)(wx / wy), 1.0f, cast(float)((1.0 - wx - wy) / wy));
    const Vec3 s = primInv * wxyz;
    return Mat3([
        cr.x * s.x, cg.x * s.y, cb.x * s.z,
        cr.y * s.x, cg.y * s.y, cb.y * s.z,
        cr.z * s.x, cg.z * s.y, cb.z * s.z,
    ]);
}

/// Exact Bradford chromatic adaptation matrix mapping XYZ from `srcWhite` to `dstWhite`.
Mat3 bradfordAdaptationMatrix(Vec3 srcWhite, Vec3 dstWhite) @safe @nogc pure nothrow
{
    static immutable Mat3 mBfd = Mat3([
         0.8951f,  0.2664f, -0.1614f,
        -0.7502f,  1.7135f,  0.0367f,
         0.0389f, -0.0685f,  1.0296f,
    ]);
    static immutable Mat3 mBfdInv = Mat3([
         0.9869929f, -0.1470543f,  0.1599627f,
         0.4323053f,  0.5183603f,  0.0492912f,
        -0.0085287f,  0.0400428f,  0.9684867f,
    ]);
    const Vec3 sCone = mBfd * srcWhite;
    const Vec3 dCone = mBfd * dstWhite;
    const Mat3 diag = Mat3([
        sCone.x != 0 ? dCone.x / sCone.x : 1.0f, 0, 0,
        0, sCone.y != 0 ? dCone.y / sCone.y : 1.0f, 0,
        0, 0, sCone.z != 0 ? dCone.z / sCone.z : 1.0f,
    ]);
    return mBfdInv * diag * mBfd;
}

enum Vec3 illuminantD50 = Vec3(0.96422f, 1.0f, 0.82521f);
enum Vec3 illuminantD65 = Vec3(0.95047f, 1.0f, 1.08883f);

Mat3 bradfordD50ToD65() @safe @nogc pure nothrow
{
    return bradfordAdaptationMatrix(illuminantD50, illuminantD65);
}

// ---------------------------------------------------------------------------
// Transfer curves (EOTF / OETF)
// ---------------------------------------------------------------------------

enum TransferKind : ubyte
{
    srgb,
    linear,
    gamma,
    rec2020,
    parametric,
    lut1D,
}

/// Parametric or LUT tone reproduction curve (compatible with ICC `curv` & `para` types 0..4).
struct TransferCurve
{
    TransferKind kind = TransferKind.srgb;
    float gamma = 2.2f;
    // ICC `para` coefficients: g, a, b, c, d, e, f
    float pG = 2.4f, pA = 1.0f / 1.055f, pB = 0.055f / 1.055f, pC = 1.0f / 12.92f;
    float pD = 0.04045f, pE = 0.0f, pF = 0.0f;
    /// Downsampled 256-entry encoded -> linear curve for `TransferKind.lut1D`.
    float[256] lut = 0;

    static TransferCurve srgbCurve() @safe @nogc pure nothrow
    {
        return TransferCurve(TransferKind.srgb);
    }

    static TransferCurve linearCurve() @safe @nogc pure nothrow
    {
        return TransferCurve(TransferKind.linear);
    }

    static TransferCurve gammaCurve(float g) @safe @nogc pure nothrow
    {
        TransferCurve t;
        t.kind = TransferKind.gamma;
        t.gamma = (g > 0.05f && g < 20.0f) ? g : 2.2f;
        return t;
    }

    static TransferCurve rec2020Curve() @safe @nogc pure nothrow
    {
        return TransferCurve(TransferKind.rec2020);
    }

    /// Decode encoded signal value `v` to linear light (EOTF).
    float toLinear(float v) const @safe @nogc pure nothrow
    {
        final switch (kind)
        {
        case TransferKind.srgb:
            {
                const float av = fabs(v);
                const float lin = av <= 0.04045f ? (av / 12.92f) : pow((av + 0.055f) / 1.055f, 2.4f);
                return v < 0 ? -lin : lin;
            }
        case TransferKind.linear:
            return v;
        case TransferKind.gamma:
            {
                const float av = fabs(v);
                const float lin = av <= 0.0f ? 0.0f : pow(av, gamma);
                return v < 0 ? -lin : lin;
            }
        case TransferKind.rec2020:
            {
                enum float alpha = 1.09929682680944f;
                enum float beta45 = 0.081242858298631f;
                const float av = fabs(v);
                const float lin = av < beta45
                    ? (av / 4.5f)
                    : pow((av + (alpha - 1.0f)) / alpha, 1.0f / 0.45f);
                return v < 0 ? -lin : lin;
            }
        case TransferKind.parametric:
            {
                const float cv = clamp(v, 0.0f, 1.0f);
                if (cv >= pD)
                {
                    const float base = pA * cv + pB;
                    return clamp((base > 0 ? pow(base, pG) : 0.0f) + pE, 0.0f, 1.0f);
                }
                return clamp(pC * cv + pF, 0.0f, 1.0f);
            }
        case TransferKind.lut1D:
            {
                const float f = clamp(v, 0.0f, 1.0f) * 255.0f;
                const int i0 = cast(int) floor(f);
                const int i1 = min(255, i0 + 1);
                const float t = f - i0;
                return lut[i0] * (1.0f - t) + lut[i1] * t;
            }
        }
    }

    /// Encode linear light `v` into non-linear signal value (OETF / inverse EOTF).
    float fromLinear(float v) const @safe @nogc pure nothrow
    {
        final switch (kind)
        {
        case TransferKind.srgb:
            {
                const float av = fabs(v);
                const float enc = av <= 0.0031308f ? (av * 12.92f) : (1.055f * pow(av, 1.0f / 2.4f) - 0.055f);
                return v < 0 ? -enc : enc;
            }
        case TransferKind.linear:
            return v;
        case TransferKind.gamma:
            {
                const float av = fabs(v);
                const float enc = av <= 0.0f ? 0.0f : pow(av, 1.0f / gamma);
                return v < 0 ? -enc : enc;
            }
        case TransferKind.rec2020:
            {
                enum float alpha = 1.09929682680944f;
                enum float beta = 0.018053968510807f;
                const float av = fabs(v);
                const float enc = av < beta
                    ? (4.5f * av)
                    : (alpha * pow(av, 0.45f) - (alpha - 1.0f));
                return v < 0 ? -enc : enc;
            }
        case TransferKind.parametric:
        case TransferKind.lut1D:
            {
                const float cv = clamp(v, 0.0f, 1.0f);
                if (cv <= 0.0f) return 0.0f;
                if (cv >= 1.0f) return 1.0f;
                // Monotonic binary search inverse (exact for both ICC `para` and `lut1D`).
                float lo = 0.0f, hi = 1.0f;
                foreach (_; 0 .. 18)
                {
                    const float mid = (lo + hi) * 0.5f;
                    if (toLinear(mid) < cv)
                        lo = mid;
                    else
                        hi = mid;
                }
                return (lo + hi) * 0.5f;
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Standard RGB Color Profiles
// ---------------------------------------------------------------------------

private ulong fnv1aByte(ulong h, ubyte b) @safe @nogc pure nothrow
{
    h ^= b;
    return h * 1099511628211UL;
}

private ulong fnv1aU64(ulong h, ulong v) @safe @nogc pure nothrow
{
    foreach (shift; 0 .. 8)
        h = fnv1aByte(h, cast(ubyte)((v >> (shift * 8)) & 0xFFUL));
    return h;
}

private ulong fnv1aFloat(ulong h, float f) @safe @nogc pure nothrow
{
    const long q = isFinite(f) ? cast(long)(cast(double) f * 1_000_000.0 + (f >= 0 ? 0.5 : -0.5)) : 0x7FFF_FFFFL;
    return fnv1aU64(h, cast(ulong) q);
}

private ulong hashTransferCurve(const ref TransferCurve tc, ulong h) @safe @nogc pure nothrow
{
    h = fnv1aByte(h, cast(ubyte) tc.kind);
    h = fnv1aFloat(h, tc.gamma);
    if (tc.kind == TransferKind.parametric)
    {
        h = fnv1aFloat(h, tc.pG);
        h = fnv1aFloat(h, tc.pA);
        h = fnv1aFloat(h, tc.pB);
        h = fnv1aFloat(h, tc.pC);
        h = fnv1aFloat(h, tc.pD);
        h = fnv1aFloat(h, tc.pE);
        h = fnv1aFloat(h, tc.pF);
    }
    else if (tc.kind == TransferKind.lut1D)
    {
        foreach (v; tc.lut)
            h = fnv1aFloat(h, v);
    }
    return h;
}

/// Matrix + TRC RGB color profile normalized to CIE XYZ (D65).
struct RgbColorProfile
{
    string name = "sRGB IEC61966-2.1";
    ColorSpace standardSpace = ColorSpace.srgb;
    bool isCustomIcc = false;
    Mat3 toXyzD65;
    Mat3 fromXyzD65;
    TransferCurve trcR;
    TransferCurve trcG;
    TransferCurve trcB;
    ulong profileHash = 0;

    void recomputeHash() @safe @nogc pure nothrow
    {
        ulong h = 14695981039346656037UL;
        h = fnv1aByte(h, cast(ubyte) standardSpace);
        h = fnv1aByte(h, isCustomIcc ? 1 : 0);
        foreach (v; toXyzD65.m)
            h = fnv1aFloat(h, v);
        h = hashTransferCurve(trcR, h);
        h = hashTransferCurve(trcG, h);
        h = hashTransferCurve(trcB, h);
        profileHash = h;
    }

    static RgbColorProfile srgb() @safe @nogc pure nothrow
    {
        RgbColorProfile p;
        p.name = "sRGB IEC61966-2.1";
        p.standardSpace = ColorSpace.srgb;
        p.isCustomIcc = false;
        p.toXyzD65 = rgbToXyzFromPrimaries(0.6400, 0.3300, 0.3000, 0.6000, 0.1500, 0.0600, 0.3127, 0.3290);
        p.toXyzD65.invert(p.fromXyzD65);
        p.trcR = p.trcG = p.trcB = TransferCurve.srgbCurve();
        p.recomputeHash();
        return p;
    }

    static RgbColorProfile forSpace(ColorSpace cs) @safe @nogc pure nothrow
    {
        final switch (cs)
        {
        case ColorSpace.inherit:
        case ColorSpace.srgb:
            return srgb();
        case ColorSpace.linearSrgb:
        case ColorSpace.scRgb:
            {
                auto p = srgb();
                p.name = cs == ColorSpace.scRgb ? "scRGB (Linear sRGB)" : "Linear sRGB";
                p.standardSpace = cs;
                p.trcR = p.trcG = p.trcB = TransferCurve.linearCurve();
                p.recomputeHash();
                return p;
            }
        case ColorSpace.displayP3:
            {
                RgbColorProfile p;
                p.name = "Display P3";
                p.standardSpace = ColorSpace.displayP3;
                p.toXyzD65 = rgbToXyzFromPrimaries(0.6800, 0.3200, 0.2650, 0.6900, 0.1500, 0.0600, 0.3127, 0.3290);
                p.toXyzD65.invert(p.fromXyzD65);
                p.trcR = p.trcG = p.trcB = TransferCurve.srgbCurve();
                p.recomputeHash();
                return p;
            }
        case ColorSpace.adobeRgb:
            {
                RgbColorProfile p;
                p.name = "Adobe RGB (1998)";
                p.standardSpace = ColorSpace.adobeRgb;
                p.toXyzD65 = rgbToXyzFromPrimaries(0.6400, 0.3300, 0.2100, 0.7100, 0.1500, 0.0600, 0.3127, 0.3290);
                p.toXyzD65.invert(p.fromXyzD65);
                p.trcR = p.trcG = p.trcB = TransferCurve.gammaCurve(563.0f / 256.0f);
                p.recomputeHash();
                return p;
            }
        case ColorSpace.rec2020:
            {
                RgbColorProfile p;
                p.name = "Rec. 2020";
                p.standardSpace = ColorSpace.rec2020;
                p.toXyzD65 = rgbToXyzFromPrimaries(0.7080, 0.2920, 0.1700, 0.7970, 0.1310, 0.0460, 0.3127, 0.3290);
                p.toXyzD65.invert(p.fromXyzD65);
                p.trcR = p.trcG = p.trcB = TransferCurve.rec2020Curve();
                p.recomputeHash();
                return p;
            }
        }
    }

    Vec3 decodeToLinear(float r, float g, float b) const @safe @nogc pure nothrow
    {
        return Vec3(trcR.toLinear(r), trcG.toLinear(g), trcB.toLinear(b));
    }

    Vec3 encodeFromLinear(Vec3 lin) const @safe @nogc pure nothrow
    {
        return Vec3(trcR.fromLinear(lin.x), trcG.fromLinear(lin.y), trcB.fromLinear(lin.z));
    }

    Vec3 toXyz(float r, float g, float b) const @safe @nogc pure nothrow
    {
        return toXyzD65 * decodeToLinear(r, g, b);
    }

    static bool isInGamut(Vec3 linRgb, float tol = 1e-4f) @safe @nogc pure nothrow
    {
        return linRgb.x >= -tol && linRgb.x <= 1.0f + tol
            && linRgb.y >= -tol && linRgb.y <= 1.0f + tol
            && linRgb.z >= -tol && linRgb.z <= 1.0f + tol;
    }
}

/// True when all 3 primary corners of `src` fit inside `dst` (e.g. sRGB inside Display P3).
bool sourceFitsInDestination(const ref RgbColorProfile src, const ref RgbColorProfile dst,
    float tol = 1e-3f) @safe @nogc pure nothrow
{
    static immutable Vec3[3] primaries = [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)];
    foreach (p; primaries)
    {
        const Vec3 dstLin = dst.fromXyzD65 * (src.toXyzD65 * p);
        if (!RgbColorProfile.isInGamut(dstLin, tol))
            return false;
    }
    return true;
}

// ---------------------------------------------------------------------------
// Oklab / OKLCH (Björn Ottosson exact matrices via CIE XYZ D65)
// ---------------------------------------------------------------------------

struct Oklab
{
    float L = 0, a = 0, b = 0;
}

struct Oklch
{
    float L = 0, C = 0, hRad = 0;
}

private float signedCbrt(float v) @safe @nogc pure nothrow
{
    return v < 0.0f ? -cbrt(-v) : cbrt(v);
}

private immutable Mat3 okM1 = Mat3([
    0.8189330101f,  0.3618667424f, -0.1288597137f,
    0.0329845436f,  0.9293118715f,  0.0361456387f,
    0.0482003018f,  0.2643662691f,  0.6338517070f,
]);

private immutable Mat3 okM2 = Mat3([
    0.2104542553f,  0.7936177850f, -0.0040720468f,
    1.9779984951f, -2.4285922050f,  0.4505937099f,
    0.0259040371f,  0.7827717662f, -0.8086757660f,
]);

private Mat3 okM1Inv() @safe @nogc pure nothrow
{
    Mat3 inv;
    okM1.invert(inv);
    return inv;
}

private Mat3 okM2Inv() @safe @nogc pure nothrow
{
    Mat3 inv;
    okM2.invert(inv);
    return inv;
}

Oklab xyzD65ToOklab(Vec3 xyz) @safe @nogc pure nothrow
{
    const Vec3 lms = okM1 * xyz;
    const Vec3 lmsP = Vec3(signedCbrt(lms.x), signedCbrt(lms.y), signedCbrt(lms.z));
    const Vec3 lab = okM2 * lmsP;
    return Oklab(lab.x, lab.y, lab.z);
}

Vec3 oklabToXyzD65(Oklab lab) @safe @nogc pure nothrow
{
    const Vec3 lmsP = okM2Inv() * Vec3(lab.L, lab.a, lab.b);
    const Vec3 lms = Vec3(lmsP.x * lmsP.x * lmsP.x, lmsP.y * lmsP.y * lmsP.y, lmsP.z * lmsP.z * lmsP.z);
    return okM1Inv() * lms;
}

Oklch oklabToOklch(Oklab lab) @safe @nogc pure nothrow
{
    const float C = sqrt(lab.a * lab.a + lab.b * lab.b);
    const float h = C < 1e-6f ? 0.0f : atan2(lab.b, lab.a);
    return Oklch(lab.L, C, h);
}

Oklab oklchToOklab(Oklch lch) @safe @nogc pure nothrow
{
    return Oklab(lch.L, lch.C * cos(lch.hRad), lch.C * sin(lch.hRad));
}

float deltaEOK(Oklab x, Oklab y) @safe @nogc pure nothrow
{
    const float dl = x.L - y.L;
    const float da = x.a - y.a;
    const float db = x.b - y.b;
    return sqrt(dl * dl + da * da + db * db);
}

// ---------------------------------------------------------------------------
// Wide-gamut ColorF
// ---------------------------------------------------------------------------

struct ColorF
{
    float r = 0, g = 0, b = 0, a = 1;
    ColorSpace space = ColorSpace.srgb;

    static ColorF srgb(float r, float g, float b, float a = 1.0f) @safe @nogc pure nothrow
    {
        return ColorF(r, g, b, a, ColorSpace.srgb);
    }

    static ColorF fromRgba8(ColorRgba c, ColorSpace cs = ColorSpace.srgb) @safe @nogc pure nothrow
    {
        return ColorF(c.r / 255.0f, c.g / 255.0f, c.b / 255.0f, c.a / 255.0f,
            cs == ColorSpace.inherit ? ColorSpace.srgb : cs);
    }

    static ColorF displayP3(float r, float g, float b, float a = 1.0f) @safe @nogc pure nothrow
    {
        return ColorF(r, g, b, a, ColorSpace.displayP3);
    }

    static ColorF adobeRgb(float r, float g, float b, float a = 1.0f) @safe @nogc pure nothrow
    {
        return ColorF(r, g, b, a, ColorSpace.adobeRgb);
    }

    static ColorF rec2020(float r, float g, float b, float a = 1.0f) @safe @nogc pure nothrow
    {
        return ColorF(r, g, b, a, ColorSpace.rec2020);
    }

    static ColorF scRgb(float r, float g, float b, float a = 1.0f) @safe @nogc pure nothrow
    {
        return ColorF(r, g, b, a, ColorSpace.scRgb);
    }

    static ColorF oklch(float L, float C, float hDeg, float a = 1.0f,
        ColorSpace target = ColorSpace.displayP3) @safe @nogc pure nothrow
    {
        const auto dst = RgbColorProfile.forSpace(target);
        const Vec3 xyz = oklabToXyzD65(oklchToOklab(Oklch(L, max(0.0f, C), hDeg * cast(float)(PI / 180.0))));
        const Vec3 enc = dst.encodeFromLinear(dst.fromXyzD65 * xyz);
        return ColorF(enc.x, enc.y, enc.z, a, target == ColorSpace.inherit ? ColorSpace.displayP3 : target);
    }

    ColorRgba toRgba8Clamped() const @safe @nogc pure nothrow
    {
        return ColorRgba(
            cast(ubyte) clamp(r * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(g * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(b * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(a * 255.0f + 0.5f, 0.0f, 255.0f));
    }
}

// ---------------------------------------------------------------------------
// 5 Gamut-Mapping Algorithms
// ---------------------------------------------------------------------------

private Vec3 clamp01(Vec3 v) @safe @nogc pure nothrow
{
    return Vec3(clamp(v.x, 0.0f, 1.0f), clamp(v.y, 0.0f, 1.0f), clamp(v.z, 0.0f, 1.0f));
}

private float findGamutBoundaryChroma(const ref RgbColorProfile dst, float L, float hRad, float hiInit = 0.5f) @safe @nogc pure nothrow
{
    float lo = 0.0f;
    float hi = max(hiInit, 0.5f);
    // Ensure hi is outside gamut before bisecting.
    foreach (_; 0 .. 4)
    {
        const Vec3 lin = dst.fromXyzD65 * oklabToXyzD65(oklchToOklab(Oklch(L, hi, hRad)));
        if (!RgbColorProfile.isInGamut(lin, 0.0f))
            break;
        hi *= 1.5f;
    }
    foreach (_; 0 .. 22)
    {
        const float mid = (lo + hi) * 0.5f;
        const Vec3 lin = dst.fromXyzD65 * oklabToXyzD65(oklchToOklab(Oklch(L, mid, hRad)));
        if (RgbColorProfile.isInGamut(lin, 0.0f))
            lo = mid;
        else
            hi = mid;
    }
    return lo;
}

/// Map linear CIE XYZ (D65) into linear RGB of `dst` using the selected gamut mapping algorithm.
Vec3 mapLinearXyzToProfile(Vec3 xyzD65, const ref RgbColorProfile dst, GamutMapping algo,
    bool srcMayExceedDst, out bool wasOutOfGamut) @safe @nogc pure nothrow
{
    const Vec3 dstLin = dst.fromXyzD65 * xyzD65;
    const bool inGamut = RgbColorProfile.isInGamut(dstLin, 1e-4f);
    wasOutOfGamut = !inGamut;

    if (algo == GamutMapping.inherit)
        algo = GamutMapping.oklchCss4;

    if (inGamut && (algo != GamutMapping.perceptualSoft || !srcMayExceedDst))
        return clamp01(dstLin);

    if (algo == GamutMapping.clip)
        return clamp01(dstLin);

    const Oklab origLab = xyzD65ToOklab(xyzD65);
    if (origLab.L >= 1.0f - 1e-4f)
        return Vec3(1, 1, 1);
    if (origLab.L <= 1e-4f)
        return Vec3(0, 0, 0);

    const Oklch origLch = oklabToOklch(origLab);

    final switch (algo)
    {
    case GamutMapping.inherit:
    case GamutMapping.clip:
        return clamp01(dstLin);

    case GamutMapping.oklchCss4:
    case GamutMapping.relativeColorimetric:
        {
            const float jnd = (algo == GamutMapping.oklchCss4) ? 0.02f : 0.0f;
            float lo = 0.0f;
            float hi = origLch.C;
            bool loInGamut = true;
            Vec3 clippedLin = clamp01(dstLin);
            foreach (_; 0 .. 24)
            {
                if (hi - lo < 1e-4f)
                    break;
                const float midC = (lo + hi) * 0.5f;
                const Oklab candLab = oklchToOklab(Oklch(origLch.L, midC, origLch.hRad));
                const Vec3 candLin = dst.fromXyzD65 * oklabToXyzD65(candLab);
                if (loInGamut && RgbColorProfile.isInGamut(candLin, 1e-4f))
                {
                    lo = midC;
                }
                else
                {
                    clippedLin = clamp01(candLin);
                    if (jnd > 0.0f)
                    {
                        const Oklab clippedLab = xyzD65ToOklab(dst.toXyzD65 * clippedLin);
                        const float de = deltaEOK(candLab, clippedLab);
                        if (de < jnd)
                            return clippedLin;
                    }
                    loInGamut = false;
                    hi = midC;
                }
            }
            return clippedLin;
        }

    case GamutMapping.perceptualSoft:
        {
            const float cMax = findGamutBoundaryChroma(dst, origLch.L, origLch.hRad, origLch.C);
            if (cMax <= 1e-5f)
                return clamp01(dst.fromXyzD65 * oklabToXyzD65(Oklab(origLch.L, 0, 0)));
            const float cKnee = 0.80f * cMax;
            if (origLch.C <= cKnee)
                return clamp01(dstLin);
            const float head = max(1e-5f, cMax - cKnee);
            const float cOut = cKnee + head * cast(float) tanh(cast(double)(origLch.C - cKnee) / head);
            return clamp01(dst.fromXyzD65 * oklabToXyzD65(oklchToOklab(Oklch(origLch.L, min(cOut, cMax), origLch.hRad))));
        }

    case GamutMapping.saturation:
        {
            const float cMax0 = findGamutBoundaryChroma(dst, origLch.L, origLch.hRad, origLch.C);
            const float excess = max(0.0f, origLch.C - cMax0);
            const float pull = min(0.35f, excess * 0.6f);
            const float adjL = clamp(origLch.L + (0.55f - origLch.L) * pull, 0.0f, 1.0f);
            const float cMaxAdj = findGamutBoundaryChroma(dst, adjL, origLch.hRad, origLch.C);
            const float cOut = min(origLch.C, cMaxAdj);
            return clamp01(dst.fromXyzD65 * oklabToXyzD65(oklchToOklab(Oklch(adjL, cOut, origLch.hRad))));
        }
    }
}

// ---------------------------------------------------------------------------
// OS-aware ColorPipeline
// ---------------------------------------------------------------------------

struct ColorPipeline
{
    ColorManagementPolicy policy;
    RgbColorProfile effectiveTarget = RgbColorProfile.srgb();
    bool isPassthrough = false;
    bool osManagesSdrToPanel = false;

    static ColorPipeline resolve(ColorManagementPolicy policy,
        const ref RgbColorProfile monitorProfile,
        bool osManagesSdrToPanel,
        bool surfaceSupportsWideGamut = false) @safe @nogc pure nothrow
    {
        ColorPipeline cp;
        cp.policy = policy;
        cp.osManagesSdrToPanel = osManagesSdrToPanel;

        final switch (policy.mode)
        {
        case ColorManagementMode.unmanaged:
            cp.isPassthrough = true;
            cp.effectiveTarget = RgbColorProfile.srgb();
            break;
        case ColorManagementMode.autoManaged:
            // Critical anti-double-transform rule: when Windows ACM/HDR manages SDR->panel on an
            // 8-bit SDR swapchain, targeting sRGB lets the OS perform the single panel transform.
            if (osManagesSdrToPanel && !surfaceSupportsWideGamut)
                cp.effectiveTarget = RgbColorProfile.srgb();
            else if (monitorProfile.isCustomIcc)
                cp.effectiveTarget = monitorProfile;
            else
                cp.effectiveTarget = RgbColorProfile.srgb();
            break;
        case ColorManagementMode.forceMonitorIcc:
            cp.effectiveTarget = monitorProfile;
            break;
        case ColorManagementMode.forceTargetSpace:
            cp.effectiveTarget = RgbColorProfile.forSpace(policy.targetSpaceOverride);
            break;
        }
        return cp;
    }

    ColorSpace resolveSourceSpace(ColorSpace overrideSpace) const @safe @nogc pure nothrow
    {
        if (overrideSpace != ColorSpace.inherit)
            return overrideSpace;
        return policy.appSourceSpace == ColorSpace.inherit ? ColorSpace.srgb : policy.appSourceSpace;
    }

    GamutMapping resolveGamutMapping(GamutMapping overrideGm) const @safe @nogc pure nothrow
    {
        if (overrideGm != GamutMapping.inherit)
            return overrideGm;
        return policy.gamutMapping == GamutMapping.inherit ? GamutMapping.oklchCss4 : policy.gamutMapping;
    }

    bool isIdentity(ColorSpace srcSpace = ColorSpace.inherit,
        GamutMapping gm = GamutMapping.inherit) const @safe @nogc pure nothrow
    {
        if (isPassthrough)
            return true;
        if (policy.softProofOutOfGamutWarning)
            return false;
        const effSrc = resolveSourceSpace(srcSpace);
        if (effectiveTarget.isCustomIcc)
            return false;
        return effSrc == effectiveTarget.standardSpace;
    }

    /// Map an 8-bit color tagged with `srcSpace` through this pipeline.
    ColorRgba mapRgba8(ColorRgba c, ColorSpace srcSpace = ColorSpace.inherit,
        GamutMapping gmOverride = GamutMapping.inherit) const @safe @nogc pure nothrow
    {
        if (isIdentity(srcSpace, gmOverride))
            return c;
        const effSrc = resolveSourceSpace(srcSpace);
        return mapToRgba8(ColorF.fromRgba8(c, effSrc), gmOverride);
    }

    /// Map a wide-gamut `ColorF` through this pipeline to destination 8-bit RGBA.
    ColorRgba mapToRgba8(ColorF src, GamutMapping gmOverride = GamutMapping.inherit) const @safe @nogc pure nothrow
    {
        if (isPassthrough)
            return src.toRgba8Clamped();
        const effSrcSpace = src.space == ColorSpace.inherit ? resolveSourceSpace(ColorSpace.inherit) : src.space;
        const effGm = resolveGamutMapping(gmOverride);
        const srcProf = RgbColorProfile.forSpace(effSrcSpace);

        // Fast exact identity when same standard profile & no soft-proof warning.
        if (!policy.softProofOutOfGamutWarning && !effectiveTarget.isCustomIcc
            && effSrcSpace == effectiveTarget.standardSpace)
            return src.toRgba8Clamped();

        const Vec3 xyz = srcProf.toXyz(src.r, src.g, src.b);
        const bool srcMayExceed = !sourceFitsInDestination(srcProf, effectiveTarget);
        bool oog = false;
        const Vec3 mappedLin = mapLinearXyzToProfile(xyz, effectiveTarget, effGm, srcMayExceed, oog);
        const Vec3 enc = effectiveTarget.encodeFromLinear(mappedLin);

        float rr = clamp(enc.x, 0.0f, 1.0f);
        float gg = clamp(enc.y, 0.0f, 1.0f);
        float bb = clamp(enc.z, 0.0f, 1.0f);

        if (policy.softProofOutOfGamutWarning && oog)
        {
            // Vivid diagnostic magenta overlay (55%) so out-of-gamut regions are unmistakable.
            rr = rr * 0.45f + 1.0f * 0.55f;
            gg = gg * 0.45f + 0.0f * 0.55f;
            bb = bb * 0.45f + 0.86f * 0.55f;
        }
        return ColorRgba(
            cast(ubyte) clamp(rr * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(gg * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(bb * 255.0f + 0.5f, 0.0f, 255.0f),
            cast(ubyte) clamp(src.a * 255.0f + 0.5f, 0.0f, 255.0f));
    }

    /// Convert a wide-gamut `ColorF` to unclamped linear scRGB (for GPU FP16 swapchains).
    Vec3 mapToLinearScRgb(ColorF src) const @safe @nogc pure nothrow
    {
        const effSrcSpace = src.space == ColorSpace.inherit ? resolveSourceSpace(ColorSpace.inherit) : src.space;
        const srcProf = RgbColorProfile.forSpace(effSrcSpace);
        const sc = RgbColorProfile.forSpace(ColorSpace.scRgb);
        return sc.fromXyzD65 * srcProf.toXyz(src.r, src.g, src.b);
    }
}

// ---------------------------------------------------------------------------
// Cached 17x17x17 Tetrahedral 3D LUT + Image Transform Cache
// ---------------------------------------------------------------------------

struct ColorLutKey
{
    ColorSpace srcSpace;
    ulong targetHash;
    GamutMapping gamutMapping;
    bool softProofWarning;

    ulong toHash() const @safe @nogc pure nothrow
    {
        ulong h = 14695981039346656037UL;
        h = fnv1aByte(h, cast(ubyte) srcSpace);
        h = fnv1aByte(h, cast(ubyte) gamutMapping);
        h = fnv1aByte(h, softProofWarning ? 1 : 0);
        h = fnv1aU64(h, targetHash);
        return h;
    }
}

/// 17×17×17 RGB8 3D LUT using exact 6-tetrahedron interpolation for neutral-preserving accuracy.
struct ColorLut3D
{
    enum int N = 17;
    ColorLutKey key;
    bool valid;
    ubyte[N * N * N * 3] table;

    void build(const ref ColorPipeline pipe, ColorSpace srcSpace, GamutMapping gm) @safe @nogc pure nothrow
    {
        const effSrc = pipe.resolveSourceSpace(srcSpace);
        const effGm = pipe.resolveGamutMapping(gm);
        key = ColorLutKey(effSrc, pipe.effectiveTarget.profileHash, effGm, pipe.policy.softProofOutOfGamutWarning);

        size_t idx = 0;
        foreach (bi; 0 .. N)
        {
            const float bf = cast(float) bi / (N - 1);
            foreach (gi; 0 .. N)
            {
                const float gf = cast(float) gi / (N - 1);
                foreach (ri; 0 .. N)
                {
                    const float rf = cast(float) ri / (N - 1);
                    const ColorRgba outC = pipe.mapToRgba8(ColorF(rf, gf, bf, 1.0f, effSrc), effGm);
                    table[idx + 0] = outC.r;
                    table[idx + 1] = outC.g;
                    table[idx + 2] = outC.b;
                    idx += 3;
                }
            }
        }
        valid = true;
    }

    private Vec3 fetch(int ri, int gi, int bi) const @safe @nogc pure nothrow
    {
        const size_t idx = ((cast(size_t) bi * N + gi) * N + ri) * 3;
        return Vec3(table[idx], table[idx + 1], table[idx + 2]);
    }

    /// Exact 6-tetrahedron interpolation (Sakamoto / ICC tetrahedral rule).
    void sample(ubyte r, ubyte g, ubyte b, out ubyte outR, out ubyte outG, out ubyte outB) const @safe @nogc pure nothrow
    {
        const float fr = r * (cast(float)(N - 1) / 255.0f);
        const float fg = g * (cast(float)(N - 1) / 255.0f);
        const float fb = b * (cast(float)(N - 1) / 255.0f);

        const int r0 = min(N - 2, cast(int) fr);
        const int g0 = min(N - 2, cast(int) fg);
        const int b0 = min(N - 2, cast(int) fb);
        const float dr = fr - r0;
        const float dg = fg - g0;
        const float db = fb - b0;

        const Vec3 c000 = fetch(r0, g0, b0);
        const Vec3 c111 = fetch(r0 + 1, g0 + 1, b0 + 1);
        Vec3 res;

        if (dr >= dg)
        {
            if (dg >= db)
            {
                const Vec3 c100 = fetch(r0 + 1, g0, b0);
                const Vec3 c110 = fetch(r0 + 1, g0 + 1, b0);
                res = c000 * (1.0f - dr) + c100 * (dr - dg) + c110 * (dg - db) + c111 * db;
            }
            else if (dr >= db)
            {
                const Vec3 c100 = fetch(r0 + 1, g0, b0);
                const Vec3 c101 = fetch(r0 + 1, g0, b0 + 1);
                res = c000 * (1.0f - dr) + c100 * (dr - db) + c101 * (db - dg) + c111 * dg;
            }
            else
            {
                const Vec3 c001 = fetch(r0, g0, b0 + 1);
                const Vec3 c101 = fetch(r0 + 1, g0, b0 + 1);
                res = c000 * (1.0f - db) + c001 * (db - dr) + c101 * (dr - dg) + c111 * dg;
            }
        }
        else
        {
            if (dr >= db)
            {
                const Vec3 c010 = fetch(r0, g0 + 1, b0);
                const Vec3 c110 = fetch(r0 + 1, g0 + 1, b0);
                res = c000 * (1.0f - dg) + c010 * (dg - dr) + c110 * (dr - db) + c111 * db;
            }
            else if (dg >= db)
            {
                const Vec3 c010 = fetch(r0, g0 + 1, b0);
                const Vec3 c011 = fetch(r0, g0 + 1, b0 + 1);
                res = c000 * (1.0f - dg) + c010 * (dg - db) + c011 * (db - dr) + c111 * dr;
            }
            else
            {
                const Vec3 c001 = fetch(r0, g0, b0 + 1);
                const Vec3 c011 = fetch(r0, g0 + 1, b0 + 1);
                res = c000 * (1.0f - db) + c001 * (db - dg) + c011 * (dg - dr) + c111 * dr;
            }
        }

        outR = cast(ubyte) clamp(res.x + 0.5f, 0.0f, 255.0f);
        outG = cast(ubyte) clamp(res.y + 0.5f, 0.0f, 255.0f);
        outB = cast(ubyte) clamp(res.z + 0.5f, 0.0f, 255.0f);
    }
}

/// Bounded ring cache for transformed RGBA8 images & 3D LUTs (zero per-frame cost for static images).
struct ColorManagedImageCache
{
    private struct ImgEntry
    {
        size_t ptrKey;
        size_t lenKey;
        uint w, h;
        ulong lutHash;
        ubyte[] pixels;
    }

    private ColorLut3D[8] luts;
    private size_t lutCursor;
    private ImgEntry[32] entries;
    private size_t entryCursor;

    void clear() @trusted nothrow
    {
        foreach (ref l; luts) l.valid = false;
        foreach (ref e; entries) e = ImgEntry.init;
        lutCursor = 0;
        entryCursor = 0;
    }

    private size_t getOrBuildLutIndex(const ref ColorPipeline pipe, ColorSpace srcSpace, GamutMapping gm) @safe nothrow
    {
        const effSrc = pipe.resolveSourceSpace(srcSpace);
        const effGm = pipe.resolveGamutMapping(gm);
        const want = ColorLutKey(effSrc, pipe.effectiveTarget.profileHash, effGm, pipe.policy.softProofOutOfGamutWarning);
        foreach (i, ref l; luts)
            if (l.valid && l.key == want)
                return i;
        const size_t idx = lutCursor % luts.length;
        lutCursor++;
        luts[idx].build(pipe, effSrc, effGm);
        return idx;
    }

    /// Transform an RGBA8 image through `pipe`, returning `srcPixels` unchanged if identity.
    const(ubyte)[] transformRgba8(const(ubyte)[] srcPixels, uint w, uint h,
        const ref ColorPipeline pipe, ColorSpace srcSpace, GamutMapping gm) @trusted nothrow
    {
        if (!srcPixels.length || w == 0 || h == 0 || pipe.isIdentity(srcSpace, gm))
            return srcPixels;

        const size_t lutIdx = getOrBuildLutIndex(pipe, srcSpace, gm);
        const ref lut = luts[lutIdx];
        const ulong lutHash = lut.key.toHash();
        const size_t pk = cast(size_t) srcPixels.ptr;
        const size_t lk = srcPixels.length;
        foreach (ref e; entries)
        {
            if (e.ptrKey == pk && e.lenKey == lk && e.w == w && e.h == h && e.lutHash == lutHash && e.pixels.length == lk)
                return e.pixels;
        }

        try
        {
            ref slot = entries[entryCursor % entries.length];
            entryCursor++;
            if (slot.pixels.length != lk)
                slot.pixels.length = lk;
            const size_t count = lk / 4;
            foreach (i; 0 .. count)
            {
                const size_t o = i * 4;
                ubyte or_, og, ob;
                lut.sample(srcPixels[o], srcPixels[o + 1], srcPixels[o + 2], or_, og, ob);
                slot.pixels[o + 0] = or_;
                slot.pixels[o + 1] = og;
                slot.pixels[o + 2] = ob;
                slot.pixels[o + 3] = srcPixels[o + 3];
            }
            slot.ptrKey = pk;
            slot.lenKey = lk;
            slot.w = w;
            slot.h = h;
            slot.lutHash = lutHash;
            return slot.pixels;
        }
        catch (Throwable)
        {
            return srcPixels;
        }
    }
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

unittest
{
    // 1. Round-trip accuracy across sRGB, Display P3, Adobe RGB, Rec.2020, and Oklab.
    foreach (cs; [ColorSpace.srgb, ColorSpace.linearSrgb, ColorSpace.displayP3,
                  ColorSpace.adobeRgb, ColorSpace.rec2020, ColorSpace.scRgb])
    {
        const p = RgbColorProfile.forSpace(cs);
        const Vec3 sample = Vec3(0.73f, 0.41f, 0.29f);
        const Vec3 xyz = p.toXyz(sample.x, sample.y, sample.z);
        const Vec3 back = p.encodeFromLinear(p.fromXyzD65 * xyz);
        assert(fabs(back.x - sample.x) < 1e-4f);
        assert(fabs(back.y - sample.y) < 1e-4f);
        assert(fabs(back.z - sample.z) < 1e-4f);

        const Oklab lab = xyzD65ToOklab(xyz);
        const Vec3 xyzBack = oklabToXyzD65(lab);
        assert(fabs(xyzBack.x - xyz.x) < 1e-4f);
        assert(fabs(xyzBack.y - xyz.y) < 1e-4f);
        assert(fabs(xyzBack.z - xyz.z) < 1e-4f);
    }

    // 2. sRGB pure red mapped into Display P3 is attenuated (not stretched neon!).
    ColorManagementPolicy pToP3;
    pToP3.mode = ColorManagementMode.forceTargetSpace;
    pToP3.appSourceSpace = ColorSpace.srgb;
    pToP3.targetSpaceOverride = ColorSpace.displayP3;
    const p3Prof = RgbColorProfile.forSpace(ColorSpace.displayP3);
    const pipeSrgbToP3 = ColorPipeline.resolve(pToP3, p3Prof, false);
    const ColorRgba srgbRedInP3 = pipeSrgbToP3.mapToRgba8(ColorF.srgb(1, 0, 0));
    assert(srgbRedInP3.r < 240 && srgbRedInP3.g > 40,
        "Pure sRGB red in Display P3 must attenuate R and lift G to stay true sRGB");

    // 3. Display P3 pure red -> sRGB: out-of-gamut detection + OKLCH hue preservation vs clip.
    const srgbProf = RgbColorProfile.srgb();
    const Vec3 p3RedXyz = p3Prof.toXyz(1, 0, 0);
    bool oogOk = false, oogClip = false;
    const Vec3 mappedOk = mapLinearXyzToProfile(p3RedXyz, srgbProf, GamutMapping.oklchCss4, true, oogOk);
    const Vec3 mappedClip = mapLinearXyzToProfile(p3RedXyz, srgbProf, GamutMapping.clip, true, oogClip);
    assert(oogOk && oogClip);
    const Oklch origH = oklabToOklch(xyzD65ToOklab(p3RedXyz));
    const Oklch okH = oklabToOklch(xyzD65ToOklab(srgbProf.toXyzD65 * mappedOk));
    const Oklch clH = oklabToOklch(xyzD65ToOklab(srgbProf.toXyzD65 * mappedClip));
    assert(fabs(okH.hRad - origH.hRad) <= fabs(clH.hRad - origH.hRad) + 1e-3f);

    // 4. perceptualSoft keeps two distinct out-of-gamut P3 reds strictly distinct.
    bool oog1 = false, oog2 = false;
    const Vec3 ps1 = mapLinearXyzToProfile(p3Prof.toXyz(1.0f, 0.0f, 0.0f), srgbProf, GamutMapping.perceptualSoft, true, oog1);
    const Vec3 ps2 = mapLinearXyzToProfile(p3Prof.toXyz(0.92f, 0.05f, 0.05f), srgbProf, GamutMapping.perceptualSoft, true, oog2);
    assert(oog1 && oog2);
    assert(fabs(ps1.x - ps2.x) + fabs(ps1.y - ps2.y) + fabs(ps1.z - ps2.z) > 0.01f);

    // 5. Anti-double-transform: autoManaged + Windows ACM/HDR keeps sRGB target even on P3 monitor.
    RgbColorProfile customP3 = p3Prof;
    customP3.isCustomIcc = true;
    ColorManagementPolicy autoPol;
    autoPol.mode = ColorManagementMode.autoManaged;
    const auto managedPipe = ColorPipeline.resolve(autoPol, customP3, true, false);
    assert(!managedPipe.effectiveTarget.isCustomIcc && managedPipe.effectiveTarget.standardSpace == ColorSpace.srgb);
    assert(managedPipe.isIdentity(ColorSpace.srgb));

    // When OS does NOT manage SDR->panel, autoManaged maps to the custom monitor ICC.
    const auto directPipe = ColorPipeline.resolve(autoPol, customP3, false, false);
    assert(directPipe.effectiveTarget.isCustomIcc);

    // 6. Tetrahedral 3D LUT keeps neutral grays neutral and matches direct transform within <= 2 LSB.
    ColorLut3D lut;
    lut.build(pipeSrgbToP3, ColorSpace.srgb, GamutMapping.oklchCss4);
    foreach (v; [0, 32, 64, 128, 192, 224, 255])
    {
        ubyte or_, og, ob;
        lut.sample(cast(ubyte) v, cast(ubyte) v, cast(ubyte) v, or_, og, ob);
        const int spread = max(max(cast(int) or_, cast(int) og), cast(int) ob)
                         - min(min(cast(int) or_, cast(int) og), cast(int) ob);
        assert(spread <= 1, "Neutral gray ramp must stay neutral through 3D LUT");
    }
    ubyte lr, lg, lb;
    lut.sample(200, 60, 40, lr, lg, lb);
    const ColorRgba exact = pipeSrgbToP3.mapToRgba8(ColorF.fromRgba8(ColorRgba(200, 60, 40, 255), ColorSpace.srgb));
    assert(fabs(cast(float) lr - exact.r) <= 2.0f);
    assert(fabs(cast(float) lg - exact.g) <= 2.0f);
    assert(fabs(cast(float) lb - exact.b) <= 2.0f);
}
