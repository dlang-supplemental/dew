/// CPU display-list rasterizer for tests / headless CI backed by `dew.raster` & `dew.cache`.
module dew.backend.software;

import dew.backend.iface;
import dew.cache;
import dew.color : ColorManagedImageCache, ColorPipeline, RgbColorProfile;
import dew.display_list;
import dew.raster;
import dew.render_policy;
import dew.resample : ImageFit, ResampleContext;
import dew.screenshot : ScreenshotBackend;
import std.algorithm : clamp, max, min;

/// RGBA8 framebuffer filled from the display list via `dew.raster` (rounded rects,
/// gradients, active-edge paths, cached/tiled images, clip stack, color management).
final class SoftwareBackend : RenderBackend, ScreenshotBackend
{
    ubyte[] pixels;
    uint width, height;
    size_t pixelCapacity;
    private ubyte[] pixelStorage;
    size_t frameCount;
    RgbColorProfile displayProfile = RgbColorProfile.srgb();
    bool osManagesSdrToPanel = false;

    private RasterClip[32] clipStack;
    private size_t clipDepth;
    private RasterPath path;
    private ResampledImageCache imageCache;
    private ColorManagedImageCache imageColorCache;

    this(uint w = 800, uint h = 600) @safe
    {
        resize(w, h);
    }

    override void resize(uint w, uint h) @safe
    {
        width = w;
        height = h;
        const size_t need = cast(size_t) w * h * 4;
        if (need > pixelCapacity)
        {
            pixelCapacity = need;
            pixelStorage.length = need;
        }
        pixels = pixelStorage[0 .. need];
        pixels[] = 0;
        clipDepth = 0;
        path.begin();
    }

