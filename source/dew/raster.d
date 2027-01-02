/// High-speed gamma-correct 2D CPU rasterizer for `dew:raster` subpackage.
/// Uses CTFE 12-bit sRGB<->Linear LUTs (zero `sqrt` per pixel), active-edge
/// analytical polygon fill, adaptive Bezier flattening, scanline rounded rects,
/// and cached aspect-preserving / tiled image blitting.
module dew.raster;

import dew.cache;
import dew.render_policy : VectorSmoothingMode;
import dew.resample;
import std.algorithm : clamp, max, min;
import std.math : ceil, cos, exp, fabs, floor, sin, sqrt, PI;

/// Vector blend used by the current raster pass. Hosts set this from `RenderPolicy`.
private VectorSmoothingMode gRasterVectorSmoothing = VectorSmoothingMode.srgbAA;

/// Choose how later raster blends treat edge coverage. `osDefault` keeps sRGB AA.
void setRasterVectorSmoothing(VectorSmoothingMode mode) @safe @nogc nothrow
{
    gRasterVectorSmoothing = mode == VectorSmoothingMode.osDefault
        ? VectorSmoothingMode.srgbAA
        : mode;
}

VectorSmoothingMode rasterVectorSmoothing() @safe @nogc nothrow
{
    return gRasterVectorSmoothing;
}

/// Compile-time 8-bit sRGB -> 12-bit linear LUT (0..4095).
immutable ushort[256] srgbToLin12 = () {
    ushort[256] t;
    foreach (i; 0 .. 256)
    {
        const double s = i / 255.0;
        const double lin = s <= 0.04045 ? (s / 12.92) : ((s + 0.055) / 1.055) ^^ 2.4;
        const int v = cast(int)(lin * 4095.0 + 0.5);
        t[i] = cast(ushort)(v < 0 ? 0 : (v > 4095 ? 4095 : v));
    }
    return t;
}();

/// Compile-time 12-bit linear -> 8-bit sRGB LUT (0..255).
immutable ubyte[4096] lin12ToSrgb = () {
    ubyte[4096] t;
    foreach (i; 0 .. 4096)
    {
        const double lin = i / 4095.0;
        const double s = lin <= 0.0031308 ? (lin * 12.92) : (1.055 * (lin ^^ (1.0 / 2.4)) - 0.055);
        const int v = cast(int)(s * 255.0 + 0.5);
        t[i] = cast(ubyte)(v < 0 ? 0 : (v > 255 ? 255 : v));
    }
    return t;
}();

struct RasterClip
{
    int x0, y0, x1, y1;
    bool hasRoundedRect = false;
    float rx = 0, ry = 0, rw = 0, rh = 0, rRadius = 0;
}

/// Anti-aliased coverage factor `[0, 1]` for pixel center `(px, py)` against `clip`'s rounded rect (if any).
float clipAlphaAt(const ref RasterClip clip, float px, float py) @safe @nogc pure nothrow
{
    if (!clip.hasRoundedRect || clip.rRadius <= 0.5f)
        return 1.0f;
    const float d = roundedRectSdf(px, py, clip.rx, clip.ry, clip.rw, clip.rh, clip.rRadius);
    if (d <= -0.5f)
        return 1.0f;
    if (d >= 0.5f)
        return 0.0f;
    return 0.5f - d;
}

/// Unified pixel buffer view supporting RGBA8 (SoftwareBackend) and BGRA8 (Win32 DIB).
struct PixelSurface
{
    ubyte* ptr;
    uint width;
    uint height;
    uint strideBytes;
    bool isBgra;
    RasterClip clip;
    bool premultipliedAlpha = false;

    bool valid() const @safe @nogc pure nothrow
    {
        return ptr !is null && width > 0 && height > 0 && strideBytes >= width * 4;
    }

    void resetClip() @safe @nogc nothrow
    {
        clip = RasterClip(0, 0, cast(int) width, cast(int) height);
    }
}

pragma(inline, true)
private uint div255Fast(uint v) @safe @nogc pure nothrow
{
    return cast(uint)((cast(ulong) v * 0x80808081UL) >> 39);
}

/// Blend one unpremultiplied sRGB pixel `(r, g, b, a)` onto `dstPx` (RGBA or BGRA).
pragma(inline, true)
void blendPixelGamma(ubyte* dstPx, bool isBgra, ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (a == 0)
        return;
    if (gRasterVectorSmoothing == VectorSmoothingMode.crisp)
    {
        if (a < 128)
            return;
        a = 255;
    }
    if (a == 255)
    {
        if (isBgra)
        {
            dstPx[0] = b;
            dstPx[1] = g;
            dstPx[2] = r;
        }
        else
        {
            dstPx[0] = r;
            dstPx[1] = g;
            dstPx[2] = b;
        }
        dstPx[3] = 255;
        return;
    }

    const uint sa = a;
    const uint invA = 255u - sa;
    if (gRasterVectorSmoothing == VectorSmoothingMode.linearAA)
    {
        const uint lr = srgbToLin12[r];
        const uint lg = srgbToLin12[g];
        const uint lb = srgbToLin12[b];

        if (isBgra)
        {
            const uint db = srgbToLin12[dstPx[0]];
            const uint dg = srgbToLin12[dstPx[1]];
            const uint dr = srgbToLin12[dstPx[2]];
            dstPx[0] = lin12ToSrgb[div255Fast(lb * sa + db * invA + 127u)];
            dstPx[1] = lin12ToSrgb[div255Fast(lg * sa + dg * invA + 127u)];
            dstPx[2] = lin12ToSrgb[div255Fast(lr * sa + dr * invA + 127u)];
        }
        else
        {
            const uint dr = srgbToLin12[dstPx[0]];
            const uint dg = srgbToLin12[dstPx[1]];
            const uint db = srgbToLin12[dstPx[2]];
            dstPx[0] = lin12ToSrgb[div255Fast(lr * sa + dr * invA + 127u)];
            dstPx[1] = lin12ToSrgb[div255Fast(lg * sa + dg * invA + 127u)];
            dstPx[2] = lin12ToSrgb[div255Fast(lb * sa + db * invA + 127u)];
        }
        dstPx[3] = 255;
        return;
    }

    // srgbAA (default): perceptual sRGB byte blend matching D2D / Skia / ClearType defaults.
    if (isBgra)
    {
        dstPx[0] = cast(ubyte) div255Fast(cast(uint) b * sa + dstPx[0] * invA + 127u);
        dstPx[1] = cast(ubyte) div255Fast(cast(uint) g * sa + dstPx[1] * invA + 127u);
        dstPx[2] = cast(ubyte) div255Fast(cast(uint) r * sa + dstPx[2] * invA + 127u);
    }
    else
    {
        dstPx[0] = cast(ubyte) div255Fast(cast(uint) r * sa + dstPx[0] * invA + 127u);
        dstPx[1] = cast(ubyte) div255Fast(cast(uint) g * sa + dstPx[1] * invA + 127u);
        dstPx[2] = cast(ubyte) div255Fast(cast(uint) b * sa + dstPx[2] * invA + 127u);
    }
    dstPx[3] = 255;
}

/// Blend one unpremultiplied sRGB pixel `(r, g, b, a)` onto a premultiplied-alpha destination pixel
/// using Porter-Duff `src-over`.
pragma(inline, true)
void blendPixelPremul(ubyte* dstPx, bool isBgra, ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (a == 0)
        return;
    if (gRasterVectorSmoothing == VectorSmoothingMode.crisp)
    {
        if (a < 128)
            return;
        a = 255;
    }
    if (a == 255)
    {
        if (isBgra)
        {
            dstPx[0] = b;
            dstPx[1] = g;
            dstPx[2] = r;
        }
        else
        {
            dstPx[0] = r;
            dstPx[1] = g;
            dstPx[2] = b;
        }
        dstPx[3] = 255;
        return;
    }

    const uint sa = a;
    const uint invA = 255u - sa;
    const uint da = dstPx[3];
    const uint outA = sa + div255Fast(da * invA + 127u);

    const uint srcC0 = isBgra ? b : r;
    const uint srcC1 = g;
    const uint srcC2 = isBgra ? r : b;

    if (gRasterVectorSmoothing == VectorSmoothingMode.linearAA && da > 0)
    {
        // Proper linear-light premultiplied Porter-Duff over on sRGB-encoded premultiplied buffers:
        // unpremultiply dst -> linear -> blend -> sRGB -> re-premultiply by outA.
        const float daF = da / 255.0f;
        const float saF = sa / 255.0f;
        const float invSaF = 1.0f - saF;
        const float outAF = saF + daF * invSaF;
        if (outAF <= 1e-6f)
            return;

        ubyte blendChanPremulLinear(ubyte dstPm, ubyte srcStraight) @safe @nogc pure nothrow
        {
            const uint dstStraightByte = cast(ubyte) min(255u, cast(uint)(dstPm * 255.0f / da + 0.5f));
            const float linDst = srgbToLin12[dstStraightByte] / 4095.0f;
            const float linSrc = srgbToLin12[srcStraight] / 4095.0f;
            const float linOutStraight = (linSrc * saF + linDst * daF * invSaF) / outAF;
            const int lutIdx = cast(int) clamp(linOutStraight * 4095.0f + 0.5f, 0.0f, 4095.0f);
            const ubyte srgbStraight = lin12ToSrgb[lutIdx];
            const uint pm = cast(uint)(srgbStraight * outAF + 0.5f);
            return cast(ubyte) min(min(255u, cast(uint)(outAF * 255.0f + 0.5f)), pm);
        }

        dstPx[0] = blendChanPremulLinear(dstPx[0], cast(ubyte) srcC0);
        dstPx[1] = blendChanPremulLinear(dstPx[1], cast(ubyte) srcC1);
        dstPx[2] = blendChanPremulLinear(dstPx[2], cast(ubyte) srcC2);
        dstPx[3] = cast(ubyte) min(255u, cast(uint)(outAF * 255.0f + 0.5f));
        return;
    }

    const uint clampedA = min(255u, outA);
    const uint out0 = div255Fast(srcC0 * sa + 127u) + div255Fast(cast(uint) dstPx[0] * invA + 127u);
    const uint out1 = div255Fast(srcC1 * sa + 127u) + div255Fast(cast(uint) dstPx[1] * invA + 127u);
    const uint out2 = div255Fast(srcC2 * sa + 127u) + div255Fast(cast(uint) dstPx[2] * invA + 127u);
    dstPx[0] = cast(ubyte) min(clampedA, out0);
    dstPx[1] = cast(ubyte) min(clampedA, out1);
    dstPx[2] = cast(ubyte) min(clampedA, out2);
    dstPx[3] = cast(ubyte) clampedA;
}

