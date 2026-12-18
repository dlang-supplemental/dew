/// Multi-algorithm RGBA8 image resampling + adaptive frame-budget performance profiler.
module dew.resample;

import core.time : MonoTime;
import std.algorithm : clamp, max, min;
import std.math : fabs, floor, sin, PI;

enum ResampleAlgo : ubyte
{
    nearest,
    boxArea,
    bilinear,
    hermite,
    mitchellNetravali,
    catmullRom,
    lanczos2,
    lanczos3,
    edgeDirected,
}

/// Image aspect-ratio and tiling fit mode within a destination box.
enum ImageFit : ubyte
{
    stretch = 0,
    contain = 1,
    cover = 2,
    tile = 3,
    tileMirror = 4,
    center = 5,
}

/// Computed image placement inside a destination box `(dstX, dstY, dstW, dstH)`.
struct ImagePlacement
{
    float drawX = 0;
    float drawY = 0;
    float drawW = 0;
    float drawH = 0;
    bool tiled;
    bool mirrorTile;
    bool clipToDst;
}

/// Compute aspect-ratio-preserving or tiled placement inside `(dstX, dstY, dstW, dstH)`.
ImagePlacement computeImagePlacement(float dstX, float dstY, float dstW, float dstH,
    uint srcW, uint srcH, ImageFit fit, float alignX = 0.5f, float alignY = 0.5f,
    float tileScale = 1.0f) @safe @nogc pure nothrow
{
    ImagePlacement p;
    if (dstW <= 0 || dstH <= 0 || srcW == 0 || srcH == 0)
        return p;

    const float ax = clamp(alignX, 0.0f, 1.0f);
    const float ay = clamp(alignY, 0.0f, 1.0f);
    const float sw = cast(float) srcW;
    const float sh = cast(float) srcH;

    final switch (fit)
    {
    case ImageFit.stretch:
        p.drawX = dstX;
        p.drawY = dstY;
        p.drawW = dstW;
        p.drawH = dstH;
        break;
    case ImageFit.contain:
        {
            const float s = min(dstW / sw, dstH / sh);
            p.drawW = sw * s;
            p.drawH = sh * s;
            p.drawX = dstX + (dstW - p.drawW) * ax;
            p.drawY = dstY + (dstH - p.drawH) * ay;
        }
        break;
    case ImageFit.cover:
        {
            const float s = max(dstW / sw, dstH / sh);
            p.drawW = sw * s;
            p.drawH = sh * s;
            p.drawX = dstX + (dstW - p.drawW) * ax;
            p.drawY = dstY + (dstH - p.drawH) * ay;
            p.clipToDst = true;
        }
        break;
    case ImageFit.tile:
    case ImageFit.tileMirror:
        {
            const float ts = max(0.05f, tileScale);
            p.drawX = dstX;
            p.drawY = dstY;
            p.drawW = sw * ts;
            p.drawH = sh * ts;
            p.tiled = true;
            p.mirrorTile = (fit == ImageFit.tileMirror);
            p.clipToDst = true;
        }
        break;
    case ImageFit.center:
        p.drawW = sw;
        p.drawH = sh;
        p.drawX = dstX + (dstW - sw) * ax;
        p.drawY = dstY + (dstH - sh) * ay;
        p.clipToDst = (sw > dstW || sh > dstH);
        break;
    }
    return p;
}

/// Performance context passed to `ResampleProfiler.selectAlgorithm`.
struct ResampleContext
{
    float targetFrameBudgetMs = 16.0f;
    float recentFrameMs = 4.0f;
    float remainingBudgetMs = 8.0f;
    bool isScrollingOrAnimating = false;
    bool preferCrispEdges = true;
    bool pixelArt = false;
}

/// Explicit, serializable performance cost formula for one resampling kernel:
///   `estimatedMs(srcW, srcH, dstW, dstH) = baseOverheadMs + workOps * nsPerOp / 1e6`
/// where for separable 2-pass kernels:
///   `workOps = srcH * dstW * tapsX + dstW * dstH * tapsY`
/// and for single-pass 2D kernels (nearest, bilinear, boxArea, edgeDirected):
///   `workOps = dstW * dstH * tapsX * tapsY` (for boxArea, taps scale with src/dst ratio).
struct ResampleFormula
{
    ResampleAlgo algo;
    string name;
    float baseOverheadMs;
    float nsPerOp;
    float radiusX;
    float radiusY;
    float qualityScore; // 0..100 subjective sharpness/aliasing score
    bool supportsDownscale;
    bool supportsUpscale;
    bool separable;

