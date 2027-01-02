/// Layout and style units for dew.
module dew.units;

/// Length with unit tag.
///
/// `Kind.Px` is a **logical** pixel (DIP). Physical framebuffer pixels are
/// obtained via `dew.scale.ScaleFactor` on the paint path — do not bake DPI
/// into widget declarations.
struct Length
{
    float value = 0;
    enum Kind : ubyte { Px, Percent, Auto }
    Kind kind = Kind.Auto;

    static Length px(float v) @safe @nogc pure nothrow
    {
        return Length(v, Kind.Px);
    }

    static Length percent(float v) @safe @nogc pure nothrow
    {
        return Length(v, Kind.Percent);
    }

    static Length auto_() @safe @nogc pure nothrow
    {
        return Length(0, Kind.Auto);
    }

    float resolve(float parent) const @safe @nogc pure nothrow
    {
        final switch (kind)
        {
        case Kind.Px: return value;
        case Kind.Percent: return parent * (value / 100.0f);
        case Kind.Auto: return float.nan;
        }
    }
}

/// UFCS helpers: `12.px`, `50.percent`.
Length px(float v) @safe @nogc pure nothrow { return Length.px(v); }
Length percent(float v) @safe @nogc pure nothrow { return Length.percent(v); }

enum AlignItems : ubyte
{
    Start,
    Center,
    End,
    Stretch,
}

enum JustifyContent : ubyte
{
    Start,
    Center,
    End,
    SpaceBetween,
    SpaceAround,
}

enum Axis : ubyte
{
    Horizontal,
    Vertical,
}

enum FlexWrap : ubyte
{
    NoWrap,
    Wrap,
}

/// Box overflow / containment behavior (`auto_` does not clip non-scroll containers; set `clip`/`hidden` to clip).
enum Overflow : ubyte
{
    auto_,
    clip,
    hidden,
    visible,
}

/// Window frame mode for desktop hosts (`native_` OS titlebar vs `rimless` custom chrome).
enum WindowChromeMode : ubyte
{
    native_,
    rimless,
}

/// Non-client hit-test role for rimless window regions (`WM_NCHITTEST` / Wayland drag).
enum HitTestRole : ubyte
{
    client,
    caption,
    closeButton,
    minimizeButton,
    maximizeButton,
}

/// How a node participates in pointer, wheel, cursor, and context-menu hit testing.
enum HitTestMode : ubyte
{
    /// Recurse into children. Capture this node only when it is interactive.
    descend,
    /// Descendants may capture. If none do and the point is inside, this node absorbs the hit.
    block,
    /// This subtree is invisible to hit testing.
    ignore,
}

/// 2D affine transform applied around a node's normalized origin `(originX, originY)` (0..1).
struct Transform2D
{
    float scaleX = 1.0f;
    float scaleY = 1.0f;
    float translateX = 0.0f;
    float translateY = 0.0f;
    float rotateRad = 0.0f;
    float originX = 0.5f;
    float originY = 0.5f;

    static Transform2D identity() @safe @nogc pure nothrow
    {
        return Transform2D.init;
    }

    static Transform2D scale(float s) @safe @nogc pure nothrow
    {
        Transform2D t;
        t.scaleX = s;
        t.scaleY = s;
        return t;
    }

    static Transform2D scale(float sx, float sy) @safe @nogc pure nothrow
    {
        Transform2D t;
        t.scaleX = sx;
        t.scaleY = sy;
        return t;
    }

    static Transform2D translate(float tx, float ty) @safe @nogc pure nothrow
    {
        Transform2D t;
        t.translateX = tx;
        t.translateY = ty;
        return t;
    }

    static Transform2D rotate(float rad) @safe @nogc pure nothrow
    {
        Transform2D t;
        t.rotateRad = rad;
        return t;
    }

    static Transform2D composeTR(float tx, float ty, float rad, float sx = 1.0f, float sy = 1.0f) @safe @nogc pure nothrow
    {
        Transform2D t;
        t.translateX = tx;
        t.translateY = ty;
        t.rotateRad = rad;
        t.scaleX = sx;
        t.scaleY = sy;
        return t;
    }

    bool isIdentity(float eps = 1e-4f) const @safe @nogc pure nothrow
    {
        import std.math : abs;

        return abs(scaleX - 1.0f) <= eps
            && abs(scaleY - 1.0f) <= eps
            && abs(translateX) <= eps
            && abs(translateY) <= eps
            && abs(rotateRad) <= eps;
    }

    Transform2D compose(Transform2D child) const @safe @nogc pure nothrow
    {
        Transform2D out_;
        out_.scaleX = scaleX * child.scaleX;
        out_.scaleY = scaleY * child.scaleY;
        out_.translateX = translateX + child.translateX * scaleX;
        out_.translateY = translateY + child.translateY * scaleY;
        out_.rotateRad = rotateRad + child.rotateRad;
        out_.originX = child.originX;
        out_.originY = child.originY;
        return out_;
    }

    /// Transform a logical point `(x, y)` relative to the node box `(boxX, boxY, boxW, boxH)`.
    void applyPoint(ref float x, ref float y, float boxX, float boxY, float boxW, float boxH) const @safe @nogc pure nothrow
    {
        if (isIdentity())
            return;
        import std.math : cos, sin;

        const ox = boxX + boxW * originX;
        const oy = boxY + boxH * originY;
        float lx = (x - ox) * scaleX;
        float ly = (y - oy) * scaleY;
        if (rotateRad != 0)
        {
            const c = cos(rotateRad);
            const s = sin(rotateRad);
            const rx = lx * c - ly * s;
            const ry = lx * s + ly * c;
            lx = rx;
            ly = ry;
        }
        x = ox + lx + translateX;
        y = oy + ly + translateY;
    }

    /// Inverse-transform a pointer coordinate `(x, y)` into the node's local space for hit testing.
    void inversePoint(ref float x, ref float y, float boxX, float boxY, float boxW, float boxH) const @safe @nogc pure nothrow
    {
        if (isIdentity())
            return;
        import std.math : cos, sin;

        const ox = boxX + boxW * originX;
        const oy = boxY + boxH * originY;
        float lx = x - ox - translateX;
        float ly = y - oy - translateY;
        if (rotateRad != 0)
        {
            const c = cos(-rotateRad);
            const s = sin(-rotateRad);
            const rx = lx * c - ly * s;
            const ry = lx * s + ly * c;
            lx = rx;
            ly = ry;
        }
        if (scaleX != 0)
            lx /= scaleX;
        if (scaleY != 0)
            ly /= scaleY;
        x = ox + lx;
        y = oy + ly;
    }
}

unittest
{
    auto t = Transform2D.scale(2.0f).compose(Transform2D.translate(5, 10));
    float x = 60, y = 70;
    t.applyPoint(x, y, 0, 0, 100, 100);
    t.inversePoint(x, y, 0, 0, 100, 100);
    assert(x > 59.9f && x < 60.1f);
    assert(y > 69.9f && y < 70.1f);
}
