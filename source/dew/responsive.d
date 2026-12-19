/// Responsive logical-pixel size classes, DPI-aware viewport metrics, and custom nested size cases.
module dew.responsive;

import dew.scale : ScaleFactor, contentScaleFromDpiUniform;

/// Canonical built-in responsive size presets evaluated in **logical pixels**.
///
/// A 4K (3840x2160) monitor at 200% OS scaling has a logical width of 1920px (`desktop`),
/// while 4K at 100%-125% scaling has 3072-3840px (`uhd`). Use `minRawWidth` / `minScale`
/// qualifiers when you need to distinguish crisp HiDPI hardware inside `desktop`.
enum SizeClass : ubyte
{
    mobile,   /// [0, 640) logical px
    tablet,   /// [640, 1024) logical px
    desktop,  /// [1024, 2560) logical px
    uhd,      /// [2560, +inf) logical px (4K+ / ultrawide logical canvas)
}

enum Orientation : ubyte
{
    any,
    portrait,
    landscape,
}

/// Canonical logical-pixel range bounds.
enum float mobileMaxLogicalWidth = 640f;
enum float tabletMaxLogicalWidth = 1024f;
enum float desktopMaxLogicalWidth = 2560f;

/// Viewport snapshot pairing logical DIPs with raw physical pixels and scale/DPI.
struct ViewportMetrics
{
    float logicalWidth = 1280f;
    float logicalHeight = 720f;
    float rawWidth = 1280f;
    float rawHeight = 720f;
    ScaleFactor scale = ScaleFactor.identity;
    uint dpi = 96;

    static ViewportMetrics fromLogical(float w, float h, ScaleFactor s = ScaleFactor.identity) @safe @nogc pure nothrow
    {
        const sx = s.x > 0 ? s.x : 1.0f;
        const sy = s.y > 0 ? s.y : 1.0f;
        const sc = ScaleFactor(sx, sy);
        const avg = sc.average;
        return ViewportMetrics(w, h, w * sx, h * sy, sc, cast(uint)(avg * 96f + 0.5f));
    }

    static ViewportMetrics fromPhysical(float rawW, float rawH, ScaleFactor s = ScaleFactor.identity) @safe @nogc pure nothrow
    {
        const sx = s.x > 0 ? s.x : 1.0f;
        const sy = s.y > 0 ? s.y : 1.0f;
        const sc = ScaleFactor(sx, sy);
        const avg = sc.average;
        return ViewportMetrics(rawW / sx, rawH / sy, rawW, rawH, sc, cast(uint)(avg * 96f + 0.5f));
    }

    static ViewportMetrics fromDpi(float rawW, float rawH, uint dpi) @safe @nogc pure nothrow
    {
        const sc = contentScaleFromDpiUniform(dpi > 0 ? dpi : 96);
        auto vm = fromPhysical(rawW, rawH, sc);
        vm.dpi = dpi > 0 ? dpi : 96;
        return vm;
    }

    SizeClass sizeClass() const @safe @nogc pure nothrow
    {
        if (logicalWidth < mobileMaxLogicalWidth)
            return SizeClass.mobile;
        if (logicalWidth < tabletMaxLogicalWidth)
            return SizeClass.tablet;
        if (logicalWidth < desktopMaxLogicalWidth)
            return SizeClass.desktop;
        return SizeClass.uhd;
    }

    Orientation orientation() const @safe @nogc pure nothrow
    {
        return logicalHeight > logicalWidth ? Orientation.portrait : Orientation.landscape;
    }
}

/// Canonical string name of a built-in `SizeClass`.
string sizeClassName(SizeClass sc) @safe @nogc pure nothrow
{
    final switch (sc)
    {
    case SizeClass.mobile:
        return "mobile";
    case SizeClass.tablet:
        return "tablet";
    case SizeClass.desktop:
        return "desktop";
    case SizeClass.uhd:
        return "uhd";
    }
}