    double estimateOps(uint srcW, uint srcH, uint dstW, uint dstH) const @safe @nogc pure nothrow
    {
        if (srcW == 0 || srcH == 0 || dstW == 0 || dstH == 0)
            return 0.0;
        const double sx = cast(double) srcW / dstW;
        const double sy = cast(double) srcH / dstH;
        if (algo == ResampleAlgo.boxArea)
        {
            const double kx = sx > 1.0 ? sx : 1.0;
            const double ky = sy > 1.0 ? sy : 1.0;
            return cast(double) dstW * dstH * kx * ky;
        }
        if (separable)
        {
            const double scaleX = sx > 1.0 ? sx : 1.0;
            const double scaleY = sy > 1.0 ? sy : 1.0;
            const double tapsX = max(2.0, 2.0 * radiusX * scaleX);
            const double tapsY = max(2.0, 2.0 * radiusY * scaleY);
            return cast(double) srcH * dstW * tapsX + cast(double) dstW * dstH * tapsY;
        }
        return cast(double) dstW * dstH * max(1.0, radiusX * 2.0) * max(1.0, radiusY * 2.0);
    }

    float estimateMs(uint srcW, uint srcH, uint dstW, uint dstH) const @safe @nogc pure nothrow
    {
        const ops = estimateOps(srcW, srcH, dstW, dstH);
        return baseOverheadMs + cast(float)(ops * nsPerOp / 1_000_000.0);
    }
}

/// Default performance profiles + adaptive EWMA frame-time tracker.
struct ResampleProfiler
{
    ResampleFormula[9] profiles = [
        ResampleFormula(ResampleAlgo.nearest,           "nearest",            0.01f,  2.0f, 0.5f, 0.5f,  15f, true,  true,  false),
        ResampleFormula(ResampleAlgo.boxArea,           "boxArea",            0.02f,  4.2f, 0.5f, 0.5f,  70f, true,  false, false),
        ResampleFormula(ResampleAlgo.bilinear,          "bilinear",           0.02f,  3.2f, 1.0f, 1.0f,  55f, true,  true,  false),
        ResampleFormula(ResampleAlgo.hermite,           "hermite",            0.03f,  5.0f, 1.0f, 1.0f,  68f, true,  true,  true),
        ResampleFormula(ResampleAlgo.mitchellNetravali, "mitchellNetravali", 0.04f,  6.5f, 2.0f, 2.0f,  86f, true,  true,  true),
        ResampleFormula(ResampleAlgo.catmullRom,        "catmullRom",         0.04f,  6.5f, 2.0f, 2.0f,  89f, true,  true,  true),
        ResampleFormula(ResampleAlgo.lanczos2,          "lanczos2",           0.05f,  8.0f, 2.0f, 2.0f,  91f, true,  false, true),
        ResampleFormula(ResampleAlgo.lanczos3,          "lanczos3",           0.06f, 10.5f, 3.0f, 3.0f,  98f, true,  true,  true),
        ResampleFormula(ResampleAlgo.edgeDirected,      "edgeDirected",       0.04f,  6.0f, 1.5f, 1.5f,  84f, false, true,  false),
    ];

    float ewmaFrameMs = 4.0f;
    bool calibrated;

    void recordFrameMs(float ms) @safe @nogc nothrow
    {
        if (ms <= 0 || ms > 500)
            return;
        ewmaFrameMs = ewmaFrameMs * 0.8f + ms * 0.2f;
    }

    /// Quick synthetic benchmark (~few ms) to calibrate `nsPerOp` for the current CPU.
    void calibrate() @safe
    {
        enum uint sW = 96, sH = 96, dW = 48, dH = 48;
        ubyte[] src = new ubyte[sW * sH * 4];
        foreach (i; 0 .. src.length)
            src[i] = cast(ubyte)((i * 37) & 0xFF);
        ubyte[] dst;
        foreach (ref prof; profiles)
        {
            const ops = prof.estimateOps(sW, sH, dW, dH);
            if (ops <= 0)
                continue;
            const t0 = MonoTime.currTime;
            resampleRgba8(src, sW, sH, dst, dW, dH, prof.algo);
            const dtNs = cast(double)(MonoTime.currTime - t0).total!"nsecs";
            if (dtNs > 0)
            {
                const measured = cast(float)(dtNs / ops);
                prof.nsPerOp = clamp(measured, 0.5f, 200.0f);
            }
        }
        calibrated = true;
    }

    /// Select the highest-quality downsampler or upsampler predicted to fit inside remaining budget.
    /// Interactive scrolling/animation steps down to `bilinear` (never blocky `nearest` unless `pixelArt` is set).
    ResampleAlgo selectAlgorithm(uint srcW, uint srcH, uint dstW, uint dstH,
        ResampleContext ctx = ResampleContext.init) const @safe @nogc pure nothrow
    {
        if (srcW == dstW && srcH == dstH)
            return ResampleAlgo.nearest;
        if (ctx.pixelArt)
            return ResampleAlgo.nearest;

        const bool isDown = (dstW < srcW || dstH < srcH);
        float budget = ctx.remainingBudgetMs;
        if (ctx.isScrollingOrAnimating)
            budget = min(budget, max(0.75f, (ctx.targetFrameBudgetMs - max(ewmaFrameMs, ctx.recentFrameMs)) * 0.45f));
        if (budget <= 0.1f)
            return ResampleAlgo.bilinear;

        ResampleAlgo best = isDown ? ResampleAlgo.boxArea : ResampleAlgo.bilinear;
        float bestQuality = -1.0f;
        foreach (ref prof; profiles)
        {
            if (prof.algo == ResampleAlgo.nearest)
                continue;
            if (isDown && !prof.supportsDownscale)
                continue;
            if (!isDown && !prof.supportsUpscale)
                continue;
            if (isDown && ctx.isScrollingOrAnimating && (prof.algo == ResampleAlgo.lanczos3 || prof.algo == ResampleAlgo.lanczos2))
                continue;
            const est = prof.estimateMs(srcW, srcH, dstW, dstH);
            if (est <= budget && prof.qualityScore > bestQuality)
            {
                best = prof.algo;
                bestQuality = prof.qualityScore;
            }
        }
        return best;
    }

