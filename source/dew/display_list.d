/// Flat draw command buffer emitted after layout.
module dew.display_list;

import dew.scale;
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

struct DrawCmd
{
    DrawOp op;
    float x, y, w, h;
    ColorRgba color;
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
    uint srcW, srcH;
    const(ubyte)[] pixels;
}

struct DisplayList
{
    DrawCmd[] cmds;

    private struct ActiveTransform
    {
        Transform2D t;
        float bx, by, bw, bh;
    }

    private ActiveTransform[16] transformStack;
    private size_t transformDepth;

    void clear() @safe nothrow
    {
        cmds.length = 0;
        transformDepth = 0;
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
        d.color = c;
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
        d.color = c;
        d.param = width * xformScale();
        d.cornerRadius = cornerRadius * xformScale();
        cmds ~= d;
    }

    void strokeRoundedRect(float x, float y, float w, float h, float radius, ColorRgba c, float width = 1) @safe nothrow
    {
        strokeRect(x, y, w, h, c, width, radius);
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
        d.color = c;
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
        d.color = c;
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
        d.color = c;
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
        d.color = c;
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
        d.color = c;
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
        d.color = c;
        cmds ~= d;
    }

    void pathStroke(float width, ColorRgba c, bool roundCap = true) @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathStroke;
        d.param = width * xformScale();
        d.color = c;
        d.roundCap = roundCap;
        cmds ~= d;
    }

    /// RGBA8 unpremultiplied, row-major `srcW * srcH * 4` bytes.
    void imageBlit(float x, float y, float dstW, float dstH,
        uint srcW, uint srcH, const(ubyte)[] pixels, float alpha = 1.0f) @safe nothrow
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
        d.alpha = alpha;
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
                d.x *= sx;
                d.y *= sy;
                d.w *= sx;
                d.h *= sy;
                if (d.op == DrawOp.StrokeRect || d.op == DrawOp.FillRoundedRect)
                    d.param *= sAvg;
                if (d.op == DrawOp.StrokeRect)
                    d.cornerRadius *= sAvg;
                break;
            case DrawOp.FillCircle:
                d.x *= sx;
                d.y *= sy;
                d.param *= sAvg;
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
