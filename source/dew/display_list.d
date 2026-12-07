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

    void strokeRect(float x, float y, float w, float h, ColorRgba c, float width = 1) @safe nothrow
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
        cmds ~= d;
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

    void pathStroke(float width, ColorRgba c) @safe nothrow
    {
        DrawCmd d;
        d.op = DrawOp.PathStroke;
        d.param = width * xformScale();
        d.color = c;
        cmds ~= d;
    }

    /// RGBA8 unpremultiplied, row-major `srcW * srcH * 4` bytes.
    void imageBlit(float x, float y, float dstW, float dstH,
        uint srcW, uint srcH, const(ubyte)[] pixels) @safe nothrow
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
