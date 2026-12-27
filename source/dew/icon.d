/// Reusable themed multi-slot vector icon primitives for dew/dui.
module dew.icon;

import dew.display_list;
import std.algorithm : min;

/// Semantic color slot for an icon layer; hosts bind these to active theme tokens.
enum IconColorSlot : ubyte
{
    fg,
    muted,
    accent,
    danger,
    success,
    warning,
    custom,
}

/// Vector drawing primitive inside a normalized `viewBox` (typically 24x24).
enum IconOp : ubyte
{
    moveTo,
    lineTo,
    quadTo,
    cubicTo,
    close,
    circle,
    line,
    rect,
}

struct IconPrim
{
    IconOp op;
    float a = 0, b = 0, c = 0, d = 0, e = 0, f = 0;

    static IconPrim moveTo(float x, float y) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.moveTo, x, y);
    }

    static IconPrim lineTo(float x, float y) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.lineTo, x, y);
    }

    static IconPrim quadTo(float cx, float cy, float x, float y) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.quadTo, cx, cy, x, y);
    }

    static IconPrim cubicTo(float c1x, float c1y, float c2x, float c2y, float x, float y) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.cubicTo, c1x, c1y, c2x, c2y, x, y);
    }

    static IconPrim close() @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.close);
    }

    static IconPrim circle(float cx, float cy, float r) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.circle, cx, cy, r);
    }

    static IconPrim line(float x1, float y1, float x2, float y2) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.line, x1, y1, x2, y2);
    }

    static IconPrim rect(float x, float y, float w, float h, float r = 0) @safe @nogc pure nothrow
    {
        return IconPrim(IconOp.rect, x, y, w, h, r);
    }
}

struct IconLayer
{
    IconColorSlot slot = IconColorSlot.fg;
    bool fill;
    float strokeWidth = 1.75f;
    bool roundCap = true;
    ColorRgba customColor;
    immutable(IconPrim)[] prims;
}

struct IconGlyph
{
    string name;
    float viewBox = 24f;
    immutable(IconLayer)[] layers;
}

struct IconPalette
{
    ColorRgba fg = ColorRgba(24, 24, 27, 255);
    ColorRgba muted = ColorRgba(113, 113, 122, 255);
    ColorRgba accent = ColorRgba(37, 99, 235, 255);
    ColorRgba danger = ColorRgba(220, 38, 38, 255);
    ColorRgba success = ColorRgba(22, 163, 74, 255);
    ColorRgba warning = ColorRgba(217, 119, 6, 255);

    ColorRgba resolve(IconColorSlot slot, ColorRgba custom) const @safe @nogc pure nothrow
    {
        final switch (slot)
        {
        case IconColorSlot.fg:
            return fg;
        case IconColorSlot.muted:
            return muted;
        case IconColorSlot.accent:
            return accent;
        case IconColorSlot.danger:
            return danger;
        case IconColorSlot.success:
            return success;
        case IconColorSlot.warning:
            return warning;
        case IconColorSlot.custom:
            return custom;
        }
    }
}

