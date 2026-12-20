/**
 * Layered element background style with per-layer and group-level photographic tone controls
 * (`opacity`, `brightness`, and EV `exposure`).
 *
 * Example:
 * ---
 * auto bg = Background(
 *     BackgroundLayer.solid(cardColor),
 *     BackgroundLayer.image(glassPixels, 256, 128, ImageFit.tile).brightness(0.2f).opacity(0.6f),
 * ).brightness(0.95f);
 * ---
 */
module dew.background;

import dew.display_list : ColorRgba, DisplayList;
import dew.raster : lin12ToSrgb, srgbToLin12;
import dew.resample : ImageFit;
import std.algorithm : clamp;
import std.math : pow, round;

enum BackgroundLayerKind : ubyte
{
    solid,
    linearGradient,
    image,
}

/// One composited layer inside a `Background` stack.
struct BackgroundLayer
{
    BackgroundLayerKind kind = BackgroundLayerKind.solid;
    ColorRgba color;
    ColorRgba color2;
    float gradAngleDeg = 90.0f;
    const(ubyte)[] pixels;
    uint srcW;
    uint srcH;
    ImageFit fit = ImageFit.cover;
    float alignX = 0.5f;
    float alignY = 0.5f;
    float tileScale = 1.0f;
    /// Layer opacity multiplier (`0.0` transparent .. `1.0` opaque).
    float opacity = 1.0f;
    /// Intuitive brightness multiplier (`0.0` black, `0.2` = 20% visibility, `1.0` unchanged, `>1.0` brighter).
    float brightness = 1.0f;
    /// Photographic exposure shift in EV stops (`0.0` unchanged, `-1.0` = half linear light, `+1.0` = double).
    float exposure = 0.0f;

    static BackgroundLayer solid(ColorRgba c) @safe @nogc pure nothrow
    {
        BackgroundLayer l;
        l.kind = BackgroundLayerKind.solid;
        l.color = c;
        return l;
    }

    static BackgroundLayer gradient(ColorRgba from, ColorRgba to, float angleDeg = 90.0f) @safe @nogc pure nothrow
    {
        BackgroundLayer l;
        l.kind = BackgroundLayerKind.linearGradient;
        l.color = from;
        l.color2 = to;
        l.gradAngleDeg = angleDeg;
        return l;
    }

    static BackgroundLayer image(const(ubyte)[] rgbaPixels, uint w, uint h,
        ImageFit fit = ImageFit.cover, float alignX = 0.5f, float alignY = 0.5f,
        float tileScale = 1.0f) @safe @nogc pure nothrow
    {
        BackgroundLayer l;
        l.kind = BackgroundLayerKind.image;
        l.pixels = rgbaPixels;
        l.srcW = w;
        l.srcH = h;
        l.fit = fit;
        l.alignX = alignX;
        l.alignY = alignY;
        l.tileScale = tileScale;
        return l;
    }

    BackgroundLayer withOpacity(float v) @safe @nogc pure nothrow
    {
        opacity = clamp(v, 0.0f, 1.0f);
        return this;
    }

    BackgroundLayer withBrightness(float v) @safe @nogc pure nothrow
    {
        brightness = v < 0.0f ? 0.0f : v;
        return this;
    }

    BackgroundLayer withExposure(float ev) @safe @nogc pure nothrow
    {
        exposure = clamp(ev, -8.0f, 8.0f);
        return this;
    }
}

/// Ordered stack of `BackgroundLayer`s with optional group-level `opacity`, `brightness`, and `exposure`.
struct Background
{
    BackgroundLayer[] layers;
    float opacity = 1.0f;
    float brightness = 1.0f;
    float exposure = 0.0f;

    this(BackgroundLayer[] items...) @safe nothrow
    {
        if (items.length)
            layers = items.dup;
    }

    bool empty() const @safe @nogc pure nothrow
    {
        return layers.length == 0;
    }

    Background addLayer(BackgroundLayer l) @safe nothrow
    {
        layers ~= l;
        return this;
    }

    Background withOpacity(float v) @safe @nogc pure nothrow
    {
        opacity = clamp(v, 0.0f, 1.0f);
        return this;
    }

    Background withBrightness(float v) @safe @nogc pure nothrow
    {
        brightness = v < 0.0f ? 0.0f : v;
        return this;
    }

    Background withExposure(float ev) @safe @nogc pure nothrow
    {
        exposure = clamp(ev, -8.0f, 8.0f);
        return this;
    }

    /// True when the bottom layer completely fills the element box with an opaque surface.
    bool hasOpaqueBase() const @safe @nogc pure nothrow
    {
        if (!layers.length)
            return false;
        const ref b = layers[0];
        const float effA = clamp(b.opacity * opacity, 0.0f, 1.0f);
        if (effA < 0.999f)
            return false;
        final switch (b.kind)
        {
        case BackgroundLayerKind.solid:
            return b.color.a == 255;
        case BackgroundLayerKind.linearGradient:
            return b.color.a == 255 && b.color2.a == 255;
        case BackgroundLayerKind.image:
            return b.pixels.length > 0 && b.srcW > 0 && b.srcH > 0
                && (b.fit == ImageFit.tile || b.fit == ImageFit.tileMirror
                    || b.fit == ImageFit.stretch || b.fit == ImageFit.cover);
        }
    }
}

