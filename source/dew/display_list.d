/// Flat draw command buffer emitted after layout.
module dew.display_list;

import dew.scale;
import dew.color : ColorF, ColorSpace, GamutMapping;
import dew.render_policy;
import dew.resample : ImageFit;
import dew.units : Transform2D;

enum DrawOp : ubyte
{
    FillRect,
    StrokeRect,
    FillRoundedRect,
    FillCircle,
    StrokeCircle,
    Line,
    TextRun,
    ClipPush,
    ClipPop,
    PathBegin,
    PathMoveTo,
    PathLineTo,
    PathQuadTo,
    PathCubicTo,
    PathClose,
    PathFill,
    PathStroke,
    ImageBlit,
    GlassRegion,
}

struct ColorRgba
{
    ubyte r, g, b, a = 255;

    static ColorRgba rgb(ubyte r, ubyte g, ubyte b) @safe @nogc pure nothrow
    {
        return ColorRgba(r, g, b, 255);
    }

    static ColorRgba rgba(ubyte r, ubyte g, ubyte b, ubyte a) @safe @nogc pure nothrow
    {
        return ColorRgba(r, g, b, a);
    }
}

/// One CSS-style border layer supporting solid or linear-gradient strokes and inset stacking.
struct BorderLayer
{
    float width = 1.0f;
    ColorRgba color;
    bool hasGradient;
    ColorRgba endColor;
    float angleDeg = 90f;
    float inset = 0f;

    static BorderLayer solid(ColorRgba c, float width = 1.0f, float inset = 0f) @safe @nogc pure nothrow
    {
        return BorderLayer(width, c, false, ColorRgba.init, 90f, inset);
    }

    static BorderLayer gradient(ColorRgba from, ColorRgba to, float width = 1.0f,
        float angleDeg = 90f, float inset = 0f) @safe @nogc pure nothrow
    {
        return BorderLayer(width, from, true, to, angleDeg, inset);
    }
}

/// CSS-style outline drawn outside (or inset via negative offset) the element's border box.
struct OutlineStyle
{
    bool enabled;
    float width = 1.5f;
    float offset = 1.5f;
    ColorRgba color;
    bool hasGradient;
    ColorRgba endColor;
    float angleDeg = 90f;

    static OutlineStyle solid(ColorRgba c, float width = 1.5f, float offset = 1.5f) @safe @nogc pure nothrow
    {
        return OutlineStyle(true, width, offset, c, false, ColorRgba.init, 90f);
    }

    static OutlineStyle gradient(ColorRgba from, ColorRgba to, float width = 1.5f,
        float offset = 1.5f, float angleDeg = 90f) @safe @nogc pure nothrow
    {
        return OutlineStyle(true, width, offset, from, true, to, angleDeg);
    }
}

struct DrawCmd
{
    DrawOp op;
    float x, y, w, h;
    ColorRgba color;
    ColorRgba color2;
    float gradAngleDeg = 90f;
    bool hasGradient = false;
    float fontSize;
    bool bold;
    const(char)[] text;
    const(char)[] fontFamily;
    /// Stroke width, corner radius, or unused.
    float param;
    /// Optional secondary radius (e.g. StrokeRect corner radius) & Bezier control points.
    float cornerRadius = 0;
    float c1x = 0, c1y = 0, c2x = 0, c2y = 0;
    float alpha = 1.0f;
    bool roundCap = true;
    ImageFit imageFit = ImageFit.stretch;
    float imageAlignX = 0.5f;
    float imageAlignY = 0.5f;
    float imageTileScale = 1.0f;
    uint srcW, srcH;
    const(ubyte)[] pixels;
    /// Per-command color space & gamut mapping tags (`inherit` resolves from app policy).
    ColorSpace srcColorSpace = ColorSpace.inherit;
    GamutMapping gamutMapping = GamutMapping.inherit;
    bool hasWideColor = false;
    ColorF wideColor;
    ColorF wideColor2;
    /// Radial gradient metadata (reuses `DrawOp.FillRect`/`FillRoundedRect`/`FillCircle`).
    bool isRadial = false;
    float radialCenterX = 0;
    float radialCenterY = 0;
    float radialRadius = 0;
    float radialScaleY = 1.0f;
    /// Gaussian blur standard deviation for soft rounded-rect shadows (`DrawOp.FillRoundedRect`).
    float blurStdDev = 0.0f;
}