    override void present(ref DisplayList list, uint w, uint h) @trusted
    {
        if (w != width || h != height)
            resize(w, h);
        clipDepth = 0;
        path.begin();
        pushClip(0, 0, cast(int) width, cast(int) height);

        const ColorPipeline pipe = ColorPipeline.resolve(
            list.renderPolicy.color, displayProfile, osManagesSdrToPanel, false);

        auto surf = PixelSurface(pixels.ptr, width, height, width * 4, false, clipStack[0]);
        const ColorRgba bgRaw = list.hasClearColor ? list.clearColor : ColorRgba(40, 40, 44, 255);
        const ColorRgba bg = pipe.mapRgba8(bgRaw);
        clearSurface(surf, bg.r, bg.g, bg.b, bg.a);

        ResampleContext rctx;
        rctx.preferCrispEdges = true;

        ColorRgba mapC1(const ref DrawCmd cmd) @safe @nogc pure nothrow
        {
            return cmd.hasWideColor
                ? pipe.mapToRgba8(cmd.wideColor, cmd.gamutMapping)
                : pipe.mapRgba8(cmd.color, cmd.srcColorSpace, cmd.gamutMapping);
        }
        ColorRgba mapC2(const ref DrawCmd cmd) @safe @nogc pure nothrow
        {
            return cmd.hasWideColor
                ? pipe.mapToRgba8(cmd.wideColor2, cmd.gamutMapping)
                : pipe.mapRgba8(cmd.color2, cmd.srcColorSpace, cmd.gamutMapping);
        }

        foreach (ref cmd; list.cmds)
        {
            surf.clip = clipDepth ? clipStack[clipDepth - 1] : RasterClip(0, 0, cast(int) width, cast(int) height);
            final switch (cmd.op)
            {
            case DrawOp.FillRect:
                {
                    const c1 = mapC1(cmd);
                    if (cmd.isRadial)
                    {
                        const c2 = mapC2(cmd);
                        fillRadialRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, 0,
                            cmd.radialCenterX, cmd.radialCenterY, cmd.radialRadius, cmd.radialScaleY,
                            c1.r, c1.g, c1.b, c1.a,
                            c2.r, c2.g, c2.b, c2.a);
                    }
                    else if (cmd.hasGradient)
                    {
                        const c2 = mapC2(cmd);
                        fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, 0,
                            c1.r, c1.g, c1.b, c1.a,
                            true, c2.r, c2.g, c2.b, c2.a, cmd.gradAngleDeg);
                    }
                    else
                        fillRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, c1.r, c1.g, c1.b, c1.a);
                }
                break;
            case DrawOp.StrokeRect:
                {
                    const c1 = mapC1(cmd);
                    const c2 = cmd.hasGradient ? mapC2(cmd) : cmd.color2;
                    strokeRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius,
                        cmd.param > 0 ? cmd.param : 1,
                        c1.r, c1.g, c1.b, c1.a,
                        cmd.hasGradient, c2.r, c2.g, c2.b, c2.a, cmd.gradAngleDeg);
                }
                break;
            case DrawOp.FillRoundedRect:
                {
                    const c1 = mapC1(cmd);
                    if (cmd.blurStdDev > 0.0f)
                    {
                        fillBlurredRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                            cmd.blurStdDev, c1.r, c1.g, c1.b, c1.a);
                    }
                    else if (cmd.isRadial)
                    {
                        const c2 = mapC2(cmd);
                        fillRadialRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                            cmd.radialCenterX, cmd.radialCenterY, cmd.radialRadius, cmd.radialScaleY,
                            c1.r, c1.g, c1.b, c1.a,
                            c2.r, c2.g, c2.b, c2.a);
                    }
                    else
                    {
                        const c2 = cmd.hasGradient ? mapC2(cmd) : cmd.color2;
                        fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                            c1.r, c1.g, c1.b, c1.a,
                            cmd.hasGradient, c2.r, c2.g, c2.b, c2.a, cmd.gradAngleDeg);
                    }
                }
                break;
            case DrawOp.FillCircle:
                {
                    const c1 = mapC1(cmd);
                    if (cmd.isRadial)
                    {
                        const c2 = mapC2(cmd);
                        fillRadialCircleRaster(surf, cmd.x, cmd.y, cmd.param,
                            cmd.radialCenterX, cmd.radialCenterY, cmd.radialRadius, cmd.radialScaleY,
                            c1.r, c1.g, c1.b, c1.a,
                            c2.r, c2.g, c2.b, c2.a);
                    }
                    else
                    {
                        fillCircleRaster(surf, cmd.x, cmd.y, cmd.param, c1.r, c1.g, c1.b, c1.a);
                    }
                }
                break;
            case DrawOp.StrokeCircle:
                {
                    const c1 = mapC1(cmd);
                    strokeCircleRaster(surf, cmd.x, cmd.y, cmd.w, cmd.param > 0 ? cmd.param : 1,
                        c1.r, c1.g, c1.b, c1.a);
                }
                break;
            case DrawOp.Line:
                {
                    const c1 = mapC1(cmd);
                    strokeLineRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, max(1.0f, cmd.param),
                        c1.r, c1.g, c1.b, c1.a, cmd.roundCap);
                }
                break;
            case DrawOp.TextRun:
                {
                    const c1 = mapC1(cmd);
                    auto tw = cmd.text.length * cmd.fontSize * 0.5f;
                    // `cmd.y` is the baseline. Center the stand-in bar on the optical
                    // middle of the glyphs (about 0.35em above the baseline), matching
                    // the baseline formula controls use for vertical centering.
                    const barH = cmd.fontSize * 0.15f;
                    const barY = cmd.y - cmd.fontSize * 0.35f - barH * 0.5f;
                    fillRectRaster(surf, cmd.x, barY, tw, barH,
                        c1.r, c1.g, c1.b, c1.a);
                }
                break;
            case DrawOp.ClipPush:
                pushClip(cast(int) cmd.x, cast(int) cmd.y,
                    cast(int)(cmd.x + cmd.w), cast(int)(cmd.y + cmd.h),
                    cmd.cornerRadius, cmd.x, cmd.y, cmd.w, cmd.h);
                break;
            case DrawOp.ClipPop:
                if (clipDepth > 1)
                    clipDepth--;
                break;
            case DrawOp.PathBegin:
                path.begin();
                break;
            case DrawOp.PathMoveTo:
                path.moveTo(cmd.x, cmd.y);
                break;
            case DrawOp.PathLineTo:
                path.lineTo(cmd.x, cmd.y);
                break;
            case DrawOp.PathQuadTo:
                path.quadTo(cmd.c1x, cmd.c1y, cmd.x, cmd.y);
                break;
            case DrawOp.PathCubicTo:
                path.cubicTo(cmd.c1x, cmd.c1y, cmd.c2x, cmd.c2y, cmd.x, cmd.y);
                break;
            case DrawOp.PathClose:
                path.close();
                break;
            case DrawOp.PathFill:
                {
                    const c1 = mapC1(cmd);
                    path.fill(surf, c1.r, c1.g, c1.b, c1.a);
                }
                break;
            case DrawOp.PathStroke:
                {
                    const c1 = mapC1(cmd);
                    path.stroke(surf, cmd.param > 0 ? cmd.param : 1, c1.r, c1.g, c1.b, c1.a, cmd.roundCap);
                }
                break;
            case DrawOp.ImageBlit:
                {
                    const mappedPx = imageColorCache.transformRgba8(
                        cmd.pixels, cmd.srcW, cmd.srcH, pipe, cmd.srcColorSpace, cmd.gamutMapping);
                    blitImageSurface(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.srcW, cmd.srcH,
                        mappedPx, cmd.alpha, cmd.imageFit, cmd.imageAlignX, cmd.imageAlignY,
                        cmd.imageTileScale, cmd.cornerRadius, &imageCache, rctx);
                }
                break;
            case DrawOp.GlassRegion:
                {
                    const c1 = mapC1(cmd);
                    const ubyte effA = cast(ubyte)(c1.a * clamp(cmd.c1y, 0.12f, 0.9f));
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        c1.r, c1.g, c1.b, effA);
                }
                break;
            }
        }
        frameCount++;
    }

    override void shutdown() @safe
    {
        pixels = null;
        pixelStorage = null;
        pixelCapacity = 0;
        imageCache.clear();
        imageColorCache.clear();
    }

    override bool captureRgba(out ubyte[] rgba, out uint w, out uint h) @safe
    {
        if (!pixels.length || width == 0 || height == 0)
            return false;
        rgba = pixels.dup;
        w = width;
        h = height;
        return true;
    }

    private void pushClip(int x0, int y0, int x1, int y1,
        float radius = 0.0f, float rx = 0, float ry = 0, float rw = 0, float rh = 0) @safe @nogc nothrow
    {
        if (clipDepth >= clipStack.length)
            return;
        if (clipDepth == 0)
        {
            const bool hasR = radius > 0.5f && rw > 0 && rh > 0;
            clipStack[clipDepth++] = RasterClip(
                clamp(x0, 0, cast(int) width),
                clamp(y0, 0, cast(int) height),
                clamp(x1, 0, cast(int) width),
                clamp(y1, 0, cast(int) height),
                hasR, rx, ry, rw, rh, hasR ? radius : 0.0f);
            return;
        }
        const p = clipStack[clipDepth - 1];
        const bool hasR = radius > 0.5f && rw > 0 && rh > 0;
        if (hasR)
        {
            clipStack[clipDepth++] = RasterClip(
                max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1),
                true, rx, ry, rw, rh, radius);
        }
        else
        {
            clipStack[clipDepth++] = RasterClip(
                max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1),
                p.hasRoundedRect, p.rx, p.ry, p.rw, p.rh, p.rRadius);
        }
    }
}