    /// Serialize formula parameters as KDL text for inspection / persistence.
    string exportKdl() const @safe
    {
        import std.format : format;
        string s = "// Dew Adaptive Resampling Performance Profiles\n";
        foreach (ref p; profiles)
        {
            s ~= format("profile \"%s\" quality=%.0f baseMs=%.3f nsPerOp=%.2f radiusX=%.1f radiusY=%.1f down=%s up=%s separable=%s\n",
                p.name, p.qualityScore, p.baseOverheadMs, p.nsPerOp, p.radiusX, p.radiusY,
                p.supportsDownscale ? "true" : "false",
                p.supportsUpscale ? "true" : "false",
                p.separable ? "true" : "false");
        }
        return s;
    }
}

__gshared ResampleProfiler gResampleProfiler;

/// Resample RGBA8 `src` (`srcW x srcH`) into `dst` (`dstW x dstH`) using the profiler's selected algorithm.
ResampleAlgo resampleAuto(const(ubyte)[] src, uint srcW, uint srcH,
    ref ubyte[] dst, uint dstW, uint dstH,
    ResampleContext ctx = ResampleContext.init) @trusted
{
    const algo = gResampleProfiler.selectAlgorithm(srcW, srcH, dstW, dstH, ctx);
    resampleRgba8(src, srcW, srcH, dst, dstW, dstH, algo);
    return algo;
}

/// Resample RGBA8 `src` (`srcW x srcH`) into `dst` (`dstW x dstH`) using `algo`.
void resampleRgba8(const(ubyte)[] src, uint srcW, uint srcH,
    ref ubyte[] dst, uint dstW, uint dstH, ResampleAlgo algo) @safe
{
    if (!srcW || !srcH || !dstW || !dstH)
    {
        dst.length = 0;
        return;
    }
    const need = cast(size_t) srcW * srcH * 4;
    if (src.length < need)
        return;
    dst.length = cast(size_t) dstW * dstH * 4;

    if (srcW == dstW && srcH == dstH)
    {
        dst[] = src[0 .. need];
        return;
    }

    final switch (algo)
    {
    case ResampleAlgo.nearest:
        resampleNearest(src, srcW, srcH, dst, dstW, dstH);
        break;
    case ResampleAlgo.bilinear:
        resampleBilinear(src, srcW, srcH, dst, dstW, dstH);
        break;
    case ResampleAlgo.boxArea:
        resampleBoxArea(src, srcW, srcH, dst, dstW, dstH);
        break;
    case ResampleAlgo.edgeDirected:
        resampleEdgeDirected(src, srcW, srcH, dst, dstW, dstH);
        break;
    case ResampleAlgo.hermite:
    case ResampleAlgo.mitchellNetravali:
    case ResampleAlgo.catmullRom:
    case ResampleAlgo.lanczos2:
    case ResampleAlgo.lanczos3:
        resampleSeparable(src, srcW, srcH, dst, dstW, dstH, algo);
        break;
    }
}

private void resampleNearest(const(ubyte)[] src, uint sW, uint sH, ubyte[] dst, uint dW, uint dH) @safe @nogc pure nothrow
{
    foreach (dy; 0 .. dH)
    {
        const sy = min(sH - 1, cast(uint)((dy + 0.5f) * sH / dH));
        foreach (dx; 0 .. dW)
        {
            const sx = min(sW - 1, cast(uint)((dx + 0.5f) * sW / dW));
            const si = (cast(size_t) sy * sW + sx) * 4;
            const di = (cast(size_t) dy * dW + dx) * 4;
            dst[di .. di + 4] = src[si .. si + 4];
        }
    }
}

private bool isRgbaOpaque(const(ubyte)[] src, size_t nbytes) @trusted @nogc pure nothrow
{
    for (size_t i = 3; i < nbytes; i += 4)
    {
        if (src[i] != 255)
            return false;
    }
    return true;
}