struct DisplayList
{
    DrawCmd[] cmds;
    RenderPolicy renderPolicy;
    ColorRgba clearColor = ColorRgba(30, 30, 36, 255);
    bool hasClearColor = false;

    private struct ActiveTransform
    {
        Transform2D t;
        float bx, by, bw, bh;
    }

    private struct ColorContext
    {
        ColorSpace space = ColorSpace.inherit;
        GamutMapping mapping = GamutMapping.inherit;
    }

    private ActiveTransform[16] transformStack;
    private size_t transformDepth;
    private float[16] opacityStack;
    private size_t opacityDepth;
    private ColorContext[16] colorContextStack;
    private size_t colorContextDepth;

    void clear() @trusted nothrow
    {
        cmds.length = 0;
        cmds.assumeSafeAppend();
        transformDepth = 0;
        opacityDepth = 0;
        colorContextDepth = 0;
    }

    void pushColorContext(ColorSpace space, GamutMapping mapping = GamutMapping.inherit) @safe @nogc nothrow
    {
        if (colorContextDepth >= colorContextStack.length)
            return;
        const prev = colorContextDepth == 0 ? ColorContext.init : colorContextStack[colorContextDepth - 1];
        ColorContext next;
        next.space = space != ColorSpace.inherit ? space : prev.space;
        next.mapping = mapping != GamutMapping.inherit ? mapping : prev.mapping;
        colorContextStack[colorContextDepth++] = next;
    }

    void popColorContext() @safe @nogc nothrow
    {
        if (colorContextDepth > 0)
            colorContextDepth--;
    }

    ColorSpace currentColorSpace() const @safe @nogc pure nothrow
    {
        return colorContextDepth == 0 ? ColorSpace.inherit : colorContextStack[colorContextDepth - 1].space;
    }

    GamutMapping currentGamutMapping() const @safe @nogc pure nothrow
    {
        return colorContextDepth == 0 ? GamutMapping.inherit : colorContextStack[colorContextDepth - 1].mapping;
    }

    private void stampColorContext(ref DrawCmd d) const @safe @nogc pure nothrow
    {
        if (d.srcColorSpace == ColorSpace.inherit)
            d.srcColorSpace = currentColorSpace();
        if (d.gamutMapping == GamutMapping.inherit)
            d.gamutMapping = currentGamutMapping();
    }

    private ColorF applyOpacityF(ColorF c) const @safe @nogc pure nothrow
    {
        if (opacityDepth == 0)
            return c;
        const float o = opacityStack[opacityDepth - 1];
        if (o >= 0.999f)
            return c;
        c.a = c.a * o;
        return c;
    }

    void pushOpacity(float o) @safe @nogc nothrow
    {
        if (opacityDepth >= opacityStack.length)
            return;
        const clamped = o < 0.0f ? 0.0f : (o > 1.0f ? 1.0f : o);
        const cur = opacityDepth == 0 ? 1.0f : opacityStack[opacityDepth - 1];
        opacityStack[opacityDepth++] = cur * clamped;
    }

    void popOpacity() @safe @nogc nothrow
    {
        if (opacityDepth > 0)
            opacityDepth--;
    }

    float currentOpacity() const @safe @nogc pure nothrow
    {
        return opacityDepth == 0 ? 1.0f : opacityStack[opacityDepth - 1];
    }

    bool hasRotation() const @safe @nogc pure nothrow
    {
        if (transformDepth == 0)
            return false;
        import std.math : fabs;
        return fabs(transformStack[transformDepth - 1].t.rotateRad) > 1e-4f;
    }

    private ColorRgba applyOpacity(ColorRgba c) const @safe @nogc pure nothrow
    {
        if (opacityDepth == 0)
            return c;
        const float o = opacityStack[opacityDepth - 1];
        if (o >= 0.999f)
            return c;
        const int a = cast(int)(c.a * o + 0.5f);
        return ColorRgba(c.r, c.g, c.b, cast(ubyte)(a < 0 ? 0 : (a > 255 ? 255 : a)));
    }

    void pushTransform(Transform2D t, float boxX, float boxY, float boxW, float boxH) @safe @nogc nothrow
    {
        if (transformDepth >= transformStack.length)
            return;
        if (transformDepth > 0)
            t = transformStack[transformDepth - 1].t.compose(t);
        transformStack[transformDepth++] = ActiveTransform(t, boxX, boxY, boxW, boxH);
    }

    void popTransform() @safe @nogc nothrow
    {
        if (transformDepth > 0)
            transformDepth--;
    }