pragma(inline, true)
void blendPixelSurface(ref PixelSurface surf, ubyte* dstPx, ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (surf.premultipliedAlpha)
        blendPixelPremul(dstPx, surf.isBgra, r, g, b, a);
    else
        blendPixelGamma(dstPx, surf.isBgra, r, g, b, a);
}

/// Fill `[x0 .. x1)` on row `y` with a solid RGBA color (clipped to `surf.clip`).
void fillSolidSpan(ref PixelSurface surf, int y, int x0, int x1, ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (!surf.valid || a == 0 || y < surf.clip.y0 || y >= surf.clip.y1)
        return;
    if (gRasterVectorSmoothing == VectorSmoothingMode.crisp)
    {
        if (a < 128)
            return;
        a = 255;
    }
    const int lx0 = max(x0, surf.clip.x0);
    const int lx1 = min(x1, surf.clip.x1);
    if (lx0 >= lx1)
        return;

    ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
    if (surf.clip.hasRoundedRect && surf.clip.rRadius > 0.5f)
    {
        const float py = y + 0.5f;
        foreach (x; lx0 .. lx1)
        {
            const float cov = clipAlphaAt(surf.clip, x + 0.5f, py);
            if (cov <= 0.0f)
                continue;
            const ubyte ea = cov >= 0.999f ? a : cast(ubyte)(a * cov + 0.5f);
            if (ea)
                blendPixelSurface(surf, row + cast(size_t) x * 4, r, g, b, ea);
        }
        return;
    }
    if (a == 255)
    {
        const ubyte c0 = surf.isBgra ? b : r;
        const ubyte c1 = g;
        const ubyte c2 = surf.isBgra ? r : b;
        const uint packed = cast(uint) c0
            | (cast(uint) c1 << 8)
            | (cast(uint) c2 << 16)
            | (0xFFu << 24);
        uint* p32 = cast(uint*) row;
        int x = lx0;
        if (((cast(size_t)(p32 + x) & 7) != 0) && x < lx1)
        {
            p32[x] = packed;
            x++;
        }
        const ulong packed2 = cast(ulong) packed | (cast(ulong) packed << 32);
        for (; x + 1 < lx1; x += 2)
            *cast(ulong*)(p32 + x) = packed2;
        if (x < lx1)
            p32[x] = packed;
        return;
    }

    ubyte* p = row + cast(size_t) lx0 * 4;
    const size_t count = cast(size_t)(lx1 - lx0);
    if (surf.premultipliedAlpha)
    {
        const uint sa = a;
        const uint invA = 255u - sa;
        const uint c0 = surf.isBgra ? b : r;
        const uint c1 = g;
        const uint c2 = surf.isBgra ? r : b;
        if (gRasterVectorSmoothing == VectorSmoothingMode.linearAA)
        {
            foreach (_; 0 .. count)
            {
                blendPixelPremul(p, surf.isBgra, r, g, b, a);
                p += 4;
            }
            return;
        }
        const uint p0 = div255Fast(c0 * sa + 127u);
        const uint p1 = div255Fast(c1 * sa + 127u);
        const uint p2 = div255Fast(c2 * sa + 127u);
        foreach (_; 0 .. count)
        {
            const uint outA = min(255u, sa + div255Fast(cast(uint) p[3] * invA + 127u));
            p[0] = cast(ubyte) min(outA, p0 + div255Fast(cast(uint) p[0] * invA + 127u));
            p[1] = cast(ubyte) min(outA, p1 + div255Fast(cast(uint) p[1] * invA + 127u));
            p[2] = cast(ubyte) min(outA, p2 + div255Fast(cast(uint) p[2] * invA + 127u));
            p[3] = cast(ubyte) outA;
            p += 4;
        }
        return;
    }

    const uint sa = a;
    const uint invA = 255u - sa;
    if (gRasterVectorSmoothing == VectorSmoothingMode.linearAA)
    {
        const uint sR = srgbToLin12[r] * sa + 127u;
        const uint sG = srgbToLin12[g] * sa + 127u;
        const uint sB = srgbToLin12[b] * sa + 127u;
        if (surf.isBgra)
        {
            foreach (_; 0 .. count)
            {
                p[0] = lin12ToSrgb[div255Fast(sB + srgbToLin12[p[0]] * invA)];
                p[1] = lin12ToSrgb[div255Fast(sG + srgbToLin12[p[1]] * invA)];
                p[2] = lin12ToSrgb[div255Fast(sR + srgbToLin12[p[2]] * invA)];
                p[3] = 255;
                p += 4;
            }
        }
        else
        {
            foreach (_; 0 .. count)
            {
                p[0] = lin12ToSrgb[div255Fast(sR + srgbToLin12[p[0]] * invA)];
                p[1] = lin12ToSrgb[div255Fast(sG + srgbToLin12[p[1]] * invA)];
                p[2] = lin12ToSrgb[div255Fast(sB + srgbToLin12[p[2]] * invA)];
                p[3] = 255;
                p += 4;
            }
        }
        return;
    }

    // srgbAA (default): perceptual byte blend matching blendPixelGamma.
    const uint sC0 = (surf.isBgra ? cast(uint) b : cast(uint) r) * sa + 127u;
    const uint sC1 = cast(uint) g * sa + 127u;
    const uint sC2 = (surf.isBgra ? cast(uint) r : cast(uint) b) * sa + 127u;
    foreach (_; 0 .. count)
    {
        p[0] = cast(ubyte) div255Fast(sC0 + p[0] * invA);
        p[1] = cast(ubyte) div255Fast(sC1 + p[1] * invA);
        p[2] = cast(ubyte) div255Fast(sC2 + p[2] * invA);
        p[3] = 255;
        p += 4;
    }
}

void clearSurface(ref PixelSurface surf, ubyte r, ubyte g, ubyte b, ubyte a = 255) @trusted @nogc nothrow
{
    if (!surf.valid)
        return;
    ubyte pr = r, pg = g, pb = b;
    if (surf.premultipliedAlpha && a < 255)
    {
        pr = cast(ubyte) div255Fast(cast(uint) r * a + 127u);
        pg = cast(ubyte) div255Fast(cast(uint) g * a + 127u);
        pb = cast(ubyte) div255Fast(cast(uint) b * a + 127u);
    }
    const ubyte c0 = surf.isBgra ? pb : pr;
    const ubyte c1 = pg;
    const ubyte c2 = surf.isBgra ? pr : pb;
    const uint packed = cast(uint) c0 | (cast(uint) c1 << 8) | (cast(uint) c2 << 16) | (cast(uint) a << 24);
    const ulong packed2 = cast(ulong) packed | (cast(ulong) packed << 32);
    foreach (y; 0 .. surf.height)
    {
        uint* p32 = cast(uint*)(surf.ptr + cast(size_t) y * surf.strideBytes);
        uint x = 0;
        if ((cast(size_t) p32 & 7) != 0 && surf.width)
        {
            p32[0] = packed;
            x = 1;
        }
        for (; x + 1 < surf.width; x += 2)
            *cast(ulong*)(p32 + x) = packed2;
        if (x < surf.width)
            p32[x] = packed;
    }
}

/// Fill an axis-aligned rectangle with a linear gradient `(r0..a0) -> (r1..a1)` at `angleDeg`.
void fillLinearGradientRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    ubyte r1, ubyte g1, ubyte b1, ubyte a1, float angleDeg = 90f) @trusted @nogc nothrow
{
    fillRoundedRectRaster(surf, fx, fy, fw, fh, 0f, r0, g0, b0, a0, true, r1, g1, b1, a1, angleDeg);
}

/// Fill a rounded rectangle with a linear gradient `(r0..a0) -> (r1..a1)` at `angleDeg`.
void fillLinearGradientRoundedRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh, float radius,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    ubyte r1, ubyte g1, ubyte b1, ubyte a1, float angleDeg = 90f) @trusted @nogc nothrow
{
    fillRoundedRectRaster(surf, fx, fy, fw, fh, radius, r0, g0, b0, a0, true, r1, g1, b1, a1, angleDeg);
}