unittest
{
    auto backend = new SoftwareBackend(80, 80);
    DisplayList list;
    list.clearColor = ColorRgba.rgb(12, 14, 18);
    list.hasClearColor = true;
    list.clipPushRounded(10, 10, 60, 60, 18);
    list.fillRect(0, 0, 80, 80, ColorRgba.rgb(220, 60, 80));
    list.fillRadialRect(10, 10, 60, 60, 40, 40, 22,
        ColorRgba.rgba(255, 255, 255, 200), ColorRgba.rgba(255, 255, 255, 0));
    list.clipPop();
    list.fillBlurredRoundedRect(20, 20, 40, 40, 8, 5.0f, ColorRgba.rgba(0, 0, 0, 120));
    backend.present(list, 80, 80);
    // Outer corner of rounded clip stays at background color.
    assert(backend.pixels[(10 * 80 + 10) * 4 + 0] == 12);
    // Center is brightly lit by radial highlight minus soft shadow.
    assert(backend.pixels[(40 * 80 + 40) * 4 + 0] > 100);
}

unittest
{
    auto backend = new SoftwareBackend(64, 64);
    DisplayList list;
    list.clearColor = ColorRgba.rgb(8, 8, 10);
    list.hasClearColor = true;
    // Baseline at y=40, 20px type. The stand-in bar sits on the optical center,
    // about 7px above the baseline, not at the top of the em square.
    list.textRun(8, 40, 20, false, "Hi", ColorRgba.rgb(240, 240, 244));
    backend.present(list, 64, 64);
    const optical = (33 * 64 + 12) * 4;
    const emTop = (21 * 64 + 12) * 4;
    assert(backend.pixels[optical] > 180);
    assert(backend.pixels[emTop] < 20);
}
