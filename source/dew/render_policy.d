/// 2D vector and font rendering policy types plus host OS ClearType/font-smoothing probing.
module dew.render_policy;

import dew.color : ColorManagementPolicy;

/// Font rasterization / subpixel smoothing policy.
enum FontSmoothingMode : ubyte
{
    osDefault,
    subpixel,
    subpixelGridFit,
    grayscale,
    aliased,
}

/// 2D vector edge anti-aliasing and gamma blending policy.
enum VectorSmoothingMode : ubyte
{
    osDefault,
    linearAA,
    srgbAA,
    crisp,
}

/// Combined rendering policy attached to `dew.app.App` and `DisplayList`.
struct RenderPolicy
{
    FontSmoothingMode fontSmoothing = FontSmoothingMode.osDefault;
    VectorSmoothingMode vectorSmoothing = VectorSmoothingMode.osDefault;
    ColorManagementPolicy color;
}

/// Host OS capabilities discovered at runtime.
struct HostRenderCapabilities
{
    FontSmoothingMode resolvedFont = FontSmoothingMode.subpixel;
    VectorSmoothingMode resolvedVector = VectorSmoothingMode.srgbAA;
    string summary = "Host OS Default";
}

string fontSmoothingString(FontSmoothingMode m) @safe pure nothrow
{
    final switch (m)
    {
    case FontSmoothingMode.osDefault:
        return "os-default";
    case FontSmoothingMode.subpixel:
        return "subpixel";
    case FontSmoothingMode.subpixelGridFit:
        return "subpixel-grid";
    case FontSmoothingMode.grayscale:
        return "grayscale";
    case FontSmoothingMode.aliased:
        return "aliased";
    }
}

FontSmoothingMode parseFontSmoothingMode(const(char)[] s) @safe pure nothrow
{
    switch (s)
    {
    case "subpixel":
    case "cleartype":
    case "cleartype-natural":
        return FontSmoothingMode.subpixel;
    case "subpixel-grid":
    case "cleartype-grid":
        return FontSmoothingMode.subpixelGridFit;
    case "grayscale":
    case "antialiased":
        return FontSmoothingMode.grayscale;
    case "aliased":
    case "none":
        return FontSmoothingMode.aliased;
    default:
        return FontSmoothingMode.osDefault;
    }
}

string fontSmoothingLabel(FontSmoothingMode m) @safe pure nothrow
{
    final switch (m)
    {
    case FontSmoothingMode.osDefault:
        return "OS Default";
    case FontSmoothingMode.subpixel:
        return "ClearType (Natural)";
    case FontSmoothingMode.subpixelGridFit:
        return "ClearType (Grid-Fit)";
    case FontSmoothingMode.grayscale:
        return "Grayscale";
    case FontSmoothingMode.aliased:
        return "Aliased";
    }
}

string vectorSmoothingString(VectorSmoothingMode m) @safe pure nothrow
{
    final switch (m)
    {
    case VectorSmoothingMode.osDefault:
        return "os-default";
    case VectorSmoothingMode.linearAA:
        return "linear-aa";
    case VectorSmoothingMode.srgbAA:
        return "srgb-aa";
    case VectorSmoothingMode.crisp:
        return "crisp";
    }
}

VectorSmoothingMode parseVectorSmoothingMode(const(char)[] s) @safe pure nothrow
{
    switch (s)
    {
    case "linear-aa":
    case "linear":
        return VectorSmoothingMode.linearAA;
    case "srgb-aa":
    case "srgb":
        return VectorSmoothingMode.srgbAA;
    case "crisp":
    case "aliased":
        return VectorSmoothingMode.crisp;
    default:
        return VectorSmoothingMode.osDefault;
    }
}

string vectorSmoothingLabel(VectorSmoothingMode m) @safe pure nothrow
{
    final switch (m)
    {
    case VectorSmoothingMode.osDefault:
        return "OS Default";
    case VectorSmoothingMode.linearAA:
        return "Linear AA";
    case VectorSmoothingMode.srgbAA:
        return "Standard sRGB";
    case VectorSmoothingMode.crisp:
        return "Crisp";
    }
}

