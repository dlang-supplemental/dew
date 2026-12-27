/// CPU display-list rasterizer for tests / headless CI backed by `dew.raster` & `dew.cache`.
module dew.backend.software;

import dew.backend.iface;
import dew.cache;
import dew.display_list;
import dew.raster;
import dew.render_policy;
import dew.resample : ImageFit, ResampleContext;
import dew.screenshot : ScreenshotBackend;
import std.algorithm : clamp, max, min;

/// RGBA8 framebuffer filled from the display list via `dew.raster` (rounded rects,
/// gradients, active-edge paths, cached/tiled images, clip stack).
final class SoftwareBackend : RenderBackend, ScreenshotBackend
{
    ubyte[] pixels;
    uint width, height;
    size_t frameCount;

    private RasterClip[32] clipStack;
    private size_t clipDepth;
    private RasterPath path;
    private ResampledImageCache imageCache;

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

        auto surf = PixelSurface(pixels.ptr, width, height, width * 4, false, clipStack[0]);
        if (list.hasClearColor)
            clearSurface(surf, list.clearColor.r, list.clearColor.g, list.clearColor.b, list.clearColor.a);
        else
            clearSurface(surf, 40, 40, 44, 255);

        ResampleContext rctx;
        rctx.preferCrispEdges = true;

        foreach (ref cmd; list.cmds)
        {
            surf.clip = clipDepth ? clipStack[clipDepth - 1] : RasterClip(0, 0, cast(int) width, cast(int) height);
            final switch (cmd.op)
            {
            case DrawOp.FillRect:
                if (cmd.hasGradient)
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, 0,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                        true, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                else
                    fillRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h,
                        cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.StrokeRect:
                strokeRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius,
                    cmd.param > 0 ? cmd.param : 1,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                    cmd.hasGradient, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                break;
            case DrawOp.FillRoundedRect:
                fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a,
                    cmd.hasGradient, cmd.color2.r, cmd.color2.g, cmd.color2.b, cmd.color2.a, cmd.gradAngleDeg);
                break;
            case DrawOp.FillCircle:
                fillCircleRaster(surf, cmd.x, cmd.y, cmd.param,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.StrokeCircle:
                strokeCircleRaster(surf, cmd.x, cmd.y, cmd.w, cmd.param > 0 ? cmd.param : 1,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.Line:
                strokeLineRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param > 0 ? cmd.param : 1,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a, cmd.roundCap);
                break;
            case DrawOp.TextRun:
                auto tw = cmd.text.length * cmd.fontSize * 0.5f;
                fillRectRaster(surf, cmd.x, cmd.y - cmd.fontSize, tw, cmd.fontSize * 0.15f,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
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
                path.fill(surf, cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a);
                break;
            case DrawOp.PathStroke:
                path.stroke(surf, cmd.param > 0 ? cmd.param : 1,
                    cmd.color.r, cmd.color.g, cmd.color.b, cmd.color.a, cmd.roundCap);
                break;
            case DrawOp.ImageBlit:
                blitImageSurface(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.srcW, cmd.srcH,
                    cmd.pixels, cmd.alpha, cmd.imageFit, cmd.imageAlignX, cmd.imageAlignY,
                    cmd.imageTileScale, cmd.cornerRadius, &imageCache, rctx);
                break;
            case DrawOp.GlassRegion:
                {
                    const ubyte effA = cast(ubyte)(cmd.color.a * clamp(cmd.c1y, 0.12f, 0.9f));
                    fillRoundedRectRaster(surf, cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                        cmd.color.r, cmd.color.g, cmd.color.b, effA);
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