/// Emit draw commands for `glyph` scaled proportionally inside `(x, y, w, h)`.
void emitIcon(ref DisplayList list, const(IconGlyph)* glyph, float x, float y, float w, float h,
    const ref IconPalette palette) @safe nothrow
{
    if (glyph is null || w <= 0 || h <= 0)
        return;
    const vb = glyph.viewBox > 0 ? glyph.viewBox : 24f;
    const box = min(w, h);
    const ox = x + (w - box) * 0.5f;
    const oy = y + (h - box) * 0.5f;
    const s = box / vb;

    float sx(float vx) @safe @nogc pure nothrow { return ox + vx * s; }
    float sy(float vy) @safe @nogc pure nothrow { return oy + vy * s; }

    foreach (ref layer; glyph.layers)
    {
        const col = palette.resolve(layer.slot, layer.customColor);
        const sw = layer.strokeWidth * s;
        bool inPath = false;
        float curX = 0, curY = 0;

        void flushPath()
        {
            if (!inPath)
                return;
            if (layer.fill)
                list.pathFill(col);
            else
                list.pathStroke(sw > 0.5f ? sw : 0.5f, col, layer.roundCap);
            inPath = false;
        }

        void ensurePath()
        {
            if (!inPath)
            {
                list.pathBegin();
                inPath = true;
            }
        }

        foreach (ref p; layer.prims)
        {
            final switch (p.op)
            {
            case IconOp.moveTo:
                if (inPath && !layer.fill)
                    flushPath();
                ensurePath();
                curX = sx(p.a);
                curY = sy(p.b);
                list.pathMoveTo(curX, curY);
                break;
            case IconOp.lineTo:
                ensurePath();
                curX = sx(p.a);
                curY = sy(p.b);
                list.pathLineTo(curX, curY);
                break;
            case IconOp.quadTo:
                ensurePath();
                {
                    const cx = sx(p.a), cy = sy(p.b);
                    const x1 = sx(p.c), y1 = sy(p.d);
                    list.pathQuadTo(cx, cy, x1, y1);
                    curX = x1;
                    curY = y1;
                }
                break;
            case IconOp.cubicTo:
                ensurePath();
                {
                    const c1x = sx(p.a), c1y = sy(p.b);
                    const c2x = sx(p.c), c2y = sy(p.d);
                    const x1 = sx(p.e), y1 = sy(p.f);
                    list.pathCubicTo(c1x, c1y, c2x, c2y, x1, y1);
                    curX = x1;
                    curY = y1;
                }
                break;
            case IconOp.close:
                if (inPath)
                {
                    list.pathClose();
                    flushPath();
                }
                break;
            case IconOp.circle:
                flushPath();
                if (layer.fill)
                    list.fillCircle(sx(p.a), sy(p.b), p.c * s, col);
                else
                    list.strokeCircle(sx(p.a), sy(p.b), p.c * s, sw > 0.5f ? sw : 0.5f, col);
                break;
            case IconOp.line:
                flushPath();
                list.line(sx(p.a), sy(p.b), sx(p.c), sy(p.d), sw > 0.5f ? sw : 0.5f, col);
                break;
            case IconOp.rect:
                flushPath();
                if (list.hasRotation())
                {
                    const rx = sx(p.a), ry = sy(p.b), rw = p.c * s, rh = p.d * s;
                    const rr = min(p.e * s, min(rw, rh) * 0.5f);
                    list.pathBegin();
                    if (rr > 0.01f)
                    {
                        list.pathMoveTo(rx + rr, ry);
                        list.pathLineTo(rx + rw - rr, ry);
                        list.pathQuadTo(rx + rw, ry, rx + rw, ry + rr);
                        list.pathLineTo(rx + rw, ry + rh - rr);
                        list.pathQuadTo(rx + rw, ry + rh, rx + rw - rr, ry + rh);
                        list.pathLineTo(rx + rr, ry + rh);
                        list.pathQuadTo(rx, ry + rh, rx, ry + rh - rr);
                        list.pathLineTo(rx, ry + rr);
                        list.pathQuadTo(rx, ry, rx + rr, ry);
                    }
                    else
                    {
                        list.pathMoveTo(rx, ry);
                        list.pathLineTo(rx + rw, ry);
                        list.pathLineTo(rx + rw, ry + rh);
                        list.pathLineTo(rx, ry + rh);
                    }
                    list.pathClose();
                    if (layer.fill)
                        list.pathFill(col);
                    else
                        list.pathStroke(sw > 0.5f ? sw : 0.5f, col, layer.roundCap);
                }
                else if (layer.fill)
                    list.fillRoundedRect(sx(p.a), sy(p.b), p.c * s, p.d * s, p.e * s, col);
                else
                    list.strokeRoundedRect(sx(p.a), sy(p.b), p.c * s, p.d * s, p.e * s, col, sw > 0.5f ? sw : 0.5f);
                break;
            }
        }
        flushPath();
    }
}

