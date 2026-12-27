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
        pixels.length = cast(size_t) w * h * 4;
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
                    if (cmd.hasGradient)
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
                    const c2 = cmd.hasGradient ? mapC2(cmd) : cmd.color2;
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        c1.r, c1.g, c1.b, c1.a,
                        cmd.hasGradient, c2.r, c2.g, c2.b, c2.a, cmd.gradAngleDeg);
                }
                break;
            case DrawOp.FillCircle:
                {
                    const c1 = mapC1(cmd);
                    fillCircleRaster(surf, cmd.x, cmd.y, cmd.param, c1.r, c1.g, c1.b, c1.a);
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
                    fillRectRaster(surf, cmd.x, cmd.y - cmd.fontSize, tw, cmd.fontSize * 0.15f,
                        c1.r, c1.g, c1.b, c1.a);
                }
                break;
            case DrawOp.ClipPush:
                pushClip(cast(int) cmd.x, cast(int) cmd.y,
                    cast(int)(cmd.x + cmd.w), cast(int)(cmd.y + cmd.h));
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
        pixels.length = 0;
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

    private void pushClip(int x0, int y0, int x1, int y1) @safe @nogc nothrow
    {
        if (clipDepth >= clipStack.length)
            return;
        if (clipDepth == 0)
        {
            clipStack[clipDepth++] = RasterClip(
                clamp(x0, 0, cast(int) width),
                clamp(y0, 0, cast(int) height),
                clamp(x1, 0, cast(int) width),
                clamp(y1, 0, cast(int) height));
            return;
        }
        const p = clipStack[clipDepth - 1];
        clipStack[clipDepth++] = RasterClip(
            max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1));
    }
}
