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

/// Performance context passed to `ResampleProfiler.selectAlgorithm`.
struct ResampleContext
{
    float targetFrameBudgetMs = 16.0f;
    float recentFrameMs = 4.0f;
    float remainingBudgetMs = 8.0f;
    bool isScrollingOrAnimating = false;
    bool preferCrispEdges = true;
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
    ResampleAlgo selectAlgorithm(uint srcW, uint srcH, uint dstW, uint dstH,
        ResampleContext ctx = ResampleContext.init) const @safe @nogc pure nothrow
    {
        if (srcW == dstW && srcH == dstH)
            return ResampleAlgo.nearest;
        const bool isDown = (dstW < srcW || dstH < srcH);
        float budget = ctx.remainingBudgetMs;
        if (ctx.isScrollingOrAnimating)
            budget = min(budget, max(0.75f, (ctx.targetFrameBudgetMs - max(ewmaFrameMs, ctx.recentFrameMs)) * 0.45f));
        if (budget <= 0.1f)
            return ResampleAlgo.nearest;

        ResampleAlgo best = isDown ? ResampleAlgo.boxArea : ResampleAlgo.bilinear;
        float bestQuality = -1.0f;
        foreach (ref prof; profiles)
        {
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

private void resampleBilinear(const(ubyte)[] src, uint sW, uint sH, ubyte[] dst, uint dW, uint dH) @safe @nogc pure nothrow
{
    const float sxScale = cast(float) sW / dW;
    const float syScale = cast(float) sH / dH;
    foreach (dy; 0 .. dH)
    {
        const float fy = clamp((dy + 0.5f) * syScale - 0.5f, 0.0f, cast(float)(sH - 1));
        const uint y0 = cast(uint) fy;
        const uint y1 = min(sH - 1, y0 + 1);
        const float ty = fy - y0;
        const float ity = 1.0f - ty;
        foreach (dx; 0 .. dW)
        {
            const float fx = clamp((dx + 0.5f) * sxScale - 0.5f, 0.0f, cast(float)(sW - 1));
            const uint x0 = cast(uint) fx;
            const uint x1 = min(sW - 1, x0 + 1);
            const float tx = fx - x0;
            const float itx = 1.0f - tx;

            const w00 = itx * ity;
            const w10 = tx * ity;
            const w01 = itx * ty;
            const w11 = tx * ty;

            const i00 = (cast(size_t) y0 * sW + x0) * 4;
            const i10 = (cast(size_t) y0 * sW + x1) * 4;
            const i01 = (cast(size_t) y1 * sW + x0) * 4;
            const i11 = (cast(size_t) y1 * sW + x1) * 4;
            const di = (cast(size_t) dy * dW + dx) * 4;

            // Premultiplied alpha interpolation prevents dark fringes on transparent edges
            const float a00 = src[i00 + 3] / 255.0f;
            const float a10 = src[i10 + 3] / 255.0f;
            const float a01 = src[i01 + 3] / 255.0f;
            const float a11 = src[i11 + 3] / 255.0f;
            const float a = w00 * a00 + w10 * a10 + w01 * a01 + w11 * a11;

            if (a <= 1e-5f)
            {
                dst[di .. di + 4] = 0;
            }
            else
            {
                const float invA = 1.0f / a;
                foreach (c; 0 .. 3)
                {
                    const float p = w00 * src[i00 + c] * a00
                                  + w10 * src[i10 + c] * a10
                                  + w01 * src[i01 + c] * a01
                                  + w11 * src[i11 + c] * a11;
                    dst[di + c] = cast(ubyte) clamp(p * invA + 0.5f, 0.0f, 255.0f);
                }
                dst[di + 3] = cast(ubyte) clamp(a * 255.0f + 0.5f, 0.0f, 255.0f);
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

private void resampleSeparable(const(ubyte)[] src, uint sW, uint sH,
    ubyte[] dst, uint dW, uint dH, ResampleAlgo algo) @safe
{
    const float baseR = kernelRadius(algo);
    // Horizontal pass into premultiplied float RGBA buffer (sH x dW x 4)
    float[] temp = new float[cast(size_t) sH * dW * 4];
    const float xRatio = cast(float) sW / dW;
    const float xFilterScale = xRatio > 1.0f ? 1.0f / xRatio : 1.0f;
    const float rx = baseR * (xRatio > 1.0f ? xRatio : 1.0f);

    foreach (dx; 0 .. dW)
    {
        const float center = (dx + 0.5f) * xRatio - 0.5f;
        const int left = max(0, cast(int) floor(center - rx));
        const int right = min(cast(int) sW - 1, cast(int) floor(center + rx) + 1);
        float wSum = 0;
        foreach (sx; left .. right + 1)
            wSum += evalKernel((sx - center) * xFilterScale, algo);
        const float invW = fabs(wSum) > 1e-6f ? 1.0f / wSum : 1.0f;

        foreach (sy; 0 .. sH)
        {
            float r = 0, g = 0, b = 0, a = 0;
            foreach (sx; left .. right + 1)
            {
                const float w = evalKernel((sx - center) * xFilterScale, algo) * invW;
                const si = (cast(size_t) sy * sW + sx) * 4;
                const float pa = src[si + 3] / 255.0f;
                r += src[si + 0] * pa * w;
                g += src[si + 1] * pa * w;
                b += src[si + 2] * pa * w;
                a += pa * w;
            }
            const ti = (cast(size_t) sy * dW + dx) * 4;
            temp[ti + 0] = r;
            temp[ti + 1] = g;
            temp[ti + 2] = b;
            temp[ti + 3] = a;
        }
    }

    // Vertical pass into final RGBA8 dst
    const float yRatio = cast(float) sH / dH;
    const float yFilterScale = yRatio > 1.0f ? 1.0f / yRatio : 1.0f;
    const float ry = baseR * (yRatio > 1.0f ? yRatio : 1.0f);

    foreach (dy; 0 .. dH)
    {
        const float center = (dy + 0.5f) * yRatio - 0.5f;
        const int top = max(0, cast(int) floor(center - ry));
        const int bot = min(cast(int) sH - 1, cast(int) floor(center + ry) + 1);
        float wSum = 0;
        foreach (sy; top .. bot + 1)
            wSum += evalKernel((sy - center) * yFilterScale, algo);
        const float invW = fabs(wSum) > 1e-6f ? 1.0f / wSum : 1.0f;

        foreach (dx; 0 .. dW)
        {
            float r = 0, g = 0, b = 0, a = 0;
            foreach (sy; top .. bot + 1)
            {
                const float w = evalKernel((sy - center) * yFilterScale, algo) * invW;
                const ti = (cast(size_t) sy * dW + dx) * 4;
                r += temp[ti + 0] * w;
                g += temp[ti + 1] * w;
                b += temp[ti + 2] * w;
                a += temp[ti + 3] * w;
            }
            const di = (cast(size_t) dy * dW + dx) * 4;
            const float ca = clamp(a, 0.0f, 1.0f);
            if (ca <= 1e-5f)
            {
                dst[di .. di + 4] = 0;
            }
            else
            {
                const float invA = 1.0f / ca;
                dst[di + 0] = cast(ubyte) clamp(r * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 1] = cast(ubyte) clamp(g * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 2] = cast(ubyte) clamp(b * invA + 0.5f, 0.0f, 255.0f);
                dst[di + 3] = cast(ubyte) clamp(ca * 255.0f + 0.5f, 0.0f, 255.0f);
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
    assert(prof.exportKdl().length > 50);
}