// ---------------------------------------------------------------------------
// Built-in standard chrome vector icons (24x24 viewBox)
// ---------------------------------------------------------------------------

/// Unmistakable Sun: small filled core + wide gap + 8 slender separated rays.
static immutable IconGlyph iconSun = IconGlyph("sun", 24f, [
    IconLayer(IconColorSlot.fg, true, 0f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 3.6f),
    ]),
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.line(12f, 2.0f, 12f, 5.1f),
        IconPrim.line(12f, 18.9f, 12f, 22.0f),
        IconPrim.line(2.0f, 12f, 5.1f, 12f),
        IconPrim.line(18.9f, 12f, 22.0f, 12f),
        IconPrim.line(4.93f, 4.93f, 7.12f, 7.12f),
        IconPrim.line(16.88f, 16.88f, 19.07f, 19.07f),
        IconPrim.line(4.93f, 19.07f, 7.12f, 16.88f),
        IconPrim.line(16.88f, 7.12f, 19.07f, 4.93f),
    ]),
]);

/// Crisp crescent Moon.
static immutable IconGlyph iconMoon = IconGlyph("moon", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.85f, true, ColorRgba.init, [
        IconPrim.moveTo(20.5f, 14.2f),
        IconPrim.cubicTo(19.2f, 18.4f, 14.9f, 21.0f, 10.4f, 20.2f),
        IconPrim.cubicTo(6.1f, 19.4f, 3.2f, 15.3f, 4.0f, 10.9f),
        IconPrim.cubicTo(4.7f, 6.9f, 8.0f, 4.0f, 11.9f, 3.7f),
        IconPrim.cubicTo(9.8f, 6.7f, 10.1f, 11.0f, 12.7f, 13.5f),
        IconPrim.cubicTo(15.0f, 15.6f, 18.0f, 15.8f, 20.5f, 14.2f),
        IconPrim.close(),
    ]),
]);

// Clean 8-tooth continuous cog contour (kept simple & geometric for crisp rendering).
static immutable IconGlyph iconSettingsCog = IconGlyph("settings-cog", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.circle(12f, 12f, 2.9f),
        IconPrim.moveTo(10.6f, 2.5f),
        IconPrim.lineTo(13.4f, 2.5f),
        IconPrim.lineTo(13.9f, 4.9f),
        IconPrim.lineTo(15.7f, 5.6f),
        IconPrim.lineTo(17.7f, 4.3f),
        IconPrim.lineTo(19.7f, 6.3f),
        IconPrim.lineTo(18.4f, 8.3f),
        IconPrim.lineTo(19.1f, 10.1f),
        IconPrim.lineTo(21.5f, 10.6f),
        IconPrim.lineTo(21.5f, 13.4f),
        IconPrim.lineTo(19.1f, 13.9f),
        IconPrim.lineTo(18.4f, 15.7f),
        IconPrim.lineTo(19.7f, 17.7f),
        IconPrim.lineTo(17.7f, 19.7f),
        IconPrim.lineTo(15.7f, 18.4f),
        IconPrim.lineTo(13.9f, 19.1f),
        IconPrim.lineTo(13.4f, 21.5f),
        IconPrim.lineTo(10.6f, 21.5f),
        IconPrim.lineTo(10.1f, 19.1f),
        IconPrim.lineTo(8.3f, 18.4f),
        IconPrim.lineTo(6.3f, 19.7f),
        IconPrim.lineTo(4.3f, 17.7f),
        IconPrim.lineTo(5.6f, 15.7f),
        IconPrim.lineTo(4.9f, 13.9f),
        IconPrim.lineTo(2.5f, 13.4f),
        IconPrim.lineTo(2.5f, 10.6f),
        IconPrim.lineTo(4.9f, 10.1f),
        IconPrim.lineTo(5.6f, 8.3f),
        IconPrim.lineTo(4.3f, 6.3f),
        IconPrim.lineTo(6.3f, 4.3f),
        IconPrim.lineTo(8.3f, 5.6f),
        IconPrim.lineTo(10.1f, 4.9f),
        IconPrim.close(),
    ]),
]);

