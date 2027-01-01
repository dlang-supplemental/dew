/**
 * Primary 2D GPU backend — Vello via `vello-d`.
 *
 * Emits fills/strokes/paths/glyphs/rounded-gradients/tiled-images into a Vello scene
 * and presents to a platform surface (HWND / X11 / Wayland) with screenshot readback.
 */
module dew.backend.vello_backend;

import dew.backend.iface;
import dew.backend.font;
import dew.color : ColorManagedImageCache, ColorPipeline, RgbColorProfile;
import dew.display_list;
import dew.render_policy;
import dew.screenshot : ScreenshotBackend;
import std.math : cos, fabs, sin, PI;

version (DewHeadless)
{
    final class VelloRenderBackend : RenderBackend, ScreenshotBackend
    {
        ColorRgba clearColor = ColorRgba(30, 30, 36, 255);
        RgbColorProfile displayProfile = RgbColorProfile.srgb();
        bool osManagesSdrToPanel = false;
        override void resize(uint, uint) @safe {}
        override void present(ref DisplayList, uint, uint) @safe {}
        override void shutdown() @safe {}
        override bool captureRgba(out ubyte[], out uint, out uint) @safe { return false; }
        void attach(void*, void*, uint, uint, int = 0) @safe {}
        void attachX11(void*, ulong, int, uint, uint, int = 0) @safe {}
        void attachWayland(void*, void*, uint, uint, int = 0) @safe {}
        void setBackgroundColor(ColorRgba) @safe {}
        void trimResizeBuffers() @safe {}
        @property bool attached() const @safe @nogc pure nothrow { return false; }
    }
    alias VelloBackend = VelloRenderBackend;
}
else
{
    import vello;
    import vello.bindings : VelloBackendId = VelloBackend;

    /// GPU 2D presenter backed by Vello with Vulkan/DX12 swapchain & readback support.
    final class VelloRenderBackend : RenderBackend, ScreenshotBackend
    {
        private Context ctx;
        private Scene scene;
        private DisplayList lastList;
        private uint width, height;
        private bool ready;
        ColorRgba clearColor = ColorRgba(30, 30, 36, 255);
        RgbColorProfile displayProfile = RgbColorProfile.srgb();
        bool osManagesSdrToPanel = false;
        private ColorManagedImageCache imageColorCache;

        void attach(void* hwnd, void* hinstance, uint w, uint h,
            VelloBackendId backend = VelloBackendId.All) @trusted
        {
            initVello();
            installUiFontTextMeasure();
            width = w;
            height = h;
            ctx = new Context(hwnd, hinstance, w, h, backend);
            scene = new Scene();
            ready = ctx !is null && ctx.valid;
        }

        void attachX11(void* display, ulong window, int screen, uint w, uint h,
            VelloBackendId backend = VelloBackendId.All) @trusted
        {
            initVello();
            installUiFontTextMeasure();
            width = w;
            height = h;
            ctx = Context.forX11(display, window, screen, w, h, backend);
            scene = new Scene();
            ready = ctx !is null && ctx.valid;
        }

        void attachWayland(void* display, void* surface, uint w, uint h,
            VelloBackendId backend = VelloBackendId.All) @trusted
        {
            initVello();
            installUiFontTextMeasure();
            width = w;
            height = h;
            ctx = Context.forWayland(display, surface, w, h, backend);
            scene = new Scene();
            ready = ctx !is null && ctx.valid;
        }

        @property bool attached() const @safe @nogc pure nothrow
        {
            return ready;
        }

        override void resize(uint w, uint h) @trusted
        {
            if (w == width && h == height)
                return;
            width = w;
            height = h;
            if (ready && ctx !is null)
                ctx.resize(w, h);
        }

        void setBackgroundColor(ColorRgba c) @trusted
        {
            clearColor = c;
            if (ready && ctx !is null)
                ctx.setBackgroundColor(c.r, c.g, c.b);
        }

        void trimResizeBuffers() @trusted
        {
            if (ready && ctx !is null)
                ctx.trim();
        }

        override void present(ref DisplayList list, uint w, uint h) @trusted
        {
            if (!ready)
                return;
            if (w != width || h != height)
                resize(w, h);
            lastList.clear();
            lastList.renderPolicy = list.renderPolicy;
            lastList.clearColor = list.clearColor;
            lastList.hasClearColor = list.hasClearColor;
            lastList.cmds ~= list.cmds;

            ColorRgba bg = list.hasClearColor ? list.clearColor : clearColor;
            recordScene(list);
            ctx.render(scene, bg.r, bg.g, bg.b, bg.a);
        }

        override bool captureRgba(out ubyte[] rgba, out uint w, out uint h) @trusted
        {
            if (!ready || ctx is null || scene is null || width == 0 || height == 0)
                return false;
            w = width;
            h = height;
            rgba = new ubyte[cast(size_t) w * h * 4];
            ColorRgba bg = lastList.hasClearColor ? lastList.clearColor : clearColor;
            recordScene(lastList);
            return ctx.captureRgba(scene, bg.r, bg.g, bg.b, bg.a, rgba);
        }

        override void shutdown() @trusted
        {
            scene = null;
            ctx = null;
            lastList.clear();
            ready = false;
        }

        private static void gradEndpoints(float x, float y, float w, float h, float angleDeg,
            out double x0, out double y0, out double x1, out double y1) @safe @nogc pure nothrow
        {
            const double rad = angleDeg * (PI / 180.0);
            const double dx = sin(rad);
            const double dy = -cos(rad);
            const double cx = x + w * 0.5;
            const double cy = y + h * 0.5;
            const double span = (fabs(dx) * w + fabs(dy) * h) * 0.5;
            x0 = cx - dx * span;
            y0 = cy - dy * span;
            x1 = cx + dx * span;
            y1 = cy + dy * span;
        }

        private void emitRadialRect(double x, double y, double w, double h,
            double cx, double cy, float radius, float scaleY,
            ColorRgba c1, ColorRgba c2) @trusted
        {
            if (fabs(scaleY - 1.0f) > 1e-3f && scaleY > 1e-4f)
            {
                const double sy = scaleY;
                const double localY = cy + (y - cy) / sy;
                const double localH = h / sy;
                scene.setTransform(1.0, 0.0, 0.0, sy, 0.0, cy * (1.0 - sy));
                scene.fillRadialRect(x, localY, w, localH, cx, cy, radius,
                    c1.r, c1.g, c1.b, c1.a, c2.r, c2.g, c2.b, c2.a);
                scene.resetTransform();
            }
            else
            {
                scene.fillRadialRect(x, y, w, h, cx, cy, radius,
                    c1.r, c1.g, c1.b, c1.a, c2.r, c2.g, c2.b, c2.a);
            }
        }

        private void recordScene(ref DisplayList list) @trusted
        {
            scene.reset();
            const ColorPipeline pipe = ColorPipeline.resolve(
                list.renderPolicy.color, displayProfile, osManagesSdrToPanel, false);
            const VelloImageQuality iq = list.renderPolicy.vectorSmoothing == VectorSmoothingMode.linearAA
                ? VelloImageQuality.high
                : (list.renderPolicy.vectorSmoothing == VectorSmoothingMode.crisp
                    ? VelloImageQuality.low
                    : VelloImageQuality.medium);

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
                final switch (cmd.op)
                {
                case DrawOp.FillRect:
                    {
                        const c1 = mapC1(cmd);
                        if (cmd.isRadial)
                        {
                            const c2 = mapC2(cmd);
                            emitRadialRect(cmd.x, cmd.y, cmd.w, cmd.h,
                                cmd.radialCenterX, cmd.radialCenterY,
                                cmd.radialRadius, cmd.radialScaleY, c1, c2);
                        }
                        else if (cmd.hasGradient)
                        {
                            const c2 = mapC2(cmd);
                            double x0, y0, x1, y1;
                            gradEndpoints(cmd.x, cmd.y, cmd.w, cmd.h, cmd.gradAngleDeg, x0, y0, x1, y1);
                            scene.fillLinearRect(cmd.x, cmd.y, cmd.w, cmd.h, x0, y0, x1, y1,
                                c1.r, c1.g, c1.b, c1.a, c2.r, c2.g, c2.b, c2.a);
                        }
                        else
                        {
                            scene.fillRect(cmd.x, cmd.y, cmd.w, cmd.h, c1.r, c1.g, c1.b, c1.a);
                        }
                    }
                    break;
                case DrawOp.StrokeRect:
                    {
                        const c1 = mapC1(cmd);
                        const sw = cmd.param > 0 ? cmd.param : 1;
                        if (cmd.hasGradient)
                        {
                            const c2 = mapC2(cmd);
                            double x0, y0, x1, y1;
                            gradEndpoints(cmd.x, cmd.y, cmd.w, cmd.h, cmd.gradAngleDeg, x0, y0, x1, y1);
                            scene.strokeLinearRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h,
                                cmd.cornerRadius, sw, x0, y0, x1, y1,
                                c1.r, c1.g, c1.b, c1.a, c2.r, c2.g, c2.b, c2.a);
                        }
                        else if (cmd.cornerRadius > 0.0f)
                        {
                            scene.strokeRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius, sw,
                                c1.r, c1.g, c1.b, c1.a);
                        }
                        else
                        {
                            scene.strokeRect(cmd.x, cmd.y, cmd.w, cmd.h, sw,
                                c1.r, c1.g, c1.b, c1.a);
                        }
                    }
                    break;
                case DrawOp.FillRoundedRect:
                    {
                        const c1 = mapC1(cmd);
                        if (cmd.blurStdDev > 0.0f)
                        {
                            scene.drawBlurredRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h,
                                cmd.param, cmd.blurStdDev, c1.r, c1.g, c1.b, c1.a);
                        }
                        else if (cmd.isRadial)
                        {
                            const c2 = mapC2(cmd);
                            scene.pushClipRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param);
                            emitRadialRect(cmd.x, cmd.y, cmd.w, cmd.h,
                                cmd.radialCenterX, cmd.radialCenterY,
                                cmd.radialRadius, cmd.radialScaleY, c1, c2);
                            scene.popLayer();
                        }
                        else if (cmd.hasGradient)
                        {
                            const c2 = mapC2(cmd);
                            double x0, y0, x1, y1;
                            gradEndpoints(cmd.x, cmd.y, cmd.w, cmd.h, cmd.gradAngleDeg, x0, y0, x1, y1);
                            scene.fillLinearRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                                x0, y0, x1, y1, c1.r, c1.g, c1.b, c1.a, c2.r, c2.g, c2.b, c2.a);
                        }
                        else
                        {
                            scene.fillRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                                c1.r, c1.g, c1.b, c1.a);
                        }
                    }
                    break;
                case DrawOp.FillCircle:
                    {
                        const c1 = mapC1(cmd);
                        if (cmd.isRadial)
                        {
                            const c2 = mapC2(cmd);
                            const double r = cmd.param;
                            scene.pushClipRoundedRect(cmd.x - r, cmd.y - r, r * 2.0, r * 2.0, r);
                            emitRadialRect(cmd.x - r, cmd.y - r, r * 2.0, r * 2.0,
                                cmd.radialCenterX, cmd.radialCenterY,
                                cmd.radialRadius, cmd.radialScaleY, c1, c2);
                            scene.popLayer();
                        }
                        else
                        {
                            scene.fillCircle(cmd.x, cmd.y, cmd.param, c1.r, c1.g, c1.b, c1.a);
                        }
                    }
                    break;
                case DrawOp.StrokeCircle:
                    {
                        const c1 = mapC1(cmd);
                        scene.strokeCircle(cmd.x, cmd.y, cmd.w, cmd.param > 0 ? cmd.param : 1,
                            c1.r, c1.g, c1.b, c1.a);
                    }
                    break;
                case DrawOp.Line:
                    {
                        const c1 = mapC1(cmd);
                        scene.strokeLine(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param > 0 ? cmd.param : 1,
                            c1.r, c1.g, c1.b, c1.a);
                    }
                    break;
                case DrawOp.TextRun:
                    {
                        const c1 = mapC1(cmd);
                        uint fontIdx = 0;
                        auto font = uiFontBytesForFamily(cmd.fontFamily, cmd.bold, fontIdx);
                        if (font.length && cmd.text.length)
                        {
                            scene.drawText(font, fontIdx, cmd.fontSize,
                                cmd.x, cmd.y, c1.r, c1.g, c1.b, c1.a,
                                cmd.text, cmd.bold);
                        }
                        else if (cmd.text.length)
                        {
                            auto tw = cmd.text.length * cmd.fontSize * 0.5;
                            const barH = cmd.fontSize * 0.12;
                            const barY = cmd.y - cmd.fontSize * 0.35 - barH * 0.5;
                            scene.fillRect(cmd.x, barY, tw, barH,
                                c1.r, c1.g, c1.b, c1.a);
                        }
                    }
                    break;
                case DrawOp.ClipPush:
                    if (cmd.cornerRadius > 0.0f)
                        scene.pushClipRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.cornerRadius);
                    else
                        scene.pushClipRect(cmd.x, cmd.y, cmd.w, cmd.h);
                    break;
                case DrawOp.ClipPop:
                    scene.popLayer();
                    break;
                case DrawOp.PathBegin:
                    scene.beginPath();
                    break;
                case DrawOp.PathMoveTo:
                    scene.moveTo(cmd.x, cmd.y);
                    break;
                case DrawOp.PathLineTo:
                    scene.lineTo(cmd.x, cmd.y);
                    break;
                case DrawOp.PathQuadTo:
                    scene.quadTo(cmd.c1x, cmd.c1y, cmd.x, cmd.y);
                    break;
                case DrawOp.PathCubicTo:
                    scene.cubicTo(cmd.c1x, cmd.c1y, cmd.c2x, cmd.c2y, cmd.x, cmd.y);
                    break;
                case DrawOp.PathClose:
                    scene.closePath();
                    break;
                case DrawOp.PathFill:
                    {
                        const c1 = mapC1(cmd);
                        scene.fillPath(c1.r, c1.g, c1.b, c1.a);
                    }
                    break;
                case DrawOp.PathStroke:
                    {
                        const c1 = mapC1(cmd);
                        scene.strokePathEx(cmd.param > 0 ? cmd.param : 1,
                            cmd.roundCap ? VelloStrokeCap.round : VelloStrokeCap.butt,
                            cmd.roundCap ? VelloStrokeJoin.round : VelloStrokeJoin.miter,
                            c1.r, c1.g, c1.b, c1.a);
                    }
                    break;
                case DrawOp.ImageBlit:
                    if (cmd.pixels.length && cmd.srcW && cmd.srcH)
                    {
                        const mappedPx = imageColorCache.transformRgba8(
                            cmd.pixels, cmd.srcW, cmd.srcH, pipe, cmd.srcColorSpace, cmd.gamutMapping);
                        scene.drawImageEx(cmd.x, cmd.y, cmd.w, cmd.h,
                            cmd.srcW, cmd.srcH, mappedPx, cmd.alpha,
                            cast(VelloImageFit) cmd.imageFit,
                            cmd.imageAlignX, cmd.imageAlignY,
                            cmd.imageTileScale, iq, cmd.cornerRadius);
                    }
                    break;
                case DrawOp.GlassRegion:
                    {
                        import std.algorithm : clamp;
                        const c1 = mapC1(cmd);
                        const ubyte effA = cast(ubyte)(c1.a * clamp(cmd.c1y, 0.12f, 0.9f));
                        scene.fillRoundedRect(cmd.x, cmd.y, cmd.w, cmd.h, cmd.param,
                            c1.r, c1.g, c1.b, effA);
                    }
                    break;
                }
            }
        }
    }

    alias VelloBackend = VelloRenderBackend;
}