    private void xformPt(ref float x, ref float y) const @safe @nogc nothrow
    {
        if (transformDepth == 0)
            return;
        auto cur = transformStack[transformDepth - 1];
        cur.t.applyPoint(x, y, cur.bx, cur.by, cur.bw, cur.bh);
    }

    private float xformScale() const @safe @nogc pure nothrow
    {
        if (transformDepth == 0)
            return 1.0f;
        auto t = transformStack[transformDepth - 1].t;
        return (t.scaleX + t.scaleY) * 0.5f;
    }

    private float xformScaleX() const @safe @nogc pure nothrow
    {
        return transformDepth == 0 ? 1.0f : transformStack[transformDepth - 1].t.scaleX;
    }

    private float xformScaleY() const @safe @nogc pure nothrow
    {
        return transformDepth == 0 ? 1.0f : transformStack[transformDepth - 1].t.scaleY;
    }

    void fillRect(float x, float y, float w, float h, ColorRgba c) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillRectWide(float x, float y, float w, float h, ColorF c) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.wideColor = applyOpacityF(c);
        d.color = d.wideColor.toRgba8Clamped();
        d.hasWideColor = true;
        d.srcColorSpace = d.wideColor.space;
        stampColorContext(d);
        cmds ~= d;
    }

    void strokeRect(float x, float y, float w, float h, ColorRgba c, float width = 1, float cornerRadius = 0) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.StrokeRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.color = applyOpacity(c);
        d.param = width * xformScale();
        d.cornerRadius = cornerRadius * xformScale();
        stampColorContext(d);
        cmds ~= d;
    }

    void strokeRectWide(float x, float y, float w, float h, ColorF c, float width = 1, float cornerRadius = 0) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.StrokeRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.wideColor = applyOpacityF(c);
        d.color = d.wideColor.toRgba8Clamped();
        d.hasWideColor = true;
        d.srcColorSpace = d.wideColor.space;
        d.param = width * xformScale();
        d.cornerRadius = cornerRadius * xformScale();
        stampColorContext(d);
        cmds ~= d;
    }

    void strokeRoundedRect(float x, float y, float w, float h, float radius, ColorRgba c, float width = 1) @safe nothrow
    {
        strokeRect(x, y, w, h, c, width, radius);
    }

    void strokeGradientRect(float x, float y, float w, float h, ColorRgba from, ColorRgba to,
        float angleDeg = 90f, float width = 1, float cornerRadius = 0) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.StrokeRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.color = applyOpacity(from);
        d.color2 = applyOpacity(to);
        d.gradAngleDeg = angleDeg;
        d.hasGradient = true;
        d.param = width * xformScale();
        d.cornerRadius = cornerRadius * xformScale();
        stampColorContext(d);
        cmds ~= d;
    }

    void fillGradientRoundedRect(float x, float y, float w, float h, float radius,
        ColorRgba from, ColorRgba to, float angleDeg = 90f) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = radius * xformScale();
        d.color = applyOpacity(from);
        d.color2 = applyOpacity(to);
        d.gradAngleDeg = angleDeg;
        d.hasGradient = true;
        stampColorContext(d);
        cmds ~= d;
    }

    void fillGradientRoundedRectWide(float x, float y, float w, float h, float radius,
        ColorF from, ColorF to, float angleDeg = 90f) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = radius * xformScale();
        d.wideColor = applyOpacityF(from);
        d.wideColor2 = applyOpacityF(to);
        d.color = d.wideColor.toRgba8Clamped();
        d.color2 = d.wideColor2.toRgba8Clamped();
        d.hasWideColor = true;
        d.srcColorSpace = d.wideColor.space;
        d.gradAngleDeg = angleDeg;
        d.hasGradient = true;
        stampColorContext(d);
        cmds ~= d;
    }

    void strokeBorder(float x, float y, float w, float h, float radius, BorderLayer layer) @safe nothrow
    {
        if (layer.width <= 0 || w <= layer.inset * 2 || h <= layer.inset * 2)
            return;
        const bx = x + layer.inset;
        const by = y + layer.inset;
        const bw = w - layer.inset * 2;
        const bh = h - layer.inset * 2;
        const br = radius - layer.inset > 0 ? radius - layer.inset : 0f;
        if (layer.hasGradient)
            strokeGradientRect(bx, by, bw, bh, layer.color, layer.endColor, layer.angleDeg, layer.width, br);
        else
            strokeRect(bx, by, bw, bh, layer.color, layer.width, br);
    }

    void strokeBorders(float x, float y, float w, float h, float radius, const(BorderLayer)[] layers) @safe nothrow
    {
        foreach (ref layer; layers)
            strokeBorder(x, y, w, h, radius, layer);
    }

    void strokeOutline(float x, float y, float w, float h, float radius, OutlineStyle outline) @safe nothrow
    {
        if (!outline.enabled || outline.width <= 0)
            return;
        const ox = x - outline.offset;
        const oy = y - outline.offset;
        const ow = w + outline.offset * 2;
        const oh = h + outline.offset * 2;
        if (ow <= 0 || oh <= 0)
            return;
        const orad = radius + outline.offset > 0 ? radius + outline.offset : 0f;
        if (outline.hasGradient)
            strokeGradientRect(ox, oy, ow, oh, outline.color, outline.endColor, outline.angleDeg, outline.width, orad);
        else
            strokeRect(ox, oy, ow, oh, outline.color, outline.width, orad);
    }

    void fillRoundedRect(float x, float y, float w, float h, float radius, ColorRgba c) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = radius * xformScale();
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillRoundedRectWide(float x, float y, float w, float h, float radius, ColorF c) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = radius * xformScale();
        d.wideColor = applyOpacityF(c);
        d.color = d.wideColor.toRgba8Clamped();
        d.hasWideColor = true;
        d.srcColorSpace = d.wideColor.space;
        stampColorContext(d);
        cmds ~= d;
    }

    private void emitCornerRoundedPath(float x, float y, float w, float h,
        float rTL, float rTR, float rBR, float rBL) @safe nothrow
    {
        pathBegin();
        pathMoveTo(x + rTL, y);
        pathLineTo(x + w - rTR, y);
        if (rTR > 0.01f)
            pathQuadTo(x + w, y, x + w, y + rTR);
        pathLineTo(x + w, y + h - rBR);
        if (rBR > 0.01f)
            pathQuadTo(x + w, y + h, x + w - rBR, y + h);
        pathLineTo(x + rBL, y + h);
        if (rBL > 0.01f)
            pathQuadTo(x, y + h, x, y + h - rBL);
        pathLineTo(x, y + rTL);
        if (rTL > 0.01f)
            pathQuadTo(x, y, x + rTL, y);
        pathClose();
    }

    /// Fill a rectangle with independent per-corner radii `(rTL, rTR, rBR, rBL)`.
    void fillCornerRoundedRect(float x, float y, float w, float h,
        float rTL, float rTR, float rBR, float rBL, ColorRgba c) @safe nothrow
    {
        if (w <= 0 || h <= 0 || c.a == 0)
            return;
        const float maxR = (w < h ? w : h) * 0.5f;
        rTL = rTL < 0 ? 0 : (rTL > maxR ? maxR : rTL);
        rTR = rTR < 0 ? 0 : (rTR > maxR ? maxR : rTR);
        rBR = rBR < 0 ? 0 : (rBR > maxR ? maxR : rBR);
        rBL = rBL < 0 ? 0 : (rBL > maxR ? maxR : rBL);
        if (rTL <= 0.01f && rTR <= 0.01f && rBR <= 0.01f && rBL <= 0.01f)
        {
            fillRect(x, y, w, h, c);
            return;
        }
        import std.math : fabs;
        if (fabs(rTL - rTR) <= 0.01f && fabs(rTL - rBR) <= 0.01f && fabs(rTL - rBL) <= 0.01f)
        {
            fillRoundedRect(x, y, w, h, rTL, c);
            return;
        }
        emitCornerRoundedPath(x, y, w, h, rTL, rTR, rBR, rBL);
        pathFill(c);
    }

    /// Stroke a rectangle with independent per-corner radii `(rTL, rTR, rBR, rBL)`.
    void strokeCornerRoundedRect(float x, float y, float w, float h,
        float rTL, float rTR, float rBR, float rBL, ColorRgba c, float width = 1f) @safe nothrow
    {
        if (w <= 0 || h <= 0 || width <= 0 || c.a == 0)
            return;
        const float maxR = (w < h ? w : h) * 0.5f;
        rTL = rTL < 0 ? 0 : (rTL > maxR ? maxR : rTL);
        rTR = rTR < 0 ? 0 : (rTR > maxR ? maxR : rTR);
        rBR = rBR < 0 ? 0 : (rBR > maxR ? maxR : rBR);
        rBL = rBL < 0 ? 0 : (rBL > maxR ? maxR : rBL);
        if (rTL <= 0.01f && rTR <= 0.01f && rBR <= 0.01f && rBL <= 0.01f)
        {
            strokeRect(x, y, w, h, c, width, 0f);
            return;
        }
        import std.math : fabs;
        if (fabs(rTL - rTR) <= 0.01f && fabs(rTL - rBR) <= 0.01f && fabs(rTL - rBL) <= 0.01f)
        {
            strokeRect(x, y, w, h, c, width, rTL);
            return;
        }
        const half = width * 0.5f;
        emitCornerRoundedPath(x + half, y + half, w - width, h - width,
            rTL > half ? rTL - half : 0f,
            rTR > half ? rTR - half : 0f,
            rBR > half ? rBR - half : 0f,
            rBL > half ? rBL - half : 0f);
        pathStroke(width, c, false);
    }

    void fillRadialRect(float x, float y, float w, float h,
        float cx, float cy, float gradRadius,
        ColorRgba inner, ColorRgba outer, float scaleY = 1.0f) @safe nothrow
    {
        if (w <= 0 || h <= 0)
            return;
        xformPt(x, y);
        xformPt(cx, cy);
        const sx = xformScaleX();
        const sy = xformScaleY();
        const sAvg = xformScale();
        DrawCmd d;
        d.op = DrawOp.FillRect;
        d.x = x;
        d.y = y;
        d.w = w * sx;
        d.h = h * sy;
        d.color = applyOpacity(inner);
        d.color2 = applyOpacity(outer);
        d.hasGradient = true;
        d.isRadial = true;
        d.radialCenterX = cx;
        d.radialCenterY = cy;
        d.radialRadius = gradRadius * sAvg;
        d.radialScaleY = (sx > 1e-4f ? scaleY * (sy / sx) : scaleY);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillRadialRoundedRect(float x, float y, float w, float h, float cornerRadius,
        float cx, float cy, float gradRadius,
        ColorRgba inner, ColorRgba outer, float scaleY = 1.0f) @safe nothrow
    {
        if (w <= 0 || h <= 0)
            return;
        xformPt(x, y);
        xformPt(cx, cy);
        const sx = xformScaleX();
        const sy = xformScaleY();
        const sAvg = xformScale();
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * sx;
        d.h = h * sy;
        d.param = cornerRadius * sAvg;
        d.color = applyOpacity(inner);
        d.color2 = applyOpacity(outer);
        d.hasGradient = true;
        d.isRadial = true;
        d.radialCenterX = cx;
        d.radialCenterY = cy;
        d.radialRadius = gradRadius * sAvg;
        d.radialScaleY = (sx > 1e-4f ? scaleY * (sy / sx) : scaleY);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillBlurredRoundedRect(float x, float y, float w, float h, float cornerRadius,
        float stdDev, ColorRgba c) @safe nothrow
    {
        if (w <= 0 || h <= 0 || c.a == 0)
            return;
        xformPt(x, y);
        const sAvg = xformScale();
        DrawCmd d;
        d.op = DrawOp.FillRoundedRect;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = cornerRadius * sAvg;
        d.blurStdDev = stdDev > 0 ? stdDev * sAvg : 0.0f;
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillCircle(float cx, float cy, float radius, ColorRgba c) @safe nothrow
    {
        xformPt(cx, cy);
        DrawCmd d;
        d.op = DrawOp.FillCircle;
        d.x = cx;
        d.y = cy;
        d.param = radius * xformScale();
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void fillRadialCircle(float cx, float cy, float radius,
        ColorRgba inner, ColorRgba outer, float scaleY = 1.0f) @safe nothrow
    {
        fillRadialCircle(cx, cy, radius, cx, cy, radius, inner, outer, scaleY);
    }

    void fillRadialCircle(float cx, float cy, float radius,
        float gradCx, float gradCy, float gradRadius,
        ColorRgba inner, ColorRgba outer, float scaleY = 1.0f) @safe nothrow
    {
        if (radius <= 0)
            return;
        xformPt(cx, cy);
        xformPt(gradCx, gradCy);
        const sx = xformScaleX();
        const sy = xformScaleY();
        const sAvg = xformScale();
        DrawCmd d;
        d.op = DrawOp.FillCircle;
        d.x = cx;
        d.y = cy;
        d.param = radius * sAvg;
        d.color = applyOpacity(inner);
        d.color2 = applyOpacity(outer);
        d.hasGradient = true;
        d.isRadial = true;
        d.radialCenterX = gradCx;
        d.radialCenterY = gradCy;
        d.radialRadius = gradRadius * sAvg;
        d.radialScaleY = (sx > 1e-4f ? scaleY * (sy / sx) : scaleY);
        stampColorContext(d);
        cmds ~= d;
    }

    void strokeCircle(float cx, float cy, float radius, float strokeW, ColorRgba c) @safe nothrow
    {
        xformPt(cx, cy);
        DrawCmd d;
        d.op = DrawOp.StrokeCircle;
        d.x = cx;
        d.y = cy;
        d.w = radius * xformScale();
        d.param = strokeW * xformScale();
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void line(float x1, float y1, float x2, float y2, float strokeW, ColorRgba c) @safe nothrow
    {
        xformPt(x1, y1);
        xformPt(x2, y2);
        DrawCmd d;
        d.op = DrawOp.Line;
        d.x = x1;
        d.y = y1;
        d.w = x2;
        d.h = y2;
        d.param = strokeW * xformScale();
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void textRun(float x, float y, float fontSize, bool bold, const(char)[] text, ColorRgba c,
        const(char)[] fontFamily = null) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.TextRun;
        d.x = x;
        d.y = y;
        d.fontSize = fontSize * xformScale();
        d.bold = bold;
        d.text = text;
        d.fontFamily = fontFamily;
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void clipPush(float x, float y, float w, float h) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.ClipPush;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        cmds ~= d;
    }

    void clipPushRounded(float x, float y, float w, float h, float radius) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.ClipPush;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.cornerRadius = radius > 0 ? radius * xformScale() : 0.0f;
        cmds ~= d;
    }

    void clipPop() @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.ClipPop;
        cmds ~= d;
    }

    void pathBegin() @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathBegin;
        cmds ~= d;
    }

    void pathMoveTo(float x, float y) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.PathMoveTo;
        d.x = x;
        d.y = y;
        cmds ~= d;
    }

    void pathLineTo(float x, float y) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.PathLineTo;
        d.x = x;
        d.y = y;
        cmds ~= d;
    }

    void pathQuadTo(float cx, float cy, float x, float y) @safe nothrow
    {
        xformPt(cx, cy);
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.PathQuadTo;
        d.c1x = cx;
        d.c1y = cy;
        d.x = x;
        d.y = y;
        cmds ~= d;
    }

    void pathCubicTo(float c1x, float c1y, float c2x, float c2y, float x, float y) @safe nothrow
    {
        xformPt(c1x, c1y);
        xformPt(c2x, c2y);
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.PathCubicTo;
        d.c1x = c1x;
        d.c1y = c1y;
        d.c2x = c2x;
        d.c2y = c2y;
        d.x = x;
        d.y = y;
        cmds ~= d;
    }

    void pathClose() @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathClose;
        cmds ~= d;
    }

    void pathFill(ColorRgba c) @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathFill;
        d.color = applyOpacity(c);
        stampColorContext(d);
        cmds ~= d;
    }

    void pathStroke(float width, ColorRgba c, bool roundCap = true) @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathStroke;
        d.param = width * xformScale();
        d.color = applyOpacity(c);
        d.roundCap = roundCap;
        stampColorContext(d);
        cmds ~= d;
    }

    /// RGBA8 unpremultiplied, row-major `srcW * srcH * 4` bytes.
    void imageBlit(float x, float y, float dstW, float dstH,
        uint srcW, uint srcH, const(ubyte)[] pixels, float alpha = 1.0f,
        ImageFit fit = ImageFit.stretch, float alignX = 0.5f, float alignY = 0.5f,
        float tileScale = 1.0f, float cornerRadius = 0.0f,
        ColorSpace srcColorSpace = ColorSpace.inherit) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.ImageBlit;
        d.x = x;
        d.y = y;
        d.w = dstW * xformScaleX();
        d.h = dstH * xformScaleY();
        d.srcW = srcW;
        d.srcH = srcH;
        d.pixels = pixels;
        d.alpha = alpha * currentOpacity();
        d.imageFit = fit;
        d.imageAlignX = alignX;
        d.imageAlignY = alignY;
        d.imageTileScale = tileScale * xformScale();
        d.cornerRadius = cornerRadius * xformScale();
        d.srcColorSpace = srcColorSpace;
        stampColorContext(d);
        cmds ~= d;
    }

    /// Inline sub-surface frosted/refractive glass region painted BEFORE child widgets.
    void glassRegion(float x, float y, float w, float h, float radius,
        float frost, float tintAlpha, ColorRgba tint) @safe nothrow
    {
        xformPt(x, y);
        DrawCmd d;
        d.op = DrawOp.GlassRegion;
        d.x = x;
        d.y = y;
        d.w = w * xformScaleX();
        d.h = h * xformScaleY();
        d.param = radius * xformScale();
        d.c1x = frost;
        d.c1y = tintAlpha;
        d.color = applyOpacity(tint);
        stampColorContext(d);
        cmds ~= d;
    }
    /// Multiply geometry into physical pixels using `scale` (no-op when identity).
    /// Layout/hit-test stay logical; call this after `paintTree` before `present`.
    void applyContentScale(ScaleFactor scale) @safe @nogc nothrow
    {
        if (scale.isIdentity)
            return;
        const sx = scale.x;
        const sy = scale.y;
        // Uniform-ish stroke / radius / font: average axes (non-uniform DPI is rare).
        const sAvg = (sx + sy) * 0.5f;
        foreach (ref d; cmds)
        {
            final switch (d.op)
            {
            case DrawOp.FillRect:
            case DrawOp.StrokeRect:
            case DrawOp.FillRoundedRect:
            case DrawOp.ClipPush:
            case DrawOp.ImageBlit:
            case DrawOp.GlassRegion:
                d.x *= sx;
                d.y *= sy;
                d.w *= sx;
                d.h *= sy;
                if (d.op == DrawOp.StrokeRect || d.op == DrawOp.FillRoundedRect || d.op == DrawOp.GlassRegion)
                    d.param *= sAvg;
                if (d.op == DrawOp.StrokeRect || d.op == DrawOp.ImageBlit || d.op == DrawOp.ClipPush)
                    d.cornerRadius *= sAvg;
                if (d.op == DrawOp.ImageBlit)
                    d.imageTileScale *= sAvg;
                if (d.op == DrawOp.FillRoundedRect && d.blurStdDev > 0)
                    d.blurStdDev *= sAvg;
                if ((d.op == DrawOp.FillRect || d.op == DrawOp.FillRoundedRect) && d.isRadial)
                {
                    d.radialCenterX *= sx;
                    d.radialCenterY *= sy;
                    d.radialRadius *= sAvg;
                    if (sx > 1e-4f)
                        d.radialScaleY *= sy / sx;
                }
                break;
            case DrawOp.FillCircle:
                d.x *= sx;
                d.y *= sy;
                d.param *= sAvg;
                if (d.isRadial)
                {
                    d.radialCenterX *= sx;
                    d.radialCenterY *= sy;
                    d.radialRadius *= sAvg;
                    if (sx > 1e-4f)
                        d.radialScaleY *= sy / sx;
                }
                break;
            case DrawOp.StrokeCircle:
                d.x *= sx;
                d.y *= sy;
                d.w *= sAvg;
                d.param *= sAvg;
                break;
            case DrawOp.Line:
                d.x *= sx;
                d.y *= sy;
                d.w *= sx;
                d.h *= sy;
                d.param *= sAvg;
                break;
            case DrawOp.TextRun:
                d.x *= sx;
                d.y *= sy;
                d.fontSize *= sAvg;
                break;
            case DrawOp.PathMoveTo:
            case DrawOp.PathLineTo:
                d.x *= sx;
                d.y *= sy;
                break;
            case DrawOp.PathQuadTo:
                d.c1x *= sx;
                d.c1y *= sy;
                d.x *= sx;
                d.y *= sy;
                break;
            case DrawOp.PathCubicTo:
                d.c1x *= sx;
                d.c1y *= sy;
                d.c2x *= sx;
                d.c2y *= sy;
                d.x *= sx;
                d.y *= sy;
                break;
            case DrawOp.PathStroke:
                d.param *= sAvg;
                break;
            case DrawOp.ClipPop:
            case DrawOp.PathBegin:
            case DrawOp.PathClose:
            case DrawOp.PathFill:
                break;
            }
        }
    }
}

