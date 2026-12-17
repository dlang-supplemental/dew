/// CPU display-list rasterizer for tests / headless CI.
module dew.backend.software;

import dew.backend.iface;
import dew.display_list;
import dew.resample : resampleAuto, ResampleContext;
import dew.screenshot : ScreenshotBackend;
import std.algorithm : clamp, max, min;
import std.math : sqrt;

/// RGBA8 framebuffer filled from the display list (rects + stub glyphs + clip stack).
final class SoftwareBackend : RenderBackend, ScreenshotBackend
{
    ubyte[] pixels;
    uint width, height;
    size_t frameCount;

    private struct ClipRect
    {
        int x0, y0, x1, y1;
    }

    private ClipRect[32] clipStack;
    private size_t clipDepth;

    private struct PathPt
    {
        float x, y;
        bool move;
    }

    private PathPt[2048] pathPts;
    private size_t pathLen;
    private float curX = 0, curY = 0;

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
        pathLen = 0;
    }

    override void present(ref DisplayList list, uint w, uint h) @safe
    {
        if (w != width || h != height)
            resize(w, h);
        clipDepth = 0;
        pathLen = 0;
        pushClip(0, 0, cast(int) width, cast(int) height);
        // Clear to dark gray
        foreach (i; 0 .. pixels.length / 4)
        {
            pixels[i * 4 + 0] = 40;
            pixels[i * 4 + 1] = 40;
            pixels[i * 4 + 2] = 44;
            pixels[i * 4 + 3] = 255;
        }
        foreach (ref cmd; list.cmds)
        {
            final switch (cmd.op)
            {
            case DrawOp.FillRect:
                fillRect(cmd.x, cmd.y, cmd.w, cmd.h, effectiveCmdColor(cmd));
                break;
            case DrawOp.StrokeRect:
                strokeRect(cmd.x, cmd.y, cmd.w, cmd.h, effectiveCmdColor(cmd));
                break;
            case DrawOp.FillRoundedRect:
                fillRect(cmd.x, cmd.y, cmd.w, cmd.h, effectiveCmdColor(cmd));
                break;
            case DrawOp.FillCircle:
                fillCircle(cmd.x, cmd.y, cmd.param, cmd.color);
                break;
            case DrawOp.StrokeCircle:
                strokeCircleApprox(cmd.x, cmd.y, cmd.w, cmd.color);
                break;
            case DrawOp.Line:
                drawLineApprox(cmd.x, cmd.y, cmd.w, cmd.h, cmd.color);
                break;
            case DrawOp.TextRun:
                auto tw = cmd.text.length * cmd.fontSize * 0.5f;
                fillRect(cmd.x, cmd.y - cmd.fontSize, tw, cmd.fontSize * 0.15f, cmd.color);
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
                pathLen = 0;
                curX = 0; curY = 0;
                break;
            case DrawOp.PathMoveTo:
                if (pathLen < pathPts.length)
                    pathPts[pathLen++] = PathPt(cmd.x, cmd.y, true);
                curX = cmd.x; curY = cmd.y;
                break;
            case DrawOp.PathLineTo:
                if (pathLen < pathPts.length)
                    pathPts[pathLen++] = PathPt(cmd.x, cmd.y, false);
                curX = cmd.x; curY = cmd.y;
                break;
            case DrawOp.PathQuadTo:
                {
                    const x0 = curX, y0 = curY;
                    enum segs = 24;
                    foreach (s; 1 .. segs + 1)
                    {
                        const t = cast(float) s / segs;
                        const it = 1.0f - t;
                        const px = it * it * x0 + 2 * it * t * cmd.c1x + t * t * cmd.x;
                        const py = it * it * y0 + 2 * it * t * cmd.c1y + t * t * cmd.y;
                        if (pathLen < pathPts.length)
                            pathPts[pathLen++] = PathPt(px, py, false);
                    }
                    curX = cmd.x; curY = cmd.y;
                }
                break;
            case DrawOp.PathCubicTo:
                {
                    const x0 = curX, y0 = curY;
                    enum segs = 28;
                    foreach (s; 1 .. segs + 1)
                    {
                        const t = cast(float) s / segs;
                        const it = 1.0f - t;
                        const px = it * it * it * x0 + 3 * it * it * t * cmd.c1x + 3 * it * t * t * cmd.c2x + t * t * t * cmd.x;
                        const py = it * it * it * y0 + 3 * it * it * t * cmd.c1y + 3 * it * t * t * cmd.c2y + t * t * t * cmd.y;
                        if (pathLen < pathPts.length)
                            pathPts[pathLen++] = PathPt(px, py, false);
                    }
                    curX = cmd.x; curY = cmd.y;
                }
                break;
            case DrawOp.PathClose:
                break;
            case DrawOp.PathFill:
            case DrawOp.PathStroke:
                strokePathApprox(cmd.color);
                break;
            case DrawOp.ImageBlit:
                blitImage(cmd.x, cmd.y, cmd.w, cmd.h, cmd.srcW, cmd.srcH, cmd.pixels, cmd.alpha);
                break;
            }
        }
        frameCount++;
    }

    override void shutdown() @safe
    {
        pixels.length = 0;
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

    private static ColorRgba effectiveCmdColor(const ref DrawCmd cmd) @safe @nogc pure nothrow
    {
        if (!cmd.hasGradient)
            return cmd.color;
        return ColorRgba(
            cast(ubyte)((cast(uint) cmd.color.r + cmd.color2.r) / 2),
            cast(ubyte)((cast(uint) cmd.color.g + cmd.color2.g) / 2),
            cast(ubyte)((cast(uint) cmd.color.b + cmd.color2.b) / 2),
            cast(ubyte)((cast(uint) cmd.color.a + cmd.color2.a) / 2));
    }

    private void pushClip(int x0, int y0, int x1, int y1) @safe @nogc nothrow
    {
        if (clipDepth >= clipStack.length)
            return;
        if (clipDepth == 0)
        {
            clipStack[clipDepth++] = ClipRect(x0, y0, x1, y1);
            return;
        }
        auto p = clipStack[clipDepth - 1];
        clipStack[clipDepth++] = ClipRect(
            max(p.x0, x0), max(p.y0, y0), min(p.x1, x1), min(p.y1, y1));
    }

    private void fillRect(float fx, float fy, float fw, float fh, ColorRgba c) @safe
    {
        int x0 = cast(int) fx;
        int y0 = cast(int) fy;
        int x1 = cast(int)(fx + fw);
        int y1 = cast(int)(fy + fh);
        if (clipDepth)
        {
            auto clip = clipStack[clipDepth - 1];
            x0 = max(x0, clip.x0);
            y0 = max(y0, clip.y0);
            x1 = min(x1, clip.x1);
            y1 = min(y1, clip.y1);
        }
        x0 = clamp(x0, 0, cast(int) width);
        y0 = clamp(y0, 0, cast(int) height);
        x1 = clamp(x1, 0, cast(int) width);
        y1 = clamp(y1, 0, cast(int) height);
        foreach (y; y0 .. y1)
        {
            foreach (x; x0 .. x1)
            {
                size_t i = (cast(size_t) y * width + x) * 4;
                pixels[i + 0] = c.r;
                pixels[i + 1] = c.g;
                pixels[i + 2] = c.b;
                pixels[i + 3] = c.a;
            }
        }
    }

    private void strokeRect(float fx, float fy, float fw, float fh, ColorRgba c) @safe
    {
        fillRect(fx, fy, fw, 1, c);
        fillRect(fx, fy + fh - 1, fw, 1, c);
        fillRect(fx, fy, 1, fh, c);
        fillRect(fx + fw - 1, fy, 1, fh, c);
    }

    private void fillCircle(float cx, float cy, float radius, ColorRgba c) @safe
    {
        const r2 = radius * radius;
        const x0 = cast(int)(cx - radius);
        const y0 = cast(int)(cy - radius);
        const x1 = cast(int)(cx + radius) + 1;
        const y1 = cast(int)(cy + radius) + 1;
        foreach (y; y0 .. y1)
        {
            foreach (x; x0 .. x1)
            {
                const dx = x + 0.5f - cx;
                const dy = y + 0.5f - cy;
                if (dx * dx + dy * dy <= r2)
                    fillRect(x, y, 1, 1, c);
            }
        }
    }

    private void strokeCircleApprox(float cx, float cy, float radius, ColorRgba c) @safe
    {
        import std.math : cos, sin;

        enum segs = 24;
        foreach (i; 0 .. segs)
        {
            const a0 = i * 6.2831853f / segs;
            const a1 = (i + 1) * 6.2831853f / segs;
            drawLineApprox(cx + cos(a0) * radius, cy + sin(a0) * radius,
                cx + cos(a1) * radius, cy + sin(a1) * radius, c);
        }
    }

    private void drawLineApprox(float x0, float y0, float x1, float y1, ColorRgba c) @safe
    {
        const steps = cast(int)(sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)) + 1);
        foreach (s; 0 .. steps + 1)
        {
            const t = cast(float) s / (steps ? steps : 1);
            fillRect(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, 1, 1, c);
        }
    }

    private void strokePathApprox(ColorRgba c) @safe
    {
        if (pathLen < 2)
            return;
        foreach (i; 1 .. pathLen)
        {
            if (pathPts[i].move)
                continue;
            // Crude 1px polyline
            auto x0 = pathPts[i - 1].x;
            auto y0 = pathPts[i - 1].y;
            auto x1 = pathPts[i].x;
            auto y1 = pathPts[i].y;
            const steps = cast(int)(sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)) + 1);
            foreach (s; 0 .. steps + 1)
            {
                const t = cast(float) s / (steps ? steps : 1);
                fillRect(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, 1, 1, c);
            }
        }
    }

    private void blitImage(float fx, float fy, float dw, float dh,
        uint srcW, uint srcH, const(ubyte)[] src, float alpha = 1.0f) @safe
    {
        if (!src.length || !srcW || !srcH || dw < 1 || dh < 1)
            return;
        const need = cast(size_t) srcW * srcH * 4;
        if (src.length < need)
            return;
        const dW = cast(uint) dw;
        const dH = cast(uint) dh;
        ubyte[] resampled;
        resampleAuto(src, srcW, srcH, resampled, dW, dH);
        const aMul = clamp(alpha, 0.0f, 1.0f);
        foreach (dy; 0 .. dH)
        {
            foreach (dx; 0 .. dW)
            {
                const si = (cast(size_t) dy * dW + dx) * 4;
                const ubyte sa = cast(ubyte)(resampled[si + 3] * aMul);
                if (sa == 0) continue;
                const int px = cast(int) fx + cast(int) dx;
                const int py = cast(int) fy + cast(int) dy;
                if (px < 0 || py < 0 || px >= cast(int) width || py >= cast(int) height)
                    continue;
                const di = (cast(size_t) py * width + px) * 4;
                const float fa = sa / 255.0f;
                const float ia = 1.0f - fa;
                pixels[di + 0] = cast(ubyte)(resampled[si + 0] * fa + pixels[di + 0] * ia);
                pixels[di + 1] = cast(ubyte)(resampled[si + 1] * fa + pixels[di + 1] * ia);
                pixels[di + 2] = cast(ubyte)(resampled[si + 2] * fa + pixels[di + 2] * ia);
                pixels[di + 3] = 255;
            }
        }
    }
}