private void resampleBilinear(const(ubyte)[] src, uint sW, uint sH, ubyte[] dst, uint dW, uint dH) @trusted nothrow
{
    const float sxScale = cast(float) sW / dW;
    const float syScale = cast(float) sH / dH;
    const size_t need = cast(size_t) sW * sH * 4;
    const bool opaque = isRgbaOpaque(src, need);

    // Precompute X indices and Q11 weights once instead of per-pixel.
    enum uint maxStatic = 2048;
    uint[maxStatic] stackX0;
    uint[maxStatic] stackX1;
    int[maxStatic] stackWx;
    uint[] x0Buf = dW <= maxStatic ? stackX0[0 .. dW] : null;
    uint[] x1Buf = dW <= maxStatic ? stackX1[0 .. dW] : null;
    int[] wxBuf = dW <= maxStatic ? stackWx[0 .. dW] : null;

    struct BilinearScratch
    {
        uint[] x0, x1;
        int[] wx;
    }
    static BilinearScratch tls;
    if (dW > maxStatic)
    {
        if (tls.x0.length < dW)
        {
            tls.x0.length = dW;
            tls.x1.length = dW;
            tls.wx.length = dW;
        }
        x0Buf = tls.x0[0 .. dW];
        x1Buf = tls.x1[0 .. dW];
        wxBuf = tls.wx[0 .. dW];
    }

    const float maxSx = cast(float)(sW - 1);
    foreach (dx; 0 .. dW)
    {
        const float fx = clamp((dx + 0.5f) * sxScale - 0.5f, 0.0f, maxSx);
        const uint ix = cast(uint) fx;
        x0Buf[dx] = ix;
        x1Buf[dx] = min(sW - 1, ix + 1);
        wxBuf[dx] = cast(int)((fx - ix) * 2048.0f + 0.5f);
    }

    const float maxSy = cast(float)(sH - 1);
    const ubyte* sp = src.ptr;
    ubyte* dp = dst.ptr;

    foreach (dy; 0 .. dH)
    {
        const float fy = clamp((dy + 0.5f) * syScale - 0.5f, 0.0f, maxSy);
        const uint y0 = cast(uint) fy;
        const uint y1 = min(sH - 1, y0 + 1);
        const int wy = cast(int)((fy - y0) * 2048.0f + 0.5f);
        const int iwy = 2048 - wy;
        const ubyte* row0 = sp + cast(size_t) y0 * sW * 4;
        const ubyte* row1 = sp + cast(size_t) y1 * sW * 4;
        ubyte* drow = dp + cast(size_t) dy * dW * 4;

        if (opaque)
        {
            foreach (dx; 0 .. dW)
            {
                const int wx = wxBuf[dx];
                const int iwx = 2048 - wx;
                const size_t o0 = x0Buf[dx] * 4;
                const size_t o1 = x1Buf[dx] * 4;
                const ubyte* p00 = row0 + o0;
                const ubyte* p10 = row0 + o1;
                const ubyte* p01 = row1 + o0;
                const ubyte* p11 = row1 + o1;

                const uint r0 = cast(uint)(p00[0] * iwx + p10[0] * wx);
                const uint r1 = cast(uint)(p01[0] * iwx + p11[0] * wx);
                const uint g0 = cast(uint)(p00[1] * iwx + p10[1] * wx);
                const uint g1 = cast(uint)(p01[1] * iwx + p11[1] * wx);
                const uint b0 = cast(uint)(p00[2] * iwx + p10[2] * wx);
                const uint b1 = cast(uint)(p01[2] * iwx + p11[2] * wx);

                ubyte* dstPx = drow + dx * 4;
                dstPx[0] = cast(ubyte)((r0 * iwy + r1 * wy + (1 << 21)) >> 22);
                dstPx[1] = cast(ubyte)((g0 * iwy + g1 * wy + (1 << 21)) >> 22);
                dstPx[2] = cast(ubyte)((b0 * iwy + b1 * wy + (1 << 21)) >> 22);
                dstPx[3] = 255;
            }
        }
        else
        {
            foreach (dx; 0 .. dW)
            {
                const int wx = wxBuf[dx];
                const int iwx = 2048 - wx;
                const size_t o0 = x0Buf[dx] * 4;
                const size_t o1 = x1Buf[dx] * 4;
                const ubyte* p00 = row0 + o0;
                const ubyte* p10 = row0 + o1;
                const ubyte* p01 = row1 + o0;
                const ubyte* p11 = row1 + o1;

                const int w00 = (iwx * iwy) >> 10;
                const int w10 = (wx * iwy) >> 10;
                const int w01 = (iwx * wy) >> 10;
                const int w11 = (wx * wy) >> 10;

                const int a00 = w00 * p00[3];
                const int a10 = w10 * p10[3];
                const int a01 = w01 * p01[3];
                const int a11 = w11 * p11[3];
                const int aSum = a00 + a10 + a01 + a11;

                ubyte* dstPx = drow + dx * 4;
                if (aSum <= 0)
                {
                    dstPx[0] = 0;
                    dstPx[1] = 0;
                    dstPx[2] = 0;
                    dstPx[3] = 0;
                }
                else
                {
                    const int rSum = a00 * p00[0] + a10 * p10[0] + a01 * p01[0] + a11 * p11[0];
                    const int gSum = a00 * p00[1] + a10 * p10[1] + a01 * p01[1] + a11 * p11[1];
                    const int bSum = a00 * p00[2] + a10 * p10[2] + a01 * p01[2] + a11 * p11[2];
                    dstPx[0] = cast(ubyte) clamp((rSum + (aSum >> 1)) / aSum, 0, 255);
                    dstPx[1] = cast(ubyte) clamp((gSum + (aSum >> 1)) / aSum, 0, 255);
                    dstPx[2] = cast(ubyte) clamp((bSum + (aSum >> 1)) / aSum, 0, 255);
                    dstPx[3] = cast(ubyte) clamp((aSum + 2048) >> 12, 0, 255);
                }
            }
        }
    }
}