/// Stroke a rounded rectangle with a linear gradient `(r0..a0) -> (r1..a1)` at `angleDeg`.
void strokeLinearGradientRoundedRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    float radius, float strokeW,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    ubyte r1, ubyte g1, ubyte b1, ubyte a1, float angleDeg = 90f) @trusted @nogc nothrow
{
    strokeRoundedRectRaster(surf, fx, fy, fw, fh, radius, strokeW, r0, g0, b0, a0, true, r1, g1, b1, a1, angleDeg);
}

void fillRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (!surf.valid || a == 0 || fw <= 0 || fh <= 0)
        return;
    const int x0 = max(surf.clip.x0, cast(int) floor(fx + 0.5f));
    const int y0 = max(surf.clip.y0, cast(int) floor(fy + 0.5f));
    const int x1 = min(surf.clip.x1, cast(int) floor(fx + fw + 0.5f));
    const int y1 = min(surf.clip.y1, cast(int) floor(fy + fh + 0.5f));
    foreach (y; y0 .. y1)
        fillSolidSpan(surf, y, x0, x1, r, g, b, a);
}

private float roundedRectSdf(float px, float py, float x, float y, float w, float h, float rad) @safe @nogc pure nothrow
{
    const float hx = w * 0.5f;
    const float hy = h * 0.5f;
    const float r = clamp(rad, 0.0f, min(hx, hy));
    const float dx = fabs(px - (x + hx)) - (hx - r);
    const float dy = fabs(py - (y + hy)) - (hy - r);
    const float mx = dx > 0 ? dx : 0;
    const float my = dy > 0 ? dy : 0;
    const float outDist = sqrt(mx * mx + my * my);
    const float inDist = min(max(dx, dy), 0.0f);
    return outDist + inDist - r;
}

/// Fast analytical scanline rounded rectangle fill (solid or linear gradient).
void fillRoundedRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh, float radius,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    bool hasGrad = false, ubyte r1 = 0, ubyte g1 = 0, ubyte b1 = 0, ubyte a1 = 0, float angleDeg = 90f) @trusted @nogc nothrow
{
    if (!surf.valid || fw <= 0 || fh <= 0)
        return;
    if (!hasGrad && a0 == 0)
        return;

    const float rad = clamp(radius, 0.0f, min(fw, fh) * 0.5f);
    if (rad <= 0.5f && !hasGrad)
    {
        fillRectRaster(surf, fx, fy, fw, fh, r0, g0, b0, a0);
        return;
    }

    const int x0 = max(surf.clip.x0, cast(int) floor(fx));
    const int y0 = max(surf.clip.y0, cast(int) floor(fy));
    const int x1 = min(surf.clip.x1, cast(int) ceil(fx + fw));
    const int y1 = min(surf.clip.y1, cast(int) ceil(fy + fh));
    if (x0 >= x1 || y0 >= y1)
        return;

    const float radRad = angleDeg * (PI / 180.0f);
    const float dirX = sin(radRad);
    const float dirY = -cos(radRad);
    const float gx = fx + fw * 0.5f;
    const float gy = fy + fh * 0.5f;
    const float halfSpan = max(1.0f, (fabs(dirX) * fw + fabs(dirY) * fh) * 0.5f);

    const int solidX0 = max(x0, cast(int) ceil(fx + rad + 0.5f));
    const int solidX1 = min(x1, cast(int) floor(fx + fw - rad - 0.5f));
    const int topCornerEnd = cast(int) ceil(fy + rad + 1.0f);
    const int botCornerStart = cast(int) floor(fy + fh - rad - 1.0f);

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        const bool middleBand = (y >= topCornerEnd && y < botCornerStart) && (solidX1 > solidX0);

        if (!hasGrad && middleBand && !surf.clip.hasRoundedRect)
        {
            // Edge AA pixels on left/right of flat vertical sides + fast span fill across interior!
            foreach (x; x0 .. solidX0)
            {
                const float d = roundedRectSdf(x + 0.5f, py, fx, fy, fw, fh, rad);
                if (d < 0.5f)
                {
                    const float cov = clamp(0.5f - d, 0.0f, 1.0f);
                    const ubyte ea = cast(ubyte)(a0 * cov + 0.5f);
                    if (ea)
                        blendPixelSurface(surf, surf.ptr + cast(size_t) y * surf.strideBytes + x * 4, r0, g0, b0, ea);
                }
            }
            fillSolidSpan(surf, y, solidX0, solidX1, r0, g0, b0, a0);
            foreach (x; solidX1 .. x1)
            {
                const float d = roundedRectSdf(x + 0.5f, py, fx, fy, fw, fh, rad);
                if (d < 0.5f)
                {
                    const float cov = clamp(0.5f - d, 0.0f, 1.0f);
                    const ubyte ea = cast(ubyte)(a0 * cov + 0.5f);
                    if (ea)
                        blendPixelSurface(surf, surf.ptr + cast(size_t) y * surf.strideBytes + x * 4, r0, g0, b0, ea);
                }
            }
            continue;
        }

        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float px = x + 0.5f;
            const float d = roundedRectSdf(px, py, fx, fy, fw, fh, rad);
            if (d >= 0.5f)
                continue;
            float cov = clamp(0.5f - d, 0.0f, 1.0f);
            if (surf.clip.hasRoundedRect)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.0f)
                    continue;
            }
            if (!hasGrad)
            {
                const ubyte ea = cast(ubyte)(a0 * cov + 0.5f);
                if (ea)
                    blendPixelSurface(surf, row + x * 4, r0, g0, b0, ea);
            }
            else
            {
                const float proj = (px - gx) * dirX + (py - gy) * dirY;
                const float t = clamp((proj + halfSpan) / (2.0f * halfSpan), 0.0f, 1.0f);
                const ubyte cr = cast(ubyte)(r0 + (r1 - r0) * t + 0.5f);
                const ubyte cg = cast(ubyte)(g0 + (g1 - g0) * t + 0.5f);
                const ubyte cb = cast(ubyte)(b0 + (b1 - b0) * t + 0.5f);
                const ubyte ca = cast(ubyte)((a0 + (a1 - a0) * t) * cov + 0.5f);
                if (ca)
                    blendPixelSurface(surf, row + x * 4, cr, cg, cb, ca);
            }
        }
    }
}

/// Analytical rounded rectangle stroke (supports uniform or gradient border).
void strokeRoundedRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    float radius, float strokeW,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    bool hasGrad = false, ubyte r1 = 0, ubyte g1 = 0, ubyte b1 = 0, ubyte a1 = 0, float angleDeg = 90f) @trusted @nogc nothrow
{
    if (!surf.valid || fw <= 0 || fh <= 0 || strokeW <= 0)
        return;
    if (!hasGrad && a0 == 0)
        return;

    const float halfT = max(0.5f, strokeW * 0.5f);
    const float rad = clamp(radius, 0.0f, min(fw, fh) * 0.5f);
    const int x0 = max(surf.clip.x0, cast(int) floor(fx - halfT - 1));
    const int y0 = max(surf.clip.y0, cast(int) floor(fy - halfT - 1));
    const int x1 = min(surf.clip.x1, cast(int) ceil(fx + fw + halfT + 1));
    const int y1 = min(surf.clip.y1, cast(int) ceil(fy + fh + halfT + 1));
    if (x0 >= x1 || y0 >= y1)
        return;

    const float radRad = angleDeg * (PI / 180.0f);
    const float dirX = sin(radRad);
    const float dirY = -cos(radRad);
    const float gx = fx + fw * 0.5f;
    const float gy = fy + fh * 0.5f;
    const float halfSpan = max(1.0f, (fabs(dirX) * fw + fabs(dirY) * fh) * 0.5f);

    const float innerSkipY0 = fy + rad + halfT + 2.0f;
    const float innerSkipY1 = fy + fh - rad - halfT - 2.0f;
    const int innerSkipX0 = cast(int) ceil(fx + halfT + 2.0f);
    const int innerSkipX1 = cast(int) floor(fx + fw - halfT - 2.0f);

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        const bool skipMid = (py >= innerSkipY0 && py <= innerSkipY1 && innerSkipX1 > innerSkipX0);
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;

        int x = x0;
        while (x < x1)
        {
            if (skipMid && x == innerSkipX0)
            {
                x = innerSkipX1;
                continue;
            }
            const float px = x + 0.5f;
            const float d = fabs(roundedRectSdf(px, py, fx, fy, fw, fh, rad));
            if (d < halfT + 0.5f)
            {
                float cov = clamp((halfT + 0.5f) - d, 0.0f, 1.0f);
                if (surf.clip.hasRoundedRect)
                {
                    cov *= clipAlphaAt(surf.clip, px, py);
                    if (cov <= 0.0f)
                    {
                        x++;
                        continue;
                    }
                }
                if (!hasGrad)
                {
                    const ubyte ea = cast(ubyte)(a0 * cov + 0.5f);
                    if (ea)
                        blendPixelSurface(surf, row + x * 4, r0, g0, b0, ea);
                }
                else
                {
                    const float proj = (px - gx) * dirX + (py - gy) * dirY;
                    const float t = clamp((proj + halfSpan) / (2.0f * halfSpan), 0.0f, 1.0f);
                    const ubyte cr = cast(ubyte)(r0 + (r1 - r0) * t + 0.5f);
                    const ubyte cg = cast(ubyte)(g0 + (g1 - g0) * t + 0.5f);
                    const ubyte cb = cast(ubyte)(b0 + (b1 - b0) * t + 0.5f);
                    const ubyte ca = cast(ubyte)((a0 + (a1 - a0) * t) * cov + 0.5f);
                    if (ca)
                        blendPixelSurface(surf, row + x * 4, cr, cg, cb, ca);
                }
            }
            x++;
        }
    }
}