alias iconSettings = iconSettingsCog;

/// Feedback speech bubble with subtle muted lines.
static immutable IconGlyph iconFeedback = IconGlyph("feedback", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(4f, 5f),
        IconPrim.lineTo(20f, 5f),
        IconPrim.quadTo(21f, 5f, 21f, 6f),
        IconPrim.lineTo(21f, 16f),
        IconPrim.quadTo(21f, 17f, 20f, 17f),
        IconPrim.lineTo(9f, 17f),
        IconPrim.lineTo(4.5f, 20.5f),
        IconPrim.lineTo(4.5f, 17f),
        IconPrim.lineTo(4f, 17f),
        IconPrim.quadTo(3f, 17f, 3f, 16f),
        IconPrim.lineTo(3f, 6f),
        IconPrim.quadTo(3f, 5f, 4f, 5f),
        IconPrim.close(),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.7f, true, ColorRgba.init, [
        IconPrim.line(7.5f, 9.5f, 16.5f, 9.5f),
        IconPrim.line(7.5f, 12.8f, 13.5f, 12.8f),
    ]),
]);

static immutable IconGlyph iconBack = IconGlyph("back", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.9f, true, ColorRgba.init, [
        IconPrim.line(19f, 12f, 5f, 12f),
        IconPrim.moveTo(11f, 6f),
        IconPrim.lineTo(5f, 12f),
        IconPrim.lineTo(11f, 18f),
    ]),
]);

static immutable IconGlyph iconForward = IconGlyph("forward", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.9f, true, ColorRgba.init, [
        IconPrim.line(5f, 12f, 19f, 12f),
        IconPrim.moveTo(13f, 6f),
        IconPrim.lineTo(19f, 12f),
        IconPrim.lineTo(13f, 18f),
    ]),
]);

static immutable IconGlyph iconChevronRight = IconGlyph("chevron-right", 24f, [
    IconLayer(IconColorSlot.muted, false, 1.85f, true, ColorRgba.init, [
        IconPrim.moveTo(9f, 6f),
        IconPrim.lineTo(15f, 12f),
        IconPrim.lineTo(9f, 18f),
    ]),
]);

static immutable IconGlyph iconHome = IconGlyph("home", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.moveTo(3.5f, 11.2f),
        IconPrim.lineTo(12f, 4f),
        IconPrim.lineTo(20.5f, 11.2f),
        IconPrim.moveTo(6f, 9.5f),
        IconPrim.lineTo(6f, 20f),
        IconPrim.lineTo(18f, 20f),
        IconPrim.lineTo(18f, 9.5f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.7f, true, ColorRgba.init, [
        IconPrim.moveTo(10f, 20f),
        IconPrim.lineTo(10f, 14.2f),
        IconPrim.lineTo(14f, 14.2f),
        IconPrim.lineTo(14f, 20f),
    ]),
]);

static immutable IconGlyph iconFolder = IconGlyph("folder", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(3f, 6.5f),
        IconPrim.lineTo(9.5f, 6.5f),
        IconPrim.lineTo(11.5f, 8.8f),
        IconPrim.lineTo(20.5f, 8.8f),
        IconPrim.lineTo(20.5f, 19f),
        IconPrim.lineTo(3f, 19f),
        IconPrim.close(),
    ]),
]);

static immutable IconGlyph iconSearch = IconGlyph("search", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.circle(10.5f, 10.5f, 6.0f),
        IconPrim.line(15.0f, 15.0f, 20.5f, 20.5f),
    ]),
]);