private void resampleBoxArea(const(ubyte)[] src, uint sW, uint sH, ubyte[] dst, uint dW, uint dH) @safe @nogc pure nothrow
{
    const float scaleX = cast(float) sW / dW;
    const float scaleY = cast(float) sH / dH;
    foreach (dy; 0 .. dH)
    {
        const float sy0 = dy * scaleY;
        const float sy1 = (dy + 1) * scaleY;
        const int iy0 = max(0, cast(int) floor(sy0));
        const int iy1 = min(cast(int) sH - 1, cast(int) floor(sy1));
        foreach (dx; 0 .. dW)
        {
            const float sx0 = dx * scaleX;
            const float sx1 = (dx + 1) * scaleX;
            const int ix0 = max(0, cast(int) floor(sx0));
            const int ix1 = min(cast(int) sW - 1, cast(int) floor(sx1));

            float sumR = 0, sumG = 0, sumB = 0, sumA = 0, totalW = 0;
            foreach (sy; iy0 .. iy1 + 1)
            {
                const float wy = min(sy1, cast(float)(sy + 1)) - max(sy0, cast(float) sy);
                if (wy <= 0) continue;
                foreach (sx; ix0 .. ix1 + 1)
                {
                    const float wx = min(sx1, cast(float)(sx + 1)) - max(sx0, cast(float) sx);
                    if (wx <= 0) continue;
                    const float w = wx * wy;
                    const si = (cast(size_t) sy * sW + sx) * 4;
                    const float a = src[si + 3] / 255.0f;
                    sumR += src[si + 0] * a * w;
                    sumG += src[si + 1] * a * w;
                    sumB += src[si + 2] * a * w;
                    sumA += a * w;
                    totalW += w;
                }
            }
            const di = (cast(size_t) dy * dW + dx) * 4;
            if (totalW <= 0 || sumA <= 1e-5f)
            {
                dst[di .. di + 4] = 0;
            }
            else
            {
                const float invA = 1.0f / sumA;
                dst[di + 0] = cast(ubyte) clamp(sumR * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 1] = cast(ubyte) clamp(sumG * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 2] = cast(ubyte) clamp(sumB * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 3] = cast(ubyte) clamp((sumA / totalW) * 255.0f + 0.5f, 0.0f, 255.0f);
            }
        }
    }
}

/// Edge-directed gradient-aware upscaler (prefers interpolating along dominant edge orientation).
private void resampleEdgeDirected(const(ubyte)[] src, uint sW, uint sH, ubyte[] dst, uint dW, uint dH) @safe @nogc pure nothrow
{
    const float sxScale = cast(float) sW / dW;
    const float syScale = cast(float) sH / dH;
    foreach (dy; 0 .. dH)
    {
        const float fy = clamp((dy + 0.5f) * syScale - 0.5f, 0.0f, cast(float)(sH - 1));
        const int y0 = cast(int) fy;
        const int y1 = min(cast(int) sH - 1, y0 + 1);
        const float ty = fy - y0;
        foreach (dx; 0 .. dW)
        {
            const float fx = clamp((dx + 0.5f) * sxScale - 0.5f, 0.0f, cast(float)(sW - 1));
            const int x0 = cast(int) fx;
            const int x1 = min(cast(int) sW - 1, x0 + 1);
            const float tx = fx - x0;

            const i00 = (cast(size_t) y0 * sW + x0) * 4;
            const i10 = (cast(size_t) y0 * sW + x1) * 4;
            const i01 = (cast(size_t) y1 * sW + x0) * 4;
            const i11 = (cast(size_t) y1 * sW + x1) * 4;

            static float luma(const(ubyte)[] p, size_t idx) @safe @nogc pure nothrow
            {
                return 0.299f * p[idx] + 0.587f * p[idx + 1] + 0.114f * p[idx + 2];
            }

            const dDiag1 = fabs(luma(src, i00) - luma(src, i11));
            const dDiag2 = fabs(luma(src, i10) - luma(src, i01));
            // Weight sharpening toward the lower-contrast diagonal to keep diagonal edges crisp
            const float sharpness = 0.25f;
            float w00 = (1.0f - tx) * (1.0f - ty);
            float w10 = tx * (1.0f - ty);
            float w01 = (1.0f - tx) * ty;
            float w11 = tx * ty;
            if (dDiag1 + 8.0f < dDiag2)
            {
                w00 += sharpness * min(w10, w01);
                w11 += sharpness * min(w10, w01);
                w10 *= (1.0f - sharpness);
                w01 *= (1.0f - sharpness);
            }
            else if (dDiag2 + 8.0f < dDiag1)
            {
                w10 += sharpness * min(w00, w11);
                w01 += sharpness * min(w00, w11);
                w00 *= (1.0f - sharpness);
                w11 *= (1.0f - sharpness);
            }
            const float wSum = w00 + w10 + w01 + w11;
            const float invW = wSum > 0 ? 1.0f / wSum : 1.0f;
            w00 *= invW; w10 *= invW; w01 *= invW; w11 *= invW;

            const di = (cast(size_t) dy * dW + dx) * 4;
            foreach (c; 0 .. 4)
            {
                const float v = w00 * src[i00 + c] + w10 * src[i10 + c]
                              + w01 * src[i01 + c] + w11 * src[i11 + c];
                dst[di + c] = cast(ubyte) clamp(v + 0.5f, 0.0f, 255.0f);
            }
        }
    }
}