void fillCircleRaster(ref PixelSurface surf, float cx, float cy, float radius,
    ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (!surf.valid || a == 0 || radius <= 0)
        return;
    const int x0 = max(surf.clip.x0, cast(int) floor(cx - radius - 1));
    const int y0 = max(surf.clip.y0, cast(int) floor(cy - radius - 1));
    const int x1 = min(surf.clip.x1, cast(int) ceil(cx + radius + 1));
    const int y1 = min(surf.clip.y1, cast(int) ceil(cy + radius + 1));
    const float rOuter = radius + 0.5f;
    const float rInner = max(0.0f, radius - 0.5f);
    const float rOuter2 = rOuter * rOuter;
    const float rInner2 = rInner * rInner;

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        const float dy = py - cy;
        const float dy2 = dy * dy;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float px = x + 0.5f;
            const float dx = px - cx;
            const float d2 = dx * dx + dy2;
            if (d2 >= rOuter2)
                continue;
            float cov = 1.0f;
            if (d2 > rInner2)
                cov = clamp(rOuter - sqrt(d2), 0.0f, 1.0f);
            if (surf.clip.hasRoundedRect)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.0f)
                    continue;
            }
            const ubyte ea = cov >= 0.999f ? a : cast(ubyte)(a * cov + 0.5f);
            if (ea)
                blendPixelSurface(surf, row + x * 4, r, g, b, ea);
        }
    }
}

private float erfApprox(float x) @safe @nogc pure nothrow
{
    const float s = x < 0.0f ? -1.0f : 1.0f;
    const float ax = fabs(x);
    const float t = 1.0f / (1.0f + 0.3275911f * ax);
    const float y = 1.0f - (((((1.061405429f * t - 1.453152027f) * t) + 1.421413741f) * t - 0.284496736f) * t + 0.254829592f) * t * exp(-ax * ax);
    return s * y;
}

/// Fill a rectangle (with optional rounded corners) with a circular or elliptical radial gradient.
void fillRadialRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    float radius, float cx, float cy, float gradRadius, float scaleY,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    ubyte r1, ubyte g1, ubyte b1, ubyte a1) @trusted @nogc nothrow
{
    if (!surf.valid || fw <= 0 || fh <= 0 || (a0 == 0 && a1 == 0))
        return;

    const float rad = clamp(radius, 0.0f, min(fw, fh) * 0.5f);
    const int x0 = max(surf.clip.x0, cast(int) floor(fx));
    const int y0 = max(surf.clip.y0, cast(int) floor(fy));
    const int x1 = min(surf.clip.x1, cast(int) ceil(fx + fw));
    const int y1 = min(surf.clip.y1, cast(int) ceil(fy + fh));
    if (x0 >= x1 || y0 >= y1)
        return;

    const float invR = gradRadius > 1e-4f ? 1.0f / gradRadius : 0.0f;
    const float invSy = scaleY > 1e-4f ? 1.0f / scaleY : 1.0f;
    const bool roundShape = rad > 0.5f;
    const bool roundClip = surf.clip.hasRoundedRect && surf.clip.rRadius > 0.5f;

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        const float gdy = (py - cy) * invSy;
        const float gdy2 = gdy * gdy;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float px = x + 0.5f;
            float cov = 1.0f;
            if (roundShape)
            {
                const float d = roundedRectSdf(px, py, fx, fy, fw, fh, rad);
                if (d >= 0.5f)
                    continue;
                if (d > -0.5f)
                    cov = 0.5f - d;
            }
            if (roundClip)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.0f)
                    continue;
            }
            const float gdx = px - cx;
            const float t = invR > 0.0f ? clamp(sqrt(gdx * gdx + gdy2) * invR, 0.0f, 1.0f) : 1.0f;
            const ubyte cr = cast(ubyte)(r0 + (r1 - r0) * t + 0.5f);
            const ubyte cg = cast(ubyte)(g0 + (g1 - g0) * t + 0.5f);
            const ubyte cb = cast(ubyte)(b0 + (b1 - b0) * t + 0.5f);
            const ubyte ca = cast(ubyte)((a0 + (a1 - a0) * t) * cov + 0.5f);
            if (ca)
                blendPixelSurface(surf, row + x * 4, cr, cg, cb, ca);
        }
    }
}

/// Fill a circle with a circular or elliptical radial gradient.
void fillRadialCircleRaster(ref PixelSurface surf, float cx, float cy, float circleRadius,
    float gradCx, float gradCy, float gradRadius, float scaleY,
    ubyte r0, ubyte g0, ubyte b0, ubyte a0,
    ubyte r1, ubyte g1, ubyte b1, ubyte a1) @trusted @nogc nothrow
{
    if (!surf.valid || circleRadius <= 0 || (a0 == 0 && a1 == 0))
        return;

    const int x0 = max(surf.clip.x0, cast(int) floor(cx - circleRadius - 1));
    const int y0 = max(surf.clip.y0, cast(int) floor(cy - circleRadius - 1));
    const int x1 = min(surf.clip.x1, cast(int) ceil(cx + circleRadius + 1));
    const int y1 = min(surf.clip.y1, cast(int) ceil(cy + circleRadius + 1));
    if (x0 >= x1 || y0 >= y1)
        return;

    const float rOuter = circleRadius + 0.5f;
    const float rInner = max(0.0f, circleRadius - 0.5f);
    const float rOuter2 = rOuter * rOuter;
    const float rInner2 = rInner * rInner;
    const float invR = gradRadius > 1e-4f ? 1.0f / gradRadius : 0.0f;
    const float invSy = scaleY > 1e-4f ? 1.0f / scaleY : 1.0f;
    const bool roundClip = surf.clip.hasRoundedRect && surf.clip.rRadius > 0.5f;

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        const float cdy = py - cy;
        const float cdy2 = cdy * cdy;
        const float gdy = (py - gradCy) * invSy;
        const float gdy2 = gdy * gdy;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float px = x + 0.5f;
            const float cdx = px - cx;
            const float d2 = cdx * cdx + cdy2;
            if (d2 >= rOuter2)
                continue;
            float cov = 1.0f;
            if (d2 > rInner2)
                cov = clamp(rOuter - sqrt(d2), 0.0f, 1.0f);
            if (roundClip)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.0f)
                    continue;
            }
            const float gdx = px - gradCx;
            const float t = invR > 0.0f ? clamp(sqrt(gdx * gdx + gdy2) * invR, 0.0f, 1.0f) : 1.0f;
            const ubyte cr = cast(ubyte)(r0 + (r1 - r0) * t + 0.5f);
            const ubyte cg = cast(ubyte)(g0 + (g1 - g0) * t + 0.5f);
            const ubyte cb = cast(ubyte)(b0 + (b1 - b0) * t + 0.5f);
            const ubyte ca = cast(ubyte)((a0 + (a1 - a0) * t) * cov + 0.5f);
            if (ca)
                blendPixelSurface(surf, row + x * 4, cr, cg, cb, ca);
        }
    }
}

/// Analytical Gaussian-blurred rounded rectangle fill (soft elevation shadows).
void fillBlurredRoundedRectRaster(ref PixelSurface surf, float fx, float fy, float fw, float fh,
    float radius, float stdDev, ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (!surf.valid || fw <= 0 || fh <= 0 || a == 0)
        return;
    if (stdDev <= 0.1f)
    {
        fillRoundedRectRaster(surf, fx, fy, fw, fh, radius, r, g, b, a);
        return;
    }

    const float pad = ceil(stdDev * 3.0f) + 1.0f;
    const float rad = clamp(radius, 0.0f, min(fw, fh) * 0.5f);
    const int x0 = max(surf.clip.x0, cast(int) floor(fx - pad));
    const int y0 = max(surf.clip.y0, cast(int) floor(fy - pad));
    const int x1 = min(surf.clip.x1, cast(int) ceil(fx + fw + pad));
    const int y1 = min(surf.clip.y1, cast(int) ceil(fy + fh + pad));
    if (x0 >= x1 || y0 >= y1)
        return;

    const float invSqrt2Sigma = 1.0f / (stdDev * 1.41421356f);
    const bool roundClip = surf.clip.hasRoundedRect && surf.clip.rRadius > 0.5f;

    foreach (y; y0 .. y1)
    {
        const float py = y + 0.5f;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float px = x + 0.5f;
            const float d = roundedRectSdf(px, py, fx, fy, fw, fh, rad);
            float cov = 0.5f * (1.0f - erfApprox(d * invSqrt2Sigma));
            if (cov <= 0.002f)
                continue;
            if (roundClip)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.002f)
                    continue;
            }
            const ubyte ea = cast(ubyte)(a * clamp(cov, 0.0f, 1.0f) + 0.5f);
            if (ea)
                blendPixelSurface(surf, row + x * 4, r, g, b, ea);
        }
    }
}