/// Definition of a canonical or user-defined reusable named size-case.
struct SizeCaseDef
{
    string name;
    string parentName;
    bool hasMinWidth;
    float minWidth = 0;
    bool hasMaxWidth;
    float maxWidth = 0;
    bool hasMinHeight;
    float minHeight = 0;
    bool hasMaxHeight;
    float maxHeight = 0;
    bool hasMinRawWidth;
    float minRawWidth = 0;
    bool hasMinScale;
    float minScale = 0;
    Orientation orientation = Orientation.any;

    bool matchesSelf(const ViewportMetrics vp) const @safe @nogc pure nothrow
    {
        if (hasMinWidth && vp.logicalWidth < minWidth)
            return false;
        if (hasMaxWidth && vp.logicalWidth > maxWidth)
            return false;
        if (hasMinHeight && vp.logicalHeight < minHeight)
            return false;
        if (hasMaxHeight && vp.logicalHeight > maxHeight)
            return false;
        if (hasMinRawWidth && vp.rawWidth < minRawWidth)
            return false;
        if (hasMinScale && vp.scale.average < minScale)
            return false;
        if (orientation != Orientation.any && vp.orientation() != orientation)
            return false;
        return true;
    }

    int ownQualifierCount() const @safe @nogc pure nothrow
    {
        int q = 0;
        if (hasMinWidth) q++;
        if (hasMaxWidth) q++;
        if (hasMinHeight) q++;
        if (hasMaxHeight) q++;
        if (hasMinRawWidth) q++;
        if (hasMinScale) q++;
        if (orientation != Orientation.any) q++;
        return q;
    }
}

/// CTFE-friendly registry of canonical and user-defined named size-cases.
struct SizeCaseRegistry
{
    SizeCaseDef[] defs;

    static SizeCaseRegistry withDefaults() @safe pure
    {
        SizeCaseRegistry r;
        r.seedDefaults();
        return r;
    }

    void seedDefaults() @safe pure
    {
        if (findIndex("mobile") < 0)
        {
            SizeCaseDef d;
            d.name = "mobile";
            d.hasMinWidth = true;
            d.minWidth = 0f;
            d.hasMaxWidth = true;
            d.maxWidth = mobileMaxLogicalWidth - 0.001f;
            defs ~= d;
        }
        if (findIndex("tablet") < 0)
        {
            SizeCaseDef d;
            d.name = "tablet";
            d.hasMinWidth = true;
            d.minWidth = mobileMaxLogicalWidth;
            d.hasMaxWidth = true;
            d.maxWidth = tabletMaxLogicalWidth - 0.001f;
            defs ~= d;
        }
        if (findIndex("desktop") < 0)
        {
            SizeCaseDef d;
            d.name = "desktop";
            d.hasMinWidth = true;
            d.minWidth = tabletMaxLogicalWidth;
            d.hasMaxWidth = true;
            d.maxWidth = desktopMaxLogicalWidth - 0.001f;
            defs ~= d;
        }
        if (findIndex("uhd") < 0)
        {
            SizeCaseDef d;
            d.name = "uhd";
            d.hasMinWidth = true;
            d.minWidth = desktopMaxLogicalWidth;
            defs ~= d;
        }
    }

    sizediff_t findIndex(string name) const @safe @nogc pure nothrow
    {
        foreach (i, ref d; defs)
            if (d.name == name)
                return cast(sizediff_t) i;
        return -1;
    }

    bool has(string name) const @safe @nogc pure nothrow
    {
        return findIndex(name) >= 0;
    }

    /// Define or replace a custom size-case. Returns false (and sets `err`) on invalid parent or cycle.
    bool define(SizeCaseDef def, out string err) @safe pure
    {
        if (!def.name.length)
        {
            err = "size-case name must not be empty";
            return false;
        }
        if (def.parentName.length)
        {
            if (def.parentName == def.name)
            {
                err = "size-case '" ~ def.name ~ "' cannot inherit from itself";
                return false;
            }
            if (!has(def.parentName))
            {
                err = "unknown parent size-case '" ~ def.parentName ~ "' for '" ~ def.name ~ "'";
                return false;
            }
            // Check for cycle walking ancestor chain from parentName
            string cur = def.parentName;
            foreach (_; 0 .. defs.length + 2)
            {
                if (!cur.length)
                    break;
                if (cur == def.name)
                {
                    err = "cycle detected in size-case hierarchy involving '" ~ def.name ~ "'";
                    return false;
                }
                const idx = findIndex(cur);
                if (idx < 0)
                    break;
                cur = defs[idx].parentName;
            }
        }
        const existing = findIndex(def.name);
        if (existing >= 0)
            defs[existing] = def;
        else
            defs ~= def;
        return true;
    }