private ubyte clampByte(float v) @safe @nogc pure nothrow
{
    if (v <= 0.0f)
        return 0;
    if (v >= 255.0f)
        return 255;
    return cast(ubyte)(v + 0.5f);
}

/// Apply photographic EV exposure (in linear light), CSS-intuitive brightness (in sRGB),
/// and opacity multiplication to a single RGBA color.
ColorRgba applyPhotographicTone(ColorRgba c, float brightness, float exposure, float opacity) @safe @nogc pure nothrow
{
    const float b = brightness < 0.0f ? 0.0f : brightness;
    const float o = clamp(opacity, 0.0f, 1.0f);
    ubyte r = c.r;
    ubyte g = c.g;
    ubyte bl = c.b;
    if (exposure != 0.0f)
    {
        const float gain = pow(2.0f, clamp(exposure, -8.0f, 8.0f));
        const int lr = clamp(cast(int)(cast(float) srgbToLin12[r] * gain + 0.5f), 0, 4095);
        const int lg = clamp(cast(int)(cast(float) srgbToLin12[g] * gain + 0.5f), 0, 4095);
        const int lb = clamp(cast(int)(cast(float) srgbToLin12[bl] * gain + 0.5f), 0, 4095);
        r = lin12ToSrgb[lr];
        g = lin12ToSrgb[lg];
        bl = lin12ToSrgb[lb];
    }
    if (b != 1.0f)
    {
        r = clampByte(r * b);
        g = clampByte(g * b);
        bl = clampByte(bl * b);
    }
    const ubyte a = clampByte(c.a * o);
    return ColorRgba(r, g, bl, a);
}

private struct ToneCacheKey
{
    size_t ptr;
    size_t len;
    ulong sampleHash;
    uint w;
    uint h;
    int brightQ;   // brightness * 1000
    int expQ;      // exposure * 1000
    int opacQ;     // opacity * 1000
}

private struct ToneCacheEntry
{
    ToneCacheKey key;
    ubyte[] pixels;
    ulong stamp;
}

private __gshared ToneCacheEntry[] gToneCache;
private __gshared ulong gToneStamp = 1;
private enum size_t MaxToneEntries = 64;

private ulong fastSampleHash(const(ubyte)[] data) @trusted @nogc pure nothrow
{
    ulong h = 0xcbf29ce484222325UL ^ data.length;
    if (!data.length)
        return h;
    const size_t step = data.length / 32 ? data.length / 32 : 1;
    for (size_t i = 0; i < data.length; i += step)
    {
        h ^= data[i];
        h *= 0x100000001b3UL;
    }
    h ^= data[data.length - 1];
    h *= 0x100000001b3UL;
    return h;
}

/// Return an RGBA8 image buffer with photographic `brightness`, EV `exposure`, and `opacity`
/// baked once and cached (keeping GPU `override_image` and CPU `memcpy` fast paths intact).
const(ubyte)[] toneMapImageRgba8(const(ubyte)[] pixels, uint w, uint h,
    float brightness, float exposure, float opacity) @trusted nothrow
{
    if (!pixels.length || w == 0 || h == 0)
        return pixels;
    const float b = brightness < 0.0f ? 0.0f : brightness;
    const float ev = clamp(exposure, -8.0f, 8.0f);
    const float o = clamp(opacity, 0.0f, 1.0f);
    if (b >= 0.999f && b <= 1.001f && ev >= -0.001f && ev <= 0.001f && o >= 0.999f)
        return pixels;

    const ToneCacheKey key = ToneCacheKey(
        cast(size_t) pixels.ptr,
        pixels.length,
        fastSampleHash(pixels),
        w, h,
        cast(int) round(b * 1000.0f),
        cast(int) round(ev * 1000.0f),
        cast(int) round(o * 1000.0f),
    );

    try
    {
        synchronized
        {
            foreach (ref e; gToneCache)
            {
                if (e.key == key)
                {
                    e.stamp = gToneStamp++;
                    return e.pixels;
                }
            }

            // Build 256-entry RGB LUT + alpha LUT once for this tone tuple.
            ubyte[256] rgbLut;
            const bool doEv = ev < -0.001f || ev > 0.001f;
            const float gain = doEv ? pow(2.0f, ev) : 1.0f;
            foreach (i; 0 .. 256)
            {
                ubyte v = cast(ubyte) i;
                if (doEv)
                {
                    const int lin = clamp(cast(int)(cast(float) srgbToLin12[v] * gain + 0.5f), 0, 4095);
                    v = lin12ToSrgb[lin];
                }
                rgbLut[i] = clampByte(v * b);
            }
            const bool doAlpha = o < 0.999f;
            ubyte[256] aLut;
            if (doAlpha)
                foreach (i; 0 .. 256)
                    aLut[i] = clampByte(i * o);

            auto outBuf = new ubyte[pixels.length];
            const size_t n = pixels.length & ~cast(size_t) 3;
            for (size_t i = 0; i < n; i += 4)
            {
                outBuf[i + 0] = rgbLut[pixels[i + 0]];
                outBuf[i + 1] = rgbLut[pixels[i + 1]];
                outBuf[i + 2] = rgbLut[pixels[i + 2]];
                outBuf[i + 3] = doAlpha ? aLut[pixels[i + 3]] : pixels[i + 3];
            }

            if (gToneCache.length >= MaxToneEntries)
            {
                size_t oldest = 0;
                ulong minStamp = ulong.max;
                foreach (i, ref e; gToneCache)
                {
                    if (e.stamp < minStamp)
                    {
                        minStamp = e.stamp;
                        oldest = i;
                    }
                }
                gToneCache[oldest] = ToneCacheEntry(key, outBuf, gToneStamp++);
            }
            else
            {
                gToneCache ~= ToneCacheEntry(key, outBuf, gToneStamp++);
            }
            return outBuf;
        }
    }
    catch (Exception)
    {
        return pixels;
    }
}