void strokeCircleRaster(ref PixelSurface surf, float cx, float cy, float radius, float strokeW,
    ubyte r, ubyte g, ubyte b, ubyte a) @trusted @nogc nothrow
{
    if (!surf.valid || a == 0 || radius <= 0 || strokeW <= 0)
        return;
    const float halfT = max(0.5f, strokeW * 0.5f);
    const int x0 = max(surf.clip.x0, cast(int) floor(cx - radius - halfT - 1));
    const int y0 = max(surf.clip.y0, cast(int) floor(cy - radius - halfT - 1));
    const int x1 = min(surf.clip.x1, cast(int) ceil(cx + radius + halfT + 1));
    const int y1 = min(surf.clip.y1, cast(int) ceil(cy + radius + halfT + 1));
    const float rMax2 = (radius + halfT + 0.5f) * (radius + halfT + 0.5f);
    const float rMin = max(0.0f, radius - halfT - 0.5f);
    const float rMin2 = rMin * rMin;

    foreach (y; y0 .. y1)
    {
        const float dy = y + 0.5f - cy;
        const float dy2 = dy * dy;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; x0 .. x1)
        {
            const float dx = x + 0.5f - cx;
            const float d2 = dx * dx + dy2;
            if (d2 >= rMax2 || d2 <= rMin2)
                continue;
            const float d = fabs(sqrt(d2) - radius);
            if (d < halfT + 0.5f)
            {
                float cov = clamp((halfT + 0.5f) - d, 0.0f, 1.0f);
                if (surf.clip.hasRoundedRect)
                {
                    cov *= clipAlphaAt(surf.clip, x + 0.5f, y + 0.5f);
                    if (cov <= 0.0f)
                        continue;
                }
                const ubyte ea = cast(ubyte)(a * cov + 0.5f);
                if (ea)
                    blendPixelSurface(surf, row + x * 4, r, g, b, ea);
            }
        }
    }
}

/// Anti-aliased capsule line segment (smooth round caps and crisp edges).
void strokeLineRaster(ref PixelSurface surf, float x0, float y0, float x1, float y1,
    float strokeW, ubyte r, ubyte g, ubyte b, ubyte a, bool roundCap = true) @trusted @nogc nothrow
{
    if (!surf.valid || a == 0 || strokeW <= 0)
        return;
    const float halfW = max(0.5f, strokeW * 0.5f);
    const float margin = halfW + 1.5f;
    const int minX = max(surf.clip.x0, cast(int) floor(min(x0, x1) - margin));
    const int maxX = min(surf.clip.x1, cast(int) ceil(max(x0, x1) + margin));
    const int minY = max(surf.clip.y0, cast(int) floor(min(y0, y1) - margin));
    const int maxY = min(surf.clip.y1, cast(int) ceil(max(y0, y1) + margin));
    if (minX >= maxX || minY >= maxY)
        return;

    const float dx = x1 - x0;
    const float dy = y1 - y0;
    const float len2 = dx * dx + dy * dy;
    const float invLen2 = len2 > 1e-6f ? 1.0f / len2 : 0.0f;
    const float maxDist2 = (halfW + 0.5f) * (halfW + 0.5f);

    foreach (y; minY .. maxY)
    {
        const float py = y + 0.5f;
        ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
        foreach (x; minX .. maxX)
        {
            const float px = x + 0.5f;
            float t = len2 > 1e-6f ? ((px - x0) * dx + (py - y0) * dy) * invLen2 : 0.0f;
            if (!roundCap && (t < 0.0f || t > 1.0f))
            {
                const float ext = sqrt(len2) * (t < 0 ? -t : (t - 1.0f));
                if (ext > 0.5f)
                    continue;
            }
            t = clamp(t, 0.0f, 1.0f);
            const float qx = x0 + dx * t - px;
            const float qy = y0 + dy * t - py;
            const float d2 = qx * qx + qy * qy;
            if (d2 >= maxDist2)
                continue;
            float cov = clamp((halfW + 0.5f) - sqrt(d2), 0.0f, 1.0f);
            if (surf.clip.hasRoundedRect)
            {
                cov *= clipAlphaAt(surf.clip, px, py);
                if (cov <= 0.0f)
                    continue;
            }
            const ubyte ea = cast(ubyte)(a * cov + 0.5f);
            if (ea)
                blendPixelSurface(surf, row + x * 4, r, g, b, ea);
        }
    }
}

/// Vector path builder + adaptive Bezier flattener + analytical scanline fill / stroke.
struct RasterPath
{
    struct Pt
    {
        float x, y;
        bool move;
    }

    private Pt[2048] pts;
    private size_t len;
    private size_t subStart;
    private float curX = 0, curY = 0;

    void begin() @safe @nogc nothrow
    {
        len = 0;
        subStart = 0;
        curX = 0;
        curY = 0;
    }

    void moveTo(float x, float y) @safe @nogc nothrow
    {
        subStart = len;
        push(x, y, true);
        curX = x;
        curY = y;
    }

    void lineTo(float x, float y) @safe @nogc nothrow
    {
        push(x, y, false);
        curX = x;
        curY = y;
    }

    void quadTo(float c1x, float c1y, float x, float y) @safe @nogc nothrow
    {
        flattenQuad(curX, curY, c1x, c1y, x, y, 0);
        curX = x;
        curY = y;
    }

    void cubicTo(float c1x, float c1y, float c2x, float c2y, float x, float y) @safe @nogc nothrow
    {
        flattenCubic(curX, curY, c1x, c1y, c2x, c2y, x, y, 0);
        curX = x;
        curY = y;
    }

    void close() @safe @nogc nothrow
    {
        if (subStart < len)
        {
            const s = pts[subStart];
            if (fabs(curX - s.x) > 0.05f || fabs(curY - s.y) > 0.05f)
                push(s.x, s.y, false);
            curX = s.x;
            curY = s.y;
        }
    }

    void fill(ref PixelSurface surf, ubyte r, ubyte g, ubyte b, ubyte a) const @trusted @nogc nothrow
    {
        if (!surf.valid || a == 0 || len < 3)
            return;

        float minX = 1e9f, minY = 1e9f, maxX = -1e9f, maxY = -1e9f;
        foreach (i; 0 .. len)
        {
            minX = min(minX, pts[i].x);
            minY = min(minY, pts[i].y);
            maxX = max(maxX, pts[i].x);
            maxY = max(maxY, pts[i].y);
        }
        const int x0 = max(surf.clip.x0, cast(int) floor(minX));
        const int y0 = max(surf.clip.y0, cast(int) floor(minY));
        const int x1 = min(surf.clip.x1, cast(int) ceil(maxX));
        const int y1 = min(surf.clip.y1, cast(int) ceil(maxY));
        if (x0 >= x1 || y0 >= y1)
            return;

        // 4x vertical sub-scanline supersampling with analytic horizontal crossing sort:
        // zero heap allocs, 4x faster than 4x4 raycasting with crisp horizontal & diagonal AA.
        enum size_t maxCross = 128;
        struct Cross
        {
            float x;
            int dir;
        }
        Cross[maxCross] cross;
        enum size_t maxCols = 512;
        ubyte[maxCols] rowCov;

        foreach (y; y0 .. y1)
        {
            const int bw = x1 - x0;
            const bool stackCov = bw <= maxCols;
            if (stackCov)
                rowCov[0 .. bw] = 0;

            static immutable float[4] subY = [0.125f, 0.375f, 0.625f, 0.875f];
            if (stackCov)
            {
                foreach (sy; subY)
                {
                    const float scanY = y + sy;
                    size_t nc = 0;
                    size_t startIdx = 0;
                    foreach (i; 1 .. len + 1)
                    {
                        if (i == len || pts[i].move)
                        {
                            const size_t segCount = i - startIdx;
                            if (segCount >= 2)
                            {
                                foreach (k; startIdx .. i)
                                {
                                    const size_t nk = (k + 1 < i) ? k + 1 : startIdx;
                                    const float ay = pts[k].y;
                                    const float by = pts[nk].y;
                                    if ((ay <= scanY && by > scanY) || (by <= scanY && ay > scanY))
                                    {
                                        if (nc < maxCross)
                                        {
                                            const float ax = pts[k].x;
                                            const float bx = pts[nk].x;
                                            const float ix = ax + (scanY - ay) * (bx - ax) / (by - ay);
                                            cross[nc++] = Cross(ix, ay < by ? 1 : -1);
                                        }
                                    }
                                }
                            }
                            startIdx = i;
                        }
                    }
                    if (nc < 2)
                        continue;
                    // Insertion sort crossings by X (nc is tiny)
                    foreach (p; 1 .. nc)
                    {
                        auto tmp = cross[p];
                        size_t q = p;
                        while (q > 0 && cross[q - 1].x > tmp.x)
                        {
                            cross[q] = cross[q - 1];
                            q--;
                        }
                        cross[q] = tmp;
                    }
                    int wind = 0;
                    size_t ci = 0;
                    while (ci < nc)
                    {
                        const float segStart = cross[ci].x;
                        wind += cross[ci].dir;
                        ci++;
                        if (wind != 0 && ci < nc)
                        {
                            while (ci < nc && wind != 0)
                            {
                                wind += cross[ci].dir;
                                if (wind == 0)
                                    break;
                                ci++;
                            }
                            if (ci < nc)
                            {
                                const float segEnd = cross[ci].x;
                                ci++;
                                const int sx0 = max(x0, cast(int) floor(segStart));
                                const int sx1 = min(x1, cast(int) ceil(segEnd));
                                foreach (px; sx0 .. sx1)
                                {
                                    const float overlap = min(segEnd, cast(float)(px + 1)) - max(segStart, cast(float) px);
                                    if (overlap > 0)
                                    {
                                        const int add = cast(int)(overlap * 63.75f + 0.5f);
                                        const int cur = rowCov[px - x0] + add;
                                        rowCov[px - x0] = cast(ubyte)(cur > 255 ? 255 : cur);
                                    }
                                }
                            }
                        }
                    }
                }

                ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
                const float py = y + 0.5f;
                foreach (off; 0 .. bw)
                {
                    const ubyte cov = rowCov[off];
                    if (cov)
                    {
                        float eff = (cast(uint) a * cov + 127u) / 255.0f;
                        if (surf.clip.hasRoundedRect)
                            eff *= clipAlphaAt(surf.clip, x0 + off + 0.5f, py);
                        const ubyte ea = cast(ubyte)(eff + 0.5f);
                        if (ea)
                            blendPixelSurface(surf, row + (x0 + off) * 4, r, g, b, ea);
                    }
                }
            }
            else
            {
                // Fallback for ultra-wide paths (>512px) using single center scanline per pixel
                ubyte* row = surf.ptr + cast(size_t) y * surf.strideBytes;
                const float scanY = y + 0.5f;
                size_t nc = 0;
                size_t startIdx = 0;
                foreach (i; 1 .. len + 1)
                {
                    if (i == len || pts[i].move)
                    {
                        foreach (k; startIdx .. i)
                        {
                            const size_t nk = (k + 1 < i) ? k + 1 : startIdx;
                            const float ay = pts[k].y, by = pts[nk].y;
                            if ((ay <= scanY && by > scanY) || (by <= scanY && ay > scanY))
                            {
                                if (nc < maxCross)
                                {
                                    const float ix = pts[k].x + (scanY - ay) * (pts[nk].x - pts[k].x) / (by - ay);
                                    cross[nc++] = Cross(ix, ay < by ? 1 : -1);
                                }
                            }
                        }
                        startIdx = i;
                    }
                }
                foreach (p; 1 .. nc)
                {
                    auto tmp = cross[p];
                    size_t q = p;
                    while (q > 0 && cross[q - 1].x > tmp.x)
                    {
                        cross[q] = cross[q - 1];
                        q--;
                    }
                    cross[q] = tmp;
                }
                foreach (px; x0 .. x1)
                {
                    const float cx = px + 0.5f;
                    int wind = 0;
                    foreach (ci; 0 .. nc)
                    {
                        if (cross[ci].x > cx)
                            break;
                        wind += cross[ci].dir;
                    }
                    if (wind != 0)
                    {
                        if (surf.clip.hasRoundedRect)
                        {
                            const float ccov = clipAlphaAt(surf.clip, cx, scanY);
                            const ubyte ea = cast(ubyte)(a * ccov + 0.5f);
                            if (ea)
                                blendPixelSurface(surf, row + px * 4, r, g, b, ea);
                        }
                        else
                        {
                            blendPixelSurface(surf, row + px * 4, r, g, b, a);
                        }
                    }
                }
            }
        }
    }