private float kernelRadius(ResampleAlgo algo) @safe @nogc pure nothrow
{
    switch (algo)
    {
    case ResampleAlgo.hermite: return 1.0f;
    case ResampleAlgo.mitchellNetravali:
    case ResampleAlgo.catmullRom:
    case ResampleAlgo.lanczos2: return 2.0f;
    case ResampleAlgo.lanczos3: return 3.0f;
    default: return 1.0f;
    }
}

private float evalKernel(float x, ResampleAlgo algo) @safe @nogc pure nothrow
{
    const float ax = fabs(x);
    switch (algo)
    {
    case ResampleAlgo.hermite:
        if (ax >= 1.0f) return 0.0f;
        return (2.0f * ax - 3.0f) * ax * ax + 1.0f;
    case ResampleAlgo.mitchellNetravali:
        // B = 1/3, C = 1/3
        if (ax < 1.0f)
            return ((7.0f * ax * ax * ax) - (12.0f * ax * ax) + 16.0f / 3.0f) / 6.0f;
        if (ax < 2.0f)
            return ((-7.0f / 3.0f * ax * ax * ax) + (12.0f * ax * ax) - (20.0f * ax) + 32.0f / 3.0f) / 6.0f;
        return 0.0f;
    case ResampleAlgo.catmullRom:
        // B = 0, C = 0.5
        if (ax < 1.0f)
            return 1.5f * ax * ax * ax - 2.5f * ax * ax + 1.0f;
        if (ax < 2.0f)
            return -0.5f * ax * ax * ax + 2.5f * ax * ax - 4.0f * ax + 2.0f;
        return 0.0f;
    case ResampleAlgo.lanczos2:
        if (ax < 1e-5f) return 1.0f;
        if (ax >= 2.0f) return 0.0f;
        {
            const float px = cast(float)(PI * ax);
            return (sin(px) / px) * (sin(px * 0.5f) / (px * 0.5f));
        }
    case ResampleAlgo.lanczos3:
        if (ax < 1e-5f) return 1.0f;
        if (ax >= 3.0f) return 0.0f;
        {
            const float px = cast(float)(PI * ax);
            return (sin(px) / px) * (sin(px / 3.0f) / (px / 3.0f));
        }
    default:
        return 0.0f;
    }
}

private struct TapSpan
{
    uint startSrc;
    uint tapStart;
    uint tapCount;
}

private struct TapTable
{
    TapSpan[] spans;
    int[] weightsQ14; // Fixed-point Q14 weights summing to 16384 per output texel
}

private struct ResampleScratch
{
    TapTable hTable;
    TapTable vTable;
    int[] tempPremul; // sH x dW x 4 in fixed-point
    int[] accumRow;   // dW x 4 accumulators for cache-coherent row-major vertical pass
}

private ResampleScratch* tlsResampleScratch() @trusted nothrow
{
    static ResampleScratch s;
    return &s;
}

private void buildTapTable(ref TapTable tbl, uint srcN, uint dstN, ResampleAlgo algo) @trusted nothrow
{
    tbl.spans.length = dstN;
    tbl.spans.assumeSafeAppend();
    tbl.weightsQ14.length = 0;
    tbl.weightsQ14.assumeSafeAppend();

    const float baseR = kernelRadius(algo);
    const float ratio = cast(float) srcN / dstN;
    const float filterScale = ratio > 1.0f ? 1.0f / ratio : 1.0f;
    const float radius = baseR * (ratio > 1.0f ? ratio : 1.0f);

    float[64] tmpStack;
    float[] tmpBuf;

    foreach (dstIdx; 0 .. dstN)
    {
        const float center = (dstIdx + 0.5f) * ratio - 0.5f;
        const int left = max(0, cast(int) floor(center - radius));
        const int right = min(cast(int) srcN - 1, cast(int) floor(center + radius) + 1);
        const uint count = cast(uint)(right - left + 1);

        float[] wSlice;
        if (count <= tmpStack.length)
            wSlice = tmpStack[0 .. count];
        else
        {
            if (tmpBuf.length < count)
                tmpBuf.length = count;
            wSlice = tmpBuf[0 .. count];
        }

        float wSum = 0;
        foreach (k; 0 .. count)
        {
            const float w = evalKernel((cast(int)(left + k) - center) * filterScale, algo);
            wSlice[k] = w;
            wSum += w;
        }

        const uint tapStart = cast(uint) tbl.weightsQ14.length;
        tbl.spans[dstIdx] = TapSpan(cast(uint) left, tapStart, count);
        const float scale = fabs(wSum) > 1e-6f ? (16384.0f / wSum) : 0.0f;
        int qSum = 0;
        foreach (k; 0 .. count)
        {
            const int q = cast(int)(wSlice[k] * scale + (wSlice[k] >= 0 ? 0.5f : -0.5f));
            tbl.weightsQ14 ~= q;
            qSum += q;
        }
        if (count > 0 && scale != 0.0f)
            tbl.weightsQ14[tapStart + count / 2] += (16384 - qSum);
    }
}