    /// Evaluate whether `vp` matches `name` and every ancestor in its parent chain.
    bool matches(string name, const ViewportMetrics vp) const @safe @nogc pure nothrow
    {
        string cur = name;
        foreach (_; 0 .. defs.length + 1)
        {
            if (!cur.length)
                return true;
            const idx = findIndex(cur);
            if (idx < 0)
                return false;
            if (!defs[idx].matchesSelf(vp))
                return false;
            cur = defs[idx].parentName;
        }
        return false;
    }

    /// Higher specificity wins: canonical preset = 1, custom child = parent + 1 + qualifier count.
    int specificity(string name) const @safe @nogc pure nothrow
    {
        int total = 0;
        string cur = name;
        foreach (_; 0 .. defs.length + 1)
        {
            if (!cur.length)
                break;
            const idx = findIndex(cur);
            if (idx < 0)
                break;
            if (!defs[idx].parentName.length && isCanonical(defs[idx].name))
                total += 1;
            else
                total += 2 + defs[idx].ownQualifierCount();
            cur = defs[idx].parentName;
        }
        return total;
    }

    static bool isCanonical(string name) @safe @nogc pure nothrow
    {
        return name == "mobile" || name == "tablet" || name == "desktop" || name == "uhd";
    }
}

unittest
{
    auto reg = SizeCaseRegistry.withDefaults();

    // 4K @ 200% DPI -> 1920x1080 logical (desktop) with rawWidth=3840, scale=2.0
    const vp4k200 = ViewportMetrics.fromDpi(3840, 2160, 192);
    assert(vp4k200.logicalWidth > 1919 && vp4k200.logicalWidth < 1921);
    assert(vp4k200.sizeClass() == SizeClass.desktop);
    assert(reg.matches("desktop", vp4k200));
    assert(!reg.matches("uhd", vp4k200));

    // 4K @ 100% DPI -> 3840x2160 logical (uhd)
    const vp4k100 = ViewportMetrics.fromDpi(3840, 2160, 96);
    assert(vp4k100.sizeClass() == SizeClass.uhd);
    assert(reg.matches("uhd", vp4k100));
    assert(!reg.matches("desktop", vp4k100));

    // Mobile & tablet
    assert(reg.matches("mobile", ViewportMetrics.fromLogical(390, 844)));
    assert(reg.matches("tablet", ViewportMetrics.fromLogical(768, 1024)));
    assert(ViewportMetrics.fromLogical(390, 844).orientation() == Orientation.portrait);

    // Custom nested size-case inside desktop
    SizeCaseDef hidpi;
    hidpi.name = "desktop-hidpi-4k";
    hidpi.parentName = "desktop";
    hidpi.hasMinRawWidth = true;
    hidpi.minRawWidth = 3840;
    hidpi.hasMinScale = true;
    hidpi.minScale = 1.5f;
    string err;
    assert(reg.define(hidpi, err), err);
    assert(reg.matches("desktop-hidpi-4k", vp4k200));
    assert(!reg.matches("desktop-hidpi-4k", ViewportMetrics.fromDpi(1920, 1080, 96)));
    assert(!reg.matches("desktop-hidpi-4k", vp4k100));
    assert(reg.specificity("desktop-hidpi-4k") > reg.specificity("desktop"));

    // Cycle & unknown-parent rejection
    SizeCaseDef badParent;
    badParent.name = "bad";
    badParent.parentName = "missing-preset";
    assert(!reg.define(badParent, err));

    SizeCaseDef selfCycle;
    selfCycle.name = "desktop-hidpi-4k";
    selfCycle.parentName = "desktop-hidpi-4k";
    assert(!reg.define(selfCycle, err));
}