    void stroke(ref PixelSurface surf, float width, ubyte r, ubyte g, ubyte b, ubyte a,
        bool roundCap = true) const @trusted @nogc nothrow
    {
        if (!surf.valid || a == 0 || len < 2 || width <= 0)
            return;
        foreach (i; 1 .. len)
        {
            if (pts[i].move)
                continue;
            strokeLineRaster(surf, pts[i - 1].x, pts[i - 1].y, pts[i].x, pts[i].y,
                width, r, g, b, a, roundCap);
        }
    }

private:
    void push(float x, float y, bool move) @safe @nogc nothrow
    {
        if (len < pts.length)
            pts[len++] = Pt(x, y, move);
    }

    void flattenQuad(float x0, float y0, float cx, float cy, float x1, float y1, int depth) @safe @nogc nothrow
    {
        const float mx = (x0 + x1) * 0.5f;
        const float my = (y0 + y1) * 0.5f;
        const float err = fabs(cx - mx) + fabs(cy - my);
        if (err <= 0.25f || depth >= 6)
        {
            push(x1, y1, false);
            return;
        }
        const float ax = (x0 + cx) * 0.5f;
        const float ay = (y0 + cy) * 0.5f;
        const float bx = (cx + x1) * 0.5f;
        const float by = (cy + y1) * 0.5f;
        const float dx = (ax + bx) * 0.5f;
        const float dy = (ay + by) * 0.5f;
        flattenQuad(x0, y0, ax, ay, dx, dy, depth + 1);
        flattenQuad(dx, dy, bx, by, x1, y1, depth + 1);
    }

    void flattenCubic(float x0, float y0, float c1x, float c1y, float c2x, float c2y,
        float x1, float y1, int depth) @safe @nogc nothrow
    {
        const float dx = x1 - x0;
        const float dy = y1 - y0;
        const float d1 = fabs((c1x - x1) * dy - (c1y - y1) * dx);
        const float d2 = fabs((c2x - x1) * dy - (c2y - y1) * dx);
        const float chord = dx * dx + dy * dy;
        if ((d1 + d2) * (d1 + d2) <= 0.20f * max(1.0f, chord) || depth >= 6)
        {
            push(x1, y1, false);
            return;
        }
        const float m01x = (x0 + c1x) * 0.5f, m01y = (y0 + c1y) * 0.5f;
        const float m12x = (c1x + c2x) * 0.5f, m12y = (c1y + c2y) * 0.5f;
        const float m23x = (c2x + x1) * 0.5f, m23y = (c2y + y1) * 0.5f;
        const float q0x = (m01x + m12x) * 0.5f, q0y = (m01y + m12y) * 0.5f;
        const float q1x = (m12x + m23x) * 0.5f, q1y = (m12y + m23y) * 0.5f;
        const float midx = (q0x + q1x) * 0.5f, midy = (q0y + q1y) * 0.5f;
        flattenCubic(x0, y0, m01x, m01y, q0x, q0y, midx, midy, depth + 1);
        flattenCubic(midx, midy, q1x, q1y, m23x, m23y, x1, y1, depth + 1);
    }
}