/// High-speed separable polyphase resampler: precomputed 1D Q14 tap tables,
/// row-major vertical accumulation, opaque fast path, and reusable TLS scratch buffers.
private void resampleSeparable(const(ubyte)[] src, uint sW, uint sH,
    ubyte[] dst, uint dW, uint dH, ResampleAlgo algo) @trusted
{
    auto scratch = tlsResampleScratch();
    buildTapTable(scratch.hTable, sW, dW, algo);
    buildTapTable(scratch.vTable, sH, dH, algo);

    const size_t tempLen = cast(size_t) sH * dW * 4;
    if (scratch.tempPremul.length < tempLen)
        scratch.tempPremul.length = tempLen;
    const size_t rowLen = cast(size_t) dW * 4;
    if (scratch.accumRow.length < rowLen)
        scratch.accumRow.length = rowLen;

    const size_t need = cast(size_t) sW * sH * 4;
    const bool opaque = isRgbaOpaque(src, need);

    const ubyte* sp = src.ptr;
    int* tp = scratch.tempPremul.ptr;
    const TapSpan* hSpans = scratch.hTable.spans.ptr;
    const int* hW = scratch.hTable.weightsQ14.ptr;

    // Horizontal pass (row-major on src, sequential writes to temp)
    foreach (sy; 0 .. sH)
    {
        const ubyte* sRow = sp + cast(size_t) sy * sW * 4;
        int* tRow = tp + cast(size_t) sy * dW * 4;
        foreach (dx; 0 .. dW)
        {
            const span = hSpans[dx];
            const int* weights = hW + span.tapStart;
            const ubyte* sBase = sRow + span.startSrc * 4;
            int ar = 0, ag = 0, ab = 0, aa = 0;

            if (opaque)
            {
                foreach (k; 0 .. span.tapCount)
                {
                    const int w = weights[k];
                    const ubyte* px = sBase + k * 4;
                    ar += px[0] * w;
                    ag += px[1] * w;
                    ab += px[2] * w;
                }
                int* outPx = tRow + dx * 4;
                outPx[0] = (ar + (1 << 13)) >> 14;
                outPx[1] = (ag + (1 << 13)) >> 14;
                outPx[2] = (ab + (1 << 13)) >> 14;
                outPx[3] = 255;
            }
            else
            {
                long lar = 0, lag = 0, lab = 0, laa = 0;
                foreach (k; 0 .. span.tapCount)
                {
                    const long w = weights[k];
                    const ubyte* px = sBase + k * 4;
                    const long aw = cast(long) px[3] * w;
                    lar += px[0] * aw;
                    lag += px[1] * aw;
                    lab += px[2] * aw;
                    laa += aw;
                }
                int* outPx = tRow + dx * 4;
                outPx[0] = cast(int)((lar + (1L << 13)) >> 14);
                outPx[1] = cast(int)((lag + (1L << 13)) >> 14);
                outPx[2] = cast(int)((lab + (1L << 13)) >> 14);
                outPx[3] = cast(int)((laa + (1L << 13)) >> 14);
            }
        }
    }

    // Vertical pass: ROW-MAJOR across dW for L1 cache locality!
    int* acc = scratch.accumRow.ptr;
    const TapSpan* vSpans = scratch.vTable.spans.ptr;
    const int* vW = scratch.vTable.weightsQ14.ptr;
    ubyte* dp = dst.ptr;

    foreach (dy; 0 .. dH)
    {
        const span = vSpans[dy];
        const int* weights = vW + span.tapStart;
        acc[0 .. rowLen] = 0;

        foreach (k; 0 .. span.tapCount)
        {
            const int w = weights[k];
            const int* tRow = tp + cast(size_t)(span.startSrc + k) * rowLen;
            if (opaque)
            {
                for (size_t idx = 0; idx < rowLen; idx += 4)
                {
                    acc[idx + 0] += tRow[idx + 0] * w;
                    acc[idx + 1] += tRow[idx + 1] * w;
                    acc[idx + 2] += tRow[idx + 2] * w;
                }
            }
            else
            {
                foreach (idx; 0 .. rowLen)
                    acc[idx] += tRow[idx] * w;
            }
        }

        ubyte* dRow = dp + cast(size_t) dy * rowLen;
        if (opaque)
        {
            for (size_t idx = 0; idx < rowLen; idx += 4)
            {
                const int rr = (acc[idx + 0] + (1 << 13)) >> 14;
                const int gg = (acc[idx + 1] + (1 << 13)) >> 14;
                const int bb = (acc[idx + 2] + (1 << 13)) >> 14;
                dRow[idx + 0] = cast(ubyte) clamp(rr, 0, 255);
                dRow[idx + 1] = cast(ubyte) clamp(gg, 0, 255);
                dRow[idx + 2] = cast(ubyte) clamp(bb, 0, 255);
                dRow[idx + 3] = 255;
            }
        }
        else
        {
            for (size_t idx = 0; idx < rowLen; idx += 4)
            {
                const int aa = (acc[idx + 3] + (1 << 13)) >> 14;
                if (aa <= 0)
                {
                    dRow[idx .. idx + 4] = 0;
                }
                else
                {
                    const int ca = clamp(aa, 0, 255);
                    const int rr = (((acc[idx + 0] + (1 << 13)) >> 14) + (ca >> 1)) / ca;
                    const int gg = (((acc[idx + 1] + (1 << 13)) >> 14) + (ca >> 1)) / ca;
                    const int bb = (((acc[idx + 2] + (1 << 13)) >> 14) + (ca >> 1)) / ca;
                    dRow[idx + 0] = cast(ubyte) clamp(rr, 0, 255);
                    dRow[idx + 1] = cast(ubyte) clamp(gg, 0, 255);
                    dRow[idx + 2] = cast(ubyte) clamp(bb, 0, 255);
                    dRow[idx + 3] = cast(ubyte) ca;
                }
            }
        }
    }
}