unittest
{
    DisplayList list;
    list.strokeBorders(10, 20, 100, 40, 8, [
        BorderLayer.solid(ColorRgba.rgb(40, 40, 44), 1f, 0f),
        BorderLayer.gradient(ColorRgba.rgba(255, 255, 255, 90), ColorRgba.rgba(255, 255, 255, 0), 1f, 90f, 1f),
    ]);
    assert(list.cmds.length == 2);
    assert(!list.cmds[0].hasGradient && list.cmds[0].cornerRadius == 8);
    assert(list.cmds[1].hasGradient && list.cmds[1].x == 11 && list.cmds[1].w == 98 && list.cmds[1].cornerRadius == 7);

    list.clear();
    list.strokeOutline(10, 20, 100, 40, 6, OutlineStyle.solid(ColorRgba.rgb(59, 130, 246), 1.5f, 2.0f));
    assert(list.cmds.length == 1);
    assert(list.cmds[0].x == 8 && list.cmds[0].y == 18 && list.cmds[0].w == 104 && list.cmds[0].h == 44);
    assert(list.cmds[0].cornerRadius == 8);

    list.clear();
    list.strokeOutline(10, 20, 100, 40, 6, OutlineStyle.solid(ColorRgba.rgb(59, 130, 246), 1.5f, -0.5f));
    assert(list.cmds.length == 1);
    assert(list.cmds[0].x == 10.5f && list.cmds[0].w == 99 && list.cmds[0].cornerRadius == 5.5f);

    list.applyContentScale(ScaleFactor.uniform(1.5f));
    assert(list.cmds[0].w > 148 && list.cmds[0].w < 149);

    // Per-corner rounded rect fast paths and asymmetric path emission
    list.clear();
    list.fillCornerRoundedRect(0, 0, 100, 30, 0, 0, 0, 0, ColorRgba.rgb(10, 20, 30));
    assert(list.cmds.length == 1 && list.cmds[0].op == DrawOp.FillRect);

    list.clear();
    list.fillCornerRoundedRect(0, 0, 100, 30, 6, 6, 6, 6, ColorRgba.rgb(10, 20, 30));
    assert(list.cmds.length == 1 && list.cmds[0].op == DrawOp.FillRoundedRect && list.cmds[0].param == 6);

    list.clear();
    list.fillCornerRoundedRect(0, 0, 100, 30, 6, 0, 0, 6, ColorRgba.rgb(10, 20, 30));
    assert(list.cmds.length > 4 && list.cmds[0].op == DrawOp.PathBegin && list.cmds[$ - 1].op == DrawOp.PathFill);
    int quadCount = 0;
    foreach (ref cmd; list.cmds)
        if (cmd.op == DrawOp.PathQuadTo)
            quadCount++;
    assert(quadCount == 2);

    // Rounded clip, radial fills, blurred rounded rect, and applyContentScale
    list.clear();
    list.clipPushRounded(10, 20, 100, 50, 12);
    list.fillRadialRect(10, 20, 100, 50, 60, 45, 40,
        ColorRgba.rgba(255, 255, 255, 200), ColorRgba.rgba(255, 255, 255, 0), 0.5f);
    list.fillRadialRoundedRect(10, 20, 100, 50, 8, 60, 45, 40,
        ColorRgba.rgba(255, 255, 255, 200), ColorRgba.rgba(255, 255, 255, 0));
    list.fillRadialCircle(50, 50, 20,
        ColorRgba.rgba(100, 200, 255, 255), ColorRgba.rgba(100, 200, 255, 0));
    list.fillBlurredRoundedRect(10, 20, 100, 50, 10, 6.0f, ColorRgba.rgba(0, 0, 0, 90));
    list.clipPop();
    assert(list.cmds.length == 6);
    assert(list.cmds[0].op == DrawOp.ClipPush && list.cmds[0].cornerRadius == 12);
    assert(list.cmds[1].op == DrawOp.FillRect && list.cmds[1].isRadial && list.cmds[1].radialScaleY == 0.5f);
    assert(list.cmds[2].op == DrawOp.FillRoundedRect && list.cmds[2].isRadial && list.cmds[2].param == 8);
    assert(list.cmds[3].op == DrawOp.FillCircle && list.cmds[3].isRadial);
    assert(list.cmds[4].op == DrawOp.FillRoundedRect && list.cmds[4].blurStdDev == 6.0f);

    list.applyContentScale(ScaleFactor.uniform(2.0f));
    assert(list.cmds[0].cornerRadius == 24);
    assert(list.cmds[1].radialCenterX == 120 && list.cmds[1].radialCenterY == 90 && list.cmds[1].radialRadius == 80);
    assert(list.cmds[1].radialScaleY == 0.5f);
    assert(list.cmds[4].blurStdDev == 12.0f);
}