/// Blit an RGBA8 image with full fit/tiling/corner-radius support and `ResampledImageCache` lookup.
/// Guarantees smooth resampling even while scrolling and zero per-frame re-resampling for steady cards.
void blitImageSurface(ref PixelSurface surf, float x, float y, float dstW, float dstH,
    uint srcW, uint srcH, const(ubyte)[] srcPixels,
    float alpha = 1.0f, ImageFit fit = ImageFit.stretch,
    float alignX = 0.5f, float alignY = 0.5f, float tileScale = 1.0f,
    float cornerRadius = 0.0f, ResampledImageCache* cache = null,
    ResampleContext resampleCtx = ResampleContext.init) @trusted
{
    const float effA = clamp(alpha, 0.0f, 1.0f);
    if (!surf.valid || !srcPixels.length || srcW == 0 || srcH == 0 || dstW < 1 || dstH < 1 || effA <= 0.0f)
        return;
    const size_t need = cast(size_t) srcW * srcH * 4;
    if (srcPixels.length < need)
        return;

    auto activeCache = cache !is null ? cache : &tlsResampledImageCache();
    auto placement = computeImagePlacement(x, y, dstW, dstH, srcW, srcH, fit, alignX, alignY, tileScale);

    const uint targetW = max(1u, cast(uint)(placement.drawW + 0.5f));
    const uint targetH = max(1u, cast(uint)(placement.drawH + 0.5f));

    // When 1:1 (no resize needed, common for seamless periodic tiles), avoid selecting Lanczos or rebuilding
    const algo = (targetW == srcW && targetH == srcH)
        ? ResampleAlgo.nearest
        : gResampleProfiler.selectAlgorithm(srcW, srcH, targetW, targetH, resampleCtx);

    const key = ResampledImageCache.makeKey(srcPixels[0 .. need], srcW, srcH,
        targetW, targetH, cast(ubyte) ImageFit.stretch, cast(ubyte) algo,
        1.0f, 1.0f, 0.5f, 0.5f, surf.isBgra);

    ResampledSurface* cached = activeCache.get(key);
    if (cached is null)
    {
        ubyte[] buf;
        if (targetW == srcW && targetH == srcH)
        {
            buf = new ubyte[need];
            buf[] = srcPixels[0 .. need];
        }
        else
        {
            resampleRgba8(srcPixels[0 .. need], srcW, srcH, buf, targetW, targetH, algo);
        }

        // Swizzle to target channel order once at cache-fill time so every subsequent frame blits natively!
        bool opaque = true;
        if (surf.isBgra)
        {
            for (size_t i = 0; i + 3 < buf.length; i += 4)
            {
                const ubyte r = buf[i];
                const ubyte b = buf[i + 2];
                buf[i] = b;
                buf[i + 2] = r;
                if (buf[i + 3] != 255)
                    opaque = false;
            }
        }
        else
        {
            for (size_t i = 3; i < buf.length; i += 4)
            {
                if (buf[i] != 255)
                {
                    opaque = false;
                    break;
                }
            }
        }
        cached = activeCache.put(key, buf, targetW, targetH, opaque, surf.isBgra);
    }
    if (cached is null || !cached.pixels.length)
        return;

    const float rad = clamp(cornerRadius, 0.0f, min(dstW, dstH) * 0.5f);
    const int boxX0 = max(surf.clip.x0, cast(int) floor(x));
    const int boxY0 = max(surf.clip.y0, cast(int) floor(y));
    const int boxX1 = min(surf.clip.x1, cast(int) ceil(x + dstW));
    const int boxY1 = min(surf.clip.y1, cast(int) ceil(y + dstH));
    if (boxX0 >= boxX1 || boxY0 >= boxY1)
        return;

    const uint aQ8 = cast(uint)(effA * 255.0f + 0.5f);
    if (aQ8 == 0)
        return;

    const ubyte* tex = cached.pixels.ptr;
    const uint tw = cached.width;
    const uint th = cached.height;
    const bool texOpaque = cached.opaque;

    const int drawX0 = cast(int) floor(placement.drawX + 0.5f);
    const int drawY0 = cast(int) floor(placement.drawY + 0.5f);

    int visX0 = boxX0;
    int visY0 = boxY0;
    int visX1 = boxX1;
    int visY1 = boxY1;
    if (!placement.tiled)
    {
        visX0 = max(boxX0, drawX0);
        visY0 = max(boxY0, drawY0);
        visX1 = min(boxX1, drawX0 + cast(int) tw);
        visY1 = min(boxY1, drawY0 + cast(int) th);
        if (visX0 >= visX1 || visY0 >= visY1)
            return;
    }

    const int flatTop = rad > 0 ? cast(int) ceil(y + rad + 1.0f) : visY0;
    const int flatBot = rad > 0 ? cast(int) floor(y + dstH - rad - 1.0f) : visY1;
    const int innerX0 = rad > 0 ? cast(int) ceil(x + rad + 0.5f) : visX0;
    const int innerX1 = rad > 0 ? cast(int) floor(x + dstW - rad - 0.5f) : visX1;

    foreach (py; visY0 .. visY1)
    {
        // Compute local clip [rowX0, rowX1) against rounded-rect corners
        int rowX0 = visX0;
        int rowX1 = visX1;
        const bool checkCorner = (rad > 0.5f) && (py < flatTop || py >= flatBot);
        if (rad > 0.5f && !checkCorner)
        {
            rowX0 = max(visX0, cast(int) floor(x + 0.5f));
            rowX1 = min(visX1, cast(int) floor(x + dstW + 0.5f));
            if (rowX0 >= rowX1)
                continue;
        }

        uint sy;
        if (placement.tiled)
        {
            int relY = py - drawY0;
            if (placement.mirrorTile)
            {
                const int period = cast(int) th * 2;
                int m = ((relY % period) + period) % period;
                if (m >= cast(int) th)
                    m = period - 1 - m;
                sy = cast(uint) m;
            }
            else
            {
                const int m = ((relY % cast(int) th) + cast(int) th) % cast(int) th;
                sy = cast(uint) m;
            }
        }
        else
        {
            sy = cast(uint)(py - drawY0);
        }

        const ubyte* tRow = tex + cast(size_t) sy * tw * 4;
        ubyte* dRow = surf.ptr + cast(size_t) py * surf.strideBytes;
        const float fpy = py + 0.5f;

        if (placement.tiled)
        {
            const bool opaqueRowFast = texOpaque && aQ8 == 255 && !checkCorner && !surf.clip.hasRoundedRect;
            if (!placement.mirrorTile)
            {
                int startRelX = rowX0 - drawX0;
                int sx = ((startRelX % cast(int) tw) + cast(int) tw) % cast(int) tw;
                if (opaqueRowFast)
                {
                    import core.stdc.string : memcpy;
                    const uint* tRow32 = cast(const(uint)*) tRow;
                    uint* dRow32 = cast(uint*) dRow;
                    int px = rowX0;
                    while (px < rowX1)
                    {
                        const int run = min(rowX1 - px, cast(int) tw - sx);
                        memcpy(dRow32 + px, tRow32 + sx, cast(size_t) run * 4);
                        px += run;
                        sx = 0;
                    }
                }
                else
                {
                    foreach (px; rowX0 .. rowX1)
                    {
                        uint effQ8 = aQ8;
                        if (checkCorner && (px < innerX0 || px >= innerX1))
                        {
                            const float d = roundedRectSdf(px + 0.5f, fpy, x, y, dstW, dstH, rad);
                            if (d >= 0.5f)
                            {
                                if (++sx >= cast(int) tw)
                                    sx = 0;
                                continue;
                            }
                            const float cov = clamp(0.5f - d, 0.0f, 1.0f);
                            effQ8 = cast(uint)(effQ8 * cov + 0.5f);
                            if (effQ8 == 0)
                            {
                                if (++sx >= cast(int) tw)
                                    sx = 0;
                                continue;
                            }
                        }

                        const ubyte* sPx = tRow + cast(size_t) sx * 4;
                        const uint sa = texOpaque ? effQ8 : div255Fast(cast(uint) sPx[3] * effQ8 + 127u);
                        if (sa != 0)
                        {
                            if (surf.isBgra)
                                blendPixelSurface(surf, dRow + px * 4, sPx[2], sPx[1], sPx[0], cast(ubyte) sa);
                            else
                                blendPixelSurface(surf, dRow + px * 4, sPx[0], sPx[1], sPx[2], cast(ubyte) sa);
                        }
                        if (++sx >= cast(int) tw)
                            sx = 0;
                    }
                }
            }
            else
            {
                const int period = cast(int) tw * 2;
                int m = (((rowX0 - drawX0) % period) + period) % period;
                foreach (px; rowX0 .. rowX1)
                {
                    uint effQ8 = aQ8;
                    if (checkCorner && (px < innerX0 || px >= innerX1))
                    {
                        const float d = roundedRectSdf(px + 0.5f, fpy, x, y, dstW, dstH, rad);
                        if (d >= 0.5f)
                        {
                            if (++m >= period)
                                m = 0;
                            continue;
                        }
                        const float cov = clamp(0.5f - d, 0.0f, 1.0f);
                        effQ8 = cast(uint)(effQ8 * cov + 0.5f);
                        if (effQ8 == 0)
                        {
                            if (++m >= period)
                                m = 0;
                            continue;
                        }
                    }

                    const uint sx = m >= cast(int) tw ? cast(uint)(period - 1 - m) : cast(uint) m;
                    const ubyte* sPx = tRow + sx * 4;
                    const uint sa = texOpaque ? effQ8 : div255Fast(cast(uint) sPx[3] * effQ8 + 127u);
                    if (sa != 0)
                    {
                        if (surf.isBgra)
                            blendPixelSurface(surf, dRow + px * 4, sPx[2], sPx[1], sPx[0], cast(ubyte) sa);
                        else
                            blendPixelSurface(surf, dRow + px * 4, sPx[0], sPx[1], sPx[2], cast(ubyte) sa);
                    }
                    if (++m >= period)
                        m = 0;
                }
            }
        }
        else
        {
            if (texOpaque && aQ8 == 255 && !checkCorner && !surf.clip.hasRoundedRect)
            {
                import core.stdc.string : memcpy;
                const uint sx0 = cast(uint)(rowX0 - drawX0);
                memcpy(dRow + cast(size_t) rowX0 * 4, tRow + cast(size_t) sx0 * 4,
                    cast(size_t)(rowX1 - rowX0) * 4);
            }
            else
            {
                foreach (px; rowX0 .. rowX1)
                {
                    uint effQ8 = aQ8;
                    if (checkCorner && (px < innerX0 || px >= innerX1))
                    {
                        const float d = roundedRectSdf(px + 0.5f, fpy, x, y, dstW, dstH, rad);
                        if (d >= 0.5f)
                            continue;
                        const float cov = clamp(0.5f - d, 0.0f, 1.0f);
                        effQ8 = cast(uint)(effQ8 * cov + 0.5f);
                        if (effQ8 == 0)
                            continue;
                    }
                    if (surf.clip.hasRoundedRect)
                    {
                        const float ccov = clipAlphaAt(surf.clip, px + 0.5f, fpy);
                        if (ccov <= 0.0f)
                            continue;
                        effQ8 = cast(uint)(effQ8 * ccov + 0.5f);
                        if (effQ8 == 0)
                            continue;
                    }
                    const uint sx = cast(uint)(px - drawX0);
                    const ubyte* sPx = tRow + sx * 4;
                    const uint sa = texOpaque ? effQ8 : div255Fast(cast(uint) sPx[3] * effQ8 + 127u);
                    if (sa == 0)
                        continue;
                    if (surf.isBgra)
                        blendPixelSurface(surf, dRow + px * 4, sPx[2], sPx[1], sPx[0], cast(ubyte) sa);
                    else
                        blendPixelSurface(surf, dRow + px * 4, sPx[0], sPx[1], sPx[2], cast(ubyte) sa);
                }
            }
        }
    }
}