unittest
{
    ubyte[] src = new ubyte[64 * 64 * 4];
    foreach (y; 0 .. 64)
        foreach (x; 0 .. 64)
        {
            const i = (y * 64 + x) * 4;
            src[i + 0] = cast(ubyte)(x * 4);
            src[i + 1] = cast(ubyte)(y * 4);
            src[i + 2] = 180;
            src[i + 3] = 255;
        }
    ubyte[] dst;
    foreach (algo; [
        ResampleAlgo.nearest,
        ResampleAlgo.boxArea,
        ResampleAlgo.bilinear,
        ResampleAlgo.hermite,
        ResampleAlgo.mitchellNetravali,
        ResampleAlgo.catmullRom,
        ResampleAlgo.lanczos2,
        ResampleAlgo.lanczos3,
    ])
    {
        resampleRgba8(src, 64, 64, dst, 24, 24, algo);
        assert(dst.length == 24 * 24 * 4);
        assert(dst[((12 * 24) + 12) * 4 + 3] == 255);
    }

    resampleRgba8(src, 64, 64, dst, 96, 96, ResampleAlgo.edgeDirected);
    assert(dst.length == 96 * 96 * 4);

    ResampleProfiler prof;
    const tight = prof.selectAlgorithm(256, 256, 64, 64,
        ResampleContext(16.0f, 13.0f, 1.5f, true, true));
    const relaxed = prof.selectAlgorithm(256, 256, 64, 64,
        ResampleContext(16.0f, 2.0f, 14.0f, false, true));
    assert(relaxed >= tight);
    // Interactive scrolling must NEVER degrade to blocky nearest-neighbor unless pixelArt is set
    assert(tight >= ResampleAlgo.boxArea);
    const extremeTight = prof.selectAlgorithm(160, 96, 400, 160,
        ResampleContext(16.0f, 15.9f, 0.05f, true, true, false));
    assert(extremeTight == ResampleAlgo.bilinear);
    assert(prof.exportKdl().length > 50);

    // Semi-transparent RGBA premultiplied resampling check (alpha=128 stays ~128 without dark fringe)
    ubyte[] alphaSrc = new ubyte[32 * 32 * 4];
    foreach (y; 0 .. 32)
        foreach (x; 0 .. 32)
        {
            const i = (y * 32 + x) * 4;
            alphaSrc[i + 0] = 240;
            alphaSrc[i + 1] = 160;
            alphaSrc[i + 2] = 80;
            alphaSrc[i + 3] = 128;
        }
    ubyte[] alphaDst;
    resampleRgba8(alphaSrc, 32, 32, alphaDst, 48, 48, ResampleAlgo.lanczos3);
    const mid = (24 * 48 + 24) * 4;
    assert(alphaDst[mid + 0] >= 235 && alphaDst[mid + 0] <= 245);
    assert(alphaDst[mid + 3] >= 125 && alphaDst[mid + 3] <= 131);

    // ImageFit placement modes preserve aspect ratio cleanly
    const pContain = computeImagePlacement(0, 0, 200, 100, 100, 100, ImageFit.contain);
    assert(pContain.drawW == 100 && pContain.drawH == 100 && pContain.drawX == 50);
    const pCover = computeImagePlacement(0, 0, 200, 100, 100, 100, ImageFit.cover);
    assert(pCover.drawW == 200 && pCover.drawH == 200 && pCover.clipToDst);
    const pTile = computeImagePlacement(10, 20, 400, 160, 256, 128, ImageFit.tile);
    assert(pTile.tiled && pTile.drawW == 256 && pTile.drawH == 128);
}