static immutable IconGlyph iconRefresh = IconGlyph("refresh", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.moveTo(4f, 11f),
        IconPrim.cubicTo(4.6f, 6.8f, 8.2f, 4f, 12.5f, 4.2f),
        IconPrim.cubicTo(16.1f, 4.4f, 19.0f, 6.8f, 19.8f, 10f),
        IconPrim.moveTo(16f, 10f),
        IconPrim.lineTo(20f, 10f),
        IconPrim.lineTo(20f, 6f),
        IconPrim.moveTo(20f, 13f),
        IconPrim.cubicTo(19.4f, 17.2f, 15.8f, 20f, 11.5f, 19.8f),
        IconPrim.cubicTo(7.9f, 19.6f, 5.0f, 17.2f, 4.2f, 14f),
    ]),
]);

static immutable IconGlyph iconInspect = IconGlyph("inspect", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.75f, true, ColorRgba.init, [
        IconPrim.rect(3.5f, 4.5f, 17f, 15f, 2f),
        IconPrim.line(3.5f, 9f, 20.5f, 9f),
    ]),
    IconLayer(IconColorSlot.accent, false, 1.75f, true, ColorRgba.init, [
        IconPrim.moveTo(9f, 12.5f),
        IconPrim.lineTo(6.8f, 14.5f),
        IconPrim.lineTo(9f, 16.5f),
        IconPrim.moveTo(15f, 12.5f),
        IconPrim.lineTo(17.2f, 14.5f),
        IconPrim.lineTo(15f, 16.5f),
        IconPrim.line(13f, 12f, 11f, 17f),
    ]),
]);

static immutable IconGlyph iconZoomIn = IconGlyph("zoom-in", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.circle(10.5f, 10.5f, 6f),
        IconPrim.line(15f, 15f, 20.5f, 20.5f),
        IconPrim.line(8f, 10.5f, 13f, 10.5f),
        IconPrim.line(10.5f, 8f, 10.5f, 13f),
    ]),
]);

static immutable IconGlyph iconZoomOut = IconGlyph("zoom-out", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.8f, true, ColorRgba.init, [
        IconPrim.circle(10.5f, 10.5f, 6f),
        IconPrim.line(15f, 15f, 20.5f, 20.5f),
        IconPrim.line(8f, 10.5f, 13f, 10.5f),
    ]),
]);

// Window caption controls (Windows 11 crisp 24x24 icons)
static immutable IconGlyph iconWinMinimize = IconGlyph("win-min", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.6f, true, ColorRgba.init, [
        IconPrim.line(6f, 12f, 18f, 12f),
    ]),
]);

static immutable IconGlyph iconWinMaximize = IconGlyph("win-max", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.55f, true, ColorRgba.init, [
        IconPrim.rect(6.5f, 6.5f, 11f, 11f, 0f),
    ]),
]);

static immutable IconGlyph iconWinRestore = IconGlyph("win-restore", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.55f, true, ColorRgba.init, [
        IconPrim.rect(6f, 8.5f, 9.5f, 9.5f, 0f),
        IconPrim.moveTo(8.5f, 8.5f),
        IconPrim.lineTo(8.5f, 6f),
        IconPrim.lineTo(18f, 6f),
        IconPrim.lineTo(18f, 15.5f),
        IconPrim.lineTo(15.5f, 15.5f),
    ]),
]);

static immutable IconGlyph iconWinClose = IconGlyph("win-close", 24f, [
    IconLayer(IconColorSlot.fg, false, 1.65f, true, ColorRgba.init, [
        IconPrim.line(6.5f, 6.5f, 17.5f, 17.5f),
        IconPrim.line(17.5f, 6.5f, 6.5f, 17.5f),
    ]),
]);

unittest
{
    DisplayList list;
    IconPalette pal;
    emitIcon(list, &iconSun, 10, 20, 24, 24, pal);
    assert(list.cmds.length == 9); // 1 filled core + 8 rays
    list.clear();
    emitIcon(list, &iconSettingsCog, 0, 0, 16, 16, pal);
    assert(list.cmds.length > 5);
}