/// Query host OS font smoothing / ClearType settings so `osDefault` inherits native policy.
HostRenderCapabilities detectHostRenderPolicy() @trusted nothrow @nogc
{
    HostRenderCapabilities caps;
    version (Windows)
    {
        import core.sys.windows.windows : BOOL, UINT, SystemParametersInfoW;

        enum UINT SPI_GETFONTSMOOTHING_ = 0x004A;
        enum UINT SPI_GETFONTSMOOTHINGTYPE_ = 0x200A;
        enum UINT SPI_GETFONTSMOOTHINGORIENTATION_ = 0x2012;
        enum UINT FE_FONTSMOOTHINGSTANDARD_ = 1;
        enum UINT FE_FONTSMOOTHINGCLEARTYPE_ = 2;
        enum UINT FE_FONTSMOOTHINGORIENTATIONBGR_ = 0;
        enum UINT FE_FONTSMOOTHINGORIENTATIONRGB_ = 1;

        BOOL enabled = 1;
        SystemParametersInfoW(SPI_GETFONTSMOOTHING_, 0, &enabled, 0);
        if (!enabled)
        {
            caps.resolvedFont = FontSmoothingMode.aliased;
            caps.resolvedVector = VectorSmoothingMode.srgbAA;
            caps.summary = "Windows Font Smoothing Off";
            return caps;
        }

        UINT smoothType = FE_FONTSMOOTHINGCLEARTYPE_;
        SystemParametersInfoW(SPI_GETFONTSMOOTHINGTYPE_, 0, &smoothType, 0);
        if (smoothType == FE_FONTSMOOTHINGCLEARTYPE_)
        {
            UINT orient = FE_FONTSMOOTHINGORIENTATIONRGB_;
            SystemParametersInfoW(SPI_GETFONTSMOOTHINGORIENTATION_, 0, &orient, 0);
            caps.resolvedFont = FontSmoothingMode.subpixel;
            caps.resolvedVector = VectorSmoothingMode.srgbAA;
            caps.summary = orient == FE_FONTSMOOTHINGORIENTATIONBGR_
                ? "Windows ClearType (BGR subpixel)"
                : "Windows ClearType (RGB subpixel)";
            return caps;
        }
        if (smoothType == FE_FONTSMOOTHINGSTANDARD_)
        {
            caps.resolvedFont = FontSmoothingMode.grayscale;
            caps.resolvedVector = VectorSmoothingMode.srgbAA;
            caps.summary = "Windows Standard Grayscale";
            return caps;
        }
        caps.resolvedFont = FontSmoothingMode.subpixel;
        caps.resolvedVector = VectorSmoothingMode.srgbAA;
        caps.summary = "Windows ClearType (RGB subpixel)";
        return caps;
    }
    else
    {
        caps.resolvedFont = FontSmoothingMode.subpixel;
        caps.resolvedVector = VectorSmoothingMode.srgbAA;
        caps.summary = "Host OS Default";
        return caps;
    }
}

unittest
{
    foreach (fm; [
        FontSmoothingMode.osDefault,
        FontSmoothingMode.subpixel,
        FontSmoothingMode.subpixelGridFit,
        FontSmoothingMode.grayscale,
        FontSmoothingMode.aliased,
    ])
    {
        assert(parseFontSmoothingMode(fontSmoothingString(fm)) == fm);
        assert(fontSmoothingLabel(fm).length > 0);
    }
    foreach (vm; [
        VectorSmoothingMode.osDefault,
        VectorSmoothingMode.linearAA,
        VectorSmoothingMode.srgbAA,
        VectorSmoothingMode.crisp,
    ])
    {
        assert(parseVectorSmoothingMode(vectorSmoothingString(vm)) == vm);
        assert(vectorSmoothingLabel(vm).length > 0);
    }
    auto caps = detectHostRenderPolicy();
    assert(caps.summary.length > 0);
}