/// Emit draw commands for every layer in `bg` bottom-to-top, composing per-layer and group tone.
void paintBackground(ref DisplayList list, float x, float y, float w, float h, float radius,
    const ref Background bg) @safe nothrow
{
    foreach (ref l; bg.layers)
    {
        const float effB = l.brightness * bg.brightness;
        const float effEv = l.exposure + bg.exposure;
        const float effO = clamp(l.opacity * bg.opacity, 0.0f, 1.0f);
        if (effO <= 0.001f)
            continue;
        final switch (l.kind)
        {
        case BackgroundLayerKind.solid:
            {
                const col = applyPhotographicTone(l.color, effB, effEv, effO);
                if (col.a > 0)
                {
                    if (radius > 0.0f)
                        list.fillRoundedRect(x, y, w, h, radius, col);
                    else
                        list.fillRect(x, y, w, h, col);
                }
            }
            break;
        case BackgroundLayerKind.linearGradient:
            {
                const c1 = applyPhotographicTone(l.color, effB, effEv, effO);
                const c2 = applyPhotographicTone(l.color2, effB, effEv, effO);
                if (c1.a > 0 || c2.a > 0)
                    list.fillGradientRoundedRect(x, y, w, h, radius, c1, c2, l.gradAngleDeg);
            }
            break;
        case BackgroundLayerKind.image:
            if (l.pixels.length && l.srcW > 0 && l.srcH > 0)
            {
                // Apply brightness & exposure via cached LUT; pass opacity via imageBlit alpha
                // so Vello/CPU share the same tone-mapped texture across hover/fade animations!
                const mapped = toneMapImageRgba8(l.pixels, l.srcW, l.srcH, effB, effEv, 1.0f);
                list.imageBlit(x, y, w, h, l.srcW, l.srcH, mapped, effO,
                    l.fit, l.alignX, l.alignY, l.tileScale, radius);
            }
            break;
        }
    }
}

unittest
{
    // Brightness 0.2 reduces sRGB white (255) to ~51 (20% visibility) without dark-overlay hacks.
    const dimmed = applyPhotographicTone(ColorRgba(255, 255, 255, 255), 0.2f, 0.0f, 1.0f);
    assert(dimmed.r >= 50 && dimmed.r <= 52);
    assert(dimmed.a == 255);

    // Exposure -1 EV halves linear light (and stays darker than neutral).
    const underExp = applyPhotographicTone(ColorRgba(200, 200, 200, 255), 1.0f, -1.0f, 0.5f);
    assert(underExp.r < 200 && underExp.r > 120);
    assert(underExp.a >= 127 && underExp.a <= 128);

    // Tone-mapped image caching returns identical slice pointer on repeat calls and zero-copy when neutral.
    ubyte[16] img = [255, 200, 100, 255, 128, 128, 128, 255, 0, 0, 0, 255, 255, 255, 255, 128];
    const same = toneMapImageRgba8(img, 2, 2, 1.0f, 0.0f, 1.0f);
    assert(same.ptr == img.ptr);
    const d1 = toneMapImageRgba8(img, 2, 2, 0.2f, 0.0f, 1.0f);
    const d2 = toneMapImageRgba8(img, 2, 2, 0.2f, 0.0f, 1.0f);
    assert(d1.ptr == d2.ptr);
    assert(d1[0] >= 50 && d1[0] <= 52);

    // Layered Background composes per-layer and group tone into DisplayList.
    DisplayList list;
    auto bg = Background(
        BackgroundLayer.solid(ColorRgba(200, 200, 200, 255)),
        BackgroundLayer.image(img, 2, 2, ImageFit.tile).withBrightness(0.5f),
    ).withBrightness(0.4f).withOpacity(0.8f);
    assert(!bg.empty());
    paintBackground(list, 0, 0, 100, 60, 8, bg);
    assert(list.cmds.length == 2);
    assert(list.cmds[0].color.r == 80); // 200 * 0.4
    assert(list.cmds[1].alpha > 0.79f && list.cmds[1].alpha < 0.81f);
}