/// Blit an unpremultiplied cached sprite (e.g., from `VectorSpriteCache`) in the surface's native channel order.
void blitNativeSprite(ref PixelSurface surf, int dstX, int dstY, const ref VectorSprite sprite) @trusted @nogc nothrow
{
    if (!surf.valid || !sprite.pixels.length || sprite.width == 0 || sprite.height == 0)
        return;
    const int x0 = max(surf.clip.x0, dstX);
    const int y0 = max(surf.clip.y0, dstY);
    const int x1 = min(surf.clip.x1, dstX + cast(int) sprite.width);
    const int y1 = min(surf.clip.y1, dstY + cast(int) sprite.height);
    if (x0 >= x1 || y0 >= y1)
        return;

    const ubyte* sp = sprite.pixels.ptr;
    const bool sameOrder = (sprite.isBgra == surf.isBgra);
    foreach (py; y0 .. y1)
    {
        const uint sy = cast(uint)(py - dstY);
        const ubyte* sRow = sp + cast(size_t) sy * sprite.width * 4;
        ubyte* dRow = surf.ptr + cast(size_t) py * surf.strideBytes;
        foreach (px; x0 .. x1)
        {
            const uint sx = cast(uint)(px - dstX);
            const ubyte* sPx = sRow + sx * 4;
            const ubyte sa = sPx[3];
            if (sa == 0)
                continue;
            const ubyte r = sameOrder ? (surf.isBgra ? sPx[2] : sPx[0]) : (sprite.isBgra ? sPx[2] : sPx[0]);
            const ubyte g = sPx[1];
            const ubyte b = sameOrder ? (surf.isBgra ? sPx[0] : sPx[2]) : (sprite.isBgra ? sPx[0] : sPx[2]);
            blendPixelSurface(surf, dRow + px * 4, r, g, b, sa);
        }
    }
}

unittest
{
    // Gamma LUT roundtrip error <= 1 LSB
    foreach (i; 0 .. 256)
    {
        const int diff = cast(int) lin12ToSrgb[srgbToLin12[i]] - cast(int) i;
        assert(diff >= -1 && diff <= 1);
    }

    ubyte[] buf = new ubyte[64 * 64 * 4];
    PixelSurface surf = PixelSurface(buf.ptr, 64, 64, 64 * 4, false);
    surf.resetClip();
    clearSurface(surf, 20, 20, 24, 255);

    // Rounded rect leaves outer corners at background color
    fillRoundedRectRaster(surf, 10, 10, 44, 44, 12, 200, 100, 50, 255);
    assert(buf[(10 * 64 + 10) * 4 + 0] < 30);
    assert(buf[(32 * 64 + 32) * 4 + 0] == 200);

    // Tiled 16x16 texture repeats periodically and clips cleanly inside rounded corners
    ubyte[] tile = new ubyte[16 * 16 * 4];
    foreach (y; 0 .. 16)
        foreach (x; 0 .. 16)
        {
            const i = (y * 16 + x) * 4;
            tile[i + 0] = cast(ubyte)(x * 16);
            tile[i + 1] = cast(ubyte)(y * 16);
            tile[i + 2] = 180;
            tile[i + 3] = 255;
        }
    ResampledImageCache localCache;
    clearSurface(surf, 10, 10, 12, 255);
    blitImageSurface(surf, 4, 4, 56, 56, 16, 16, tile, 1.0f, ImageFit.tile,
        0.5f, 0.5f, 1.0f, 12.0f, &localCache);
    // Corner pixel (4, 4) clipped by radius 12 remains untouched background
    assert(buf[(4 * 64 + 4) * 4 + 0] == 10);
    // Interior pixels at offsets 20 and 36 (16px apart) must match identically (periodic tile!)
    const size_t pA = (24 * 64 + 20) * 4;
    const size_t pB = (24 * 64 + 36) * 4;
    assert(buf[pA + 0] == buf[pB + 0] && buf[pA + 1] == buf[pB + 1]);

    // Alpha/gamma regression: srgbAA blends in sRGB space; linearAA blends in linear light.
    const auto prevMode = rasterVectorSmoothing();
    scope (exit)
        setRasterVectorSmoothing(prevMode);

    ubyte[4] pxSrgb = [0, 0, 0, 255];
    setRasterVectorSmoothing(VectorSmoothingMode.srgbAA);
    blendPixelGamma(pxSrgb.ptr, false, 255, 255, 255, 128);
    assert(pxSrgb[0] >= 127 && pxSrgb[0] <= 129, "srgbAA white@128 over black should be ~128");

    ubyte[4] spanBuf = [0, 0, 0, 255];
    PixelSurface spanSurf = PixelSurface(spanBuf.ptr, 1, 1, 4, false);
    spanSurf.resetClip();
    fillSolidSpan(spanSurf, 0, 0, 1, 255, 255, 255, 128);
    assert(spanBuf[0] == pxSrgb[0], "fillSolidSpan must match blendPixelGamma in srgbAA mode");

    ubyte[4] pxLin = [0, 0, 0, 255];
    setRasterVectorSmoothing(VectorSmoothingMode.linearAA);
    blendPixelGamma(pxLin.ptr, false, 255, 255, 255, 128);
    assert(pxLin[0] >= 185 && pxLin[0] <= 190, "linearAA white@128 over black should be ~188");

    ubyte[4] spanLinBuf = [0, 0, 0, 255];
    PixelSurface spanLinSurf = PixelSurface(spanLinBuf.ptr, 1, 1, 4, false);
    spanLinSurf.resetClip();
    fillSolidSpan(spanLinSurf, 0, 0, 1, 255, 255, 255, 128);
    assert(spanLinBuf[0] == pxLin[0], "fillSolidSpan must match blendPixelGamma in linearAA mode");

    // Premultiplied Porter-Duff composition preserves partial alpha and premultiplies clearSurface.
    setRasterVectorSmoothing(VectorSmoothingMode.srgbAA);
    ubyte[4] pmBuf;
    PixelSurface pmSurf = PixelSurface(pmBuf.ptr, 1, 1, 4, true, RasterClip(0, 0, 1, 1), true);
    clearSurface(pmSurf, 200, 100, 50, 128);
    assert(pmBuf[3] == 128);
    assert(pmBuf[2] >= 99 && pmBuf[2] <= 102); // R premultiplied (~100)
    blendPixelPremul(pmBuf.ptr, true, 255, 255, 255, 128);
    // outA = 128 + 128 * 127 / 255 = 192
    assert(pmBuf[3] >= 191 && pmBuf[3] <= 193);
    assert(pmBuf[0] <= pmBuf[3] && pmBuf[1] <= pmBuf[3] && pmBuf[2] <= pmBuf[3]);

    // linearAA premultiplied invariant: dst=(0,0,0,1), src=(255,255,255,128) must keep c <= a.
    setRasterVectorSmoothing(VectorSmoothingMode.linearAA);
    ubyte[4] linPm = [0, 0, 0, 1];
    blendPixelPremul(linPm.ptr, false, 255, 255, 255, 128);
    assert(linPm[3] >= 127 && linPm[3] <= 129);
    assert(linPm[0] <= linPm[3] && linPm[1] <= linPm[3] && linPm[2] <= linPm[3]);

    // Rounded clip excludes outer corner pixel while keeping interior intact.
    setRasterVectorSmoothing(VectorSmoothingMode.srgbAA);
    clearSurface(surf, 10, 10, 12, 255);
    surf.clip = RasterClip(8, 8, 56, 56, true, 8, 8, 48, 48, 16);
    fillRectRaster(surf, 0, 0, 64, 64, 240, 80, 60, 255);
    assert(buf[(8 * 64 + 8) * 4 + 0] == 10, "rounded clip must leave outer corner untouched");
    assert(buf[(32 * 64 + 32) * 4 + 0] == 240, "rounded clip must fill interior");
    surf.resetClip();

    // Circular and elliptical radial gradients decay smoothly from center.
    clearSurface(surf, 0, 0, 0, 255);
    fillRadialRectRaster(surf, 0, 0, 64, 64, 0, 32, 32, 24, 1.0f,
        255, 255, 255, 255, 255, 255, 255, 0);
    assert(buf[(32 * 64 + 32) * 4 + 0] > 240);
    assert(buf[(32 * 64 + 44) * 4 + 0] > 90 && buf[(32 * 64 + 44) * 4 + 0] < 170);
    assert(buf[(32 * 64 + 60) * 4 + 0] == 0);

    clearSurface(surf, 0, 0, 0, 255);
    fillRadialRectRaster(surf, 0, 0, 64, 64, 0, 32, 32, 24, 0.5f,
        255, 255, 255, 255, 255, 255, 255, 0);
    assert(buf[(32 * 64 + 44) * 4 + 0] > buf[(44 * 64 + 32) * 4 + 0] + 80);

    // Radial circle fill decays toward outer rim.
    clearSurface(surf, 0, 0, 0, 255);
    fillRadialCircleRaster(surf, 32, 32, 20, 32, 32, 20, 1.0f,
        200, 100, 255, 255, 200, 100, 255, 0);
    assert(buf[(32 * 64 + 32) * 4 + 2] > 235);
    assert(buf[(32 * 64 + 50) * 4 + 2] < 60);
    assert(buf[(32 * 64 + 60) * 4 + 2] == 0);

    // Blurred rounded rect produces soft falloff outside rect boundary.
    clearSurface(surf, 0, 0, 0, 255);
    fillBlurredRoundedRectRaster(surf, 20, 20, 24, 24, 6, 4.0f, 255, 255, 255, 200);
    const ubyte inside = buf[(32 * 64 + 32) * 4 + 0];
    const ubyte nearEdge = buf[(32 * 64 + 17) * 4 + 0];
    const ubyte farOut = buf[(32 * 64 + 2) * 4 + 0];
    assert(inside > nearEdge && nearEdge > 10 && farOut < 5);
}
