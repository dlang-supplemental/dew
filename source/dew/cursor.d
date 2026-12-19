/// Canonical cross-platform Dew Cursor format (`.dewcursor.kdl`) and pure-D exporters:
/// Windows `.cur` / `.ani`, Freedesktop X11/Wayland `Xcursor`, macOS cursor bundle, and Web CSS/SVG.
module dew.cursor;

import dew.backend.software : SoftwareBackend;
import dew.display_list : ColorRgba, DisplayList;
import dew.icon : IconColorSlot, IconGlyph, IconPalette, emitIcon;
import dew.input : CursorShape;
import dew.screenshot : encodeRgbaToPng;
import dew.svg : parseSvgIcon;
import std.algorithm : clamp;
import std.conv : to;
import std.format : format;
import std.string : strip;

struct CursorVariant
{
    string name = "light";
    ColorRgba fill = ColorRgba.rgb(24, 24, 27);
    ColorRgba outline = ColorRgba.rgb(255, 255, 255);
    ColorRgba accent = ColorRgba.rgb(59, 130, 246);
    float outlineWidth = 1.5f;
}

struct CursorFrame
{
    string svg;
    uint durationMs = 100;
}

struct CursorSpec
{
    string name = "default";
    CursorShape role = CursorShape.Default;
    float logicalSize = 24f;
    float hotspotX = 0f;
    float hotspotY = 0f;
    uint[] sizes = [24, 32, 48, 64, 96];
    CursorVariant[] variants;
    CursorFrame[] frames;
    bool loop = true;

    const(CursorVariant) resolveVariant(string variantName) const @safe @nogc pure nothrow
    {
        foreach (ref v; variants)
            if (v.name == variantName)
                return v;
        if (variants.length)
            return variants[0];
        return CursorVariant.init;
    }
}

struct RasterizedCursorImage
{
    uint width;
    uint height;
    uint hotspotX;
    uint hotspotY;
    uint durationMs = 100;
    /// Unpremultiplied RGBA8 row-major (`width * height * 4`).
    ubyte[] rgba;
}

struct MacOsCursorBundle
{
    string infoPlist;
    string metadataJson;
    ubyte[][uint] pngByScale; /// keys: 1, 2, 3
}

/// Registry of named custom cursors for runtime host lookup.
struct CursorRegistry
{
    CursorSpec[string] specs;

    void register(CursorSpec spec) @safe
    {
        if (spec.name.length)
            specs[spec.name] = spec;
    }

    const(CursorSpec)* find(string name) const @safe nothrow
    {
        if (auto p = name in specs)
            return p;
        return null;
    }
}

/// Parse a declarative `.dewcursor.kdl` cursor specification.
CursorSpec parseCursorKdl(string kdl) @safe
{
    CursorSpec spec;
    size_t i = 0;
    while (i < kdl.length)
    {
        skipWsComments(kdl, i);
        if (i >= kdl.length)
            break;
        auto kw = readWord(kdl, i);
        if (!kw.length)
            break;
        if (kw == "cursor")
        {
            skipWsComments(kdl, i);
            spec.name = readQuotedOrWord(kdl, i);
            skipToOpenBrace(kdl, i);
            if (i < kdl.length && kdl[i] == '{') i++;
            parseCursorBody(kdl, i, spec);
            break;
        }
        skipLine(kdl, i);
    }
    if (!spec.variants.length)
        spec.variants = [CursorVariant("light"), CursorVariant("dark", ColorRgba.rgb(250, 250, 250), ColorRgba.rgb(18, 18, 22))];
    return spec;
}

private void parseCursorBody(string s, ref size_t i, ref CursorSpec spec) @safe
{
    while (i < s.length)
    {
        skipWsComments(s, i);
        if (i >= s.length)
            return;
        if (s[i] == '}')
        {
            i++;
            return;
        }
        auto kw = readWord(s, i);
        if (!kw.length)
            return;
        switch (kw)
        {
        case "role":
            spec.role = parseCursorRole(readQuotedOrWord(s, i));
            break;
        case "logical-size":
            spec.logicalSize = parseF(readQuotedOrWord(s, i), 24f);
            break;
        case "hotspot":
            spec.hotspotX = parseF(readQuotedOrWord(s, i), 0f);
            spec.hotspotY = parseF(readQuotedOrWord(s, i), 0f);
            break;
        case "loop":
            {
                auto v = readQuotedOrWord(s, i);
                spec.loop = (v == "true" || v == "#true" || v == "1");
            }
            break;
        case "sizes":
            {
                uint[] sz;
                while (i < s.length && s[i] != '\n' && s[i] != ';')
                {
                    skipHorizWs(s, i);
                    if (i >= s.length || s[i] == '\n' || s[i] == ';')
                        break;
                    auto tok = readQuotedOrWord(s, i);
                    const val = cast(uint) parseF(tok, 0f);
                    if (val > 0) sz ~= val;
                }
                if (sz.length) spec.sizes = sz;
            }
            break;
        case "variant":
            {
                CursorVariant v;
                v.name = readQuotedOrWord(s, i);
                skipToOpenBrace(s, i);
                if (i < s.length && s[i] == '{') i++;
                while (i < s.length)
                {
                    skipWsComments(s, i);
                    if (i >= s.length || s[i] == '}')
                    {
                        if (i < s.length) i++;
                        break;
                    }
                    auto pk = readWord(s, i);
                    auto pv = readQuotedOrWord(s, i);
                    if (pk == "fill") parseHexRgba(pv, v.fill);
                    else if (pk == "outline") parseHexRgba(pv, v.outline);
                    else if (pk == "accent") parseHexRgba(pv, v.accent);
                    else if (pk == "outline-width") v.outlineWidth = parseF(pv, 1.5f);
                    skipSemiOrNewline(s, i);
                }
                spec.variants ~= v;
            }
            break;
        case "frame":
            {
                CursorFrame f;
                while (i < s.length && s[i] != '{' && s[i] != '\n')
                {
                    skipHorizWs(s, i);
                    auto attr = readWord(s, i);
                    if (attr.length > 9 && attr[0 .. 9] == "duration=")
                        f.durationMs = cast(uint) parseF(attr[9 .. $], 100f);
                    else if (attr == "duration")
                    {
                        skipHorizWs(s, i);
                        if (i < s.length && s[i] == '=') i++;
                        f.durationMs = cast(uint) parseF(readQuotedOrWord(s, i), 100f);
                    }
                }
                if (i < s.length && s[i] == '{')
                {
                    i++;
                    while (i < s.length)
                    {
                        skipWsComments(s, i);
                        if (i >= s.length || s[i] == '}')
                        {
                            if (i < s.length) i++;
                            break;
                        }
                        auto fk = readWord(s, i);
                        if (fk == "svg")
                            f.svg = readQuoted(s, i);
                        else if (fk == "duration")
                            f.durationMs = cast(uint) parseF(readQuotedOrWord(s, i), 100f);
                        skipSemiOrNewline(s, i);
                    }
                }
                if (f.svg.length)
                    spec.frames ~= f;
            }
            break;
        default:
            break;
        }
        skipSemiOrNewline(s, i);
    }
}

/// Rasterize one frame of a `CursorSpec` at `pixelSize x pixelSize` onto a transparent RGBA8 canvas.
RasterizedCursorImage rasterizeCursorFrame(const ref CursorSpec spec, size_t frameIdx,
    uint pixelSize, string variantName = "light") @trusted
{
    RasterizedCursorImage img;
    img.width = pixelSize;
    img.height = pixelSize;
    const base = spec.logicalSize > 0 ? spec.logicalSize : 24f;
    const scale = cast(float) pixelSize / base;
    img.hotspotX = cast(uint) clamp(spec.hotspotX * scale + 0.5f, 0f, cast(float)(pixelSize > 0 ? pixelSize - 1 : 0));
    img.hotspotY = cast(uint) clamp(spec.hotspotY * scale + 0.5f, 0f, cast(float)(pixelSize > 0 ? pixelSize - 1 : 0));

    if (!spec.frames.length)
    {
        img.rgba.length = cast(size_t) pixelSize * pixelSize * 4;
        return img;
    }
    const frame = spec.frames[frameIdx < spec.frames.length ? frameIdx : 0];
    img.durationMs = frame.durationMs > 0 ? frame.durationMs : 100;

    auto glyph = parseSvgIcon(frame.svg, spec.name, IconColorSlot.fg);
    const varSpec = spec.resolveVariant(variantName);

    DisplayList list;
    list.clearColor = ColorRgba(0, 0, 0, 0);
    list.hasClearColor = true;

    // Optional contrast halo outline pass (4 cardinal offsets) for legibility over any desktop surface.
    if (varSpec.outlineWidth > 0 && varSpec.outline.a > 0)
    {
        IconPalette haloPal;
        haloPal.fg = varSpec.outline;
        haloPal.muted = varSpec.outline;
        haloPal.accent = varSpec.outline;
        const off = varSpec.outlineWidth * scale * 0.6f;
        static immutable float[2][4] dirs = [[-1, 0], [1, 0], [0, -1], [0, 1]];
        foreach (d; dirs)
            emitIcon(list, &glyph, d[0] * off, d[1] * off, cast(float) pixelSize, cast(float) pixelSize, haloPal);
    }

    IconPalette pal;
    pal.fg = varSpec.fill;
    pal.muted = varSpec.fill;
    pal.accent = varSpec.accent;
    emitIcon(list, &glyph, 0, 0, cast(float) pixelSize, cast(float) pixelSize, pal);

    auto backend = new SoftwareBackend(pixelSize, pixelSize);
    backend.present(list, pixelSize, pixelSize);
    img.rgba = backend.pixels.dup;
    return img;
}

/// Export one or more sizes of a cursor frame as a Windows `.cur` binary (PNG-compressed entries).
ubyte[] exportWindowsCur(const(RasterizedCursorImage)[] sizes) @safe
{
    if (!sizes.length)
        return null;

    ubyte[][] pngs;
    pngs.length = sizes.length;
    foreach (i, ref im; sizes)
        pngs[i] = encodeRgbaToPng(im.rgba, im.width, im.height);

    ubyte[] out_;
    // ICONDIR (6 bytes): reserved=0, type=2 (cursor), count
    appendLe16(out_, 0);
    appendLe16(out_, 2);
    appendLe16(out_, cast(ushort) sizes.length);

    uint offset = 6u + cast(uint)(sizes.length * 16);
    foreach (i, ref im; sizes)
    {
        // ICONDIRENTRY (16 bytes)
        out_ ~= im.width >= 256 ? 0 : cast(ubyte) im.width;
        out_ ~= im.height >= 256 ? 0 : cast(ubyte) im.height;
        out_ ~= 0; // palette count
        out_ ~= 0; // reserved
        appendLe16(out_, cast(ushort) im.hotspotX);
        appendLe16(out_, cast(ushort) im.hotspotY);
        appendLe32(out_, cast(uint) pngs[i].length);
        appendLe32(out_, offset);
        offset += cast(uint) pngs[i].length;
    }
    foreach (p; pngs)
        out_ ~= p;
    return out_;
}

/// Export animated cursor frames as a Windows `.ani` (RIFF `ACON`) binary.
ubyte[] exportWindowsAni(const(RasterizedCursorImage[])[] frameSizes, bool loop = true) @safe
{
    if (!frameSizes.length)
        return null;

    ubyte[][] curFrames;
    uint[] jiffies;
    foreach (ref fs; frameSizes)
    {
        curFrames ~= exportWindowsCur(fs);
        const ms = fs.length ? fs[0].durationMs : 100;
        const j = ms / 16u; // 1 jiffy = 1/60s (~16.67ms)
        jiffies ~= j > 0 ? j : 1u;
    }

    ubyte[] anih;
    appendLe32(anih, 36); // cbSize
    appendLe32(anih, cast(uint) curFrames.length); // nFrames
    appendLe32(anih, cast(uint) curFrames.length); // nSteps
    appendLe32(anih, 0); // iWidth
    appendLe32(anih, 0); // iHeight
    appendLe32(anih, 0); // iBitCount
    appendLe32(anih, 1); // nPlanes
    appendLe32(anih, jiffies[0]); // iDispRate
    appendLe32(anih, 0x01); // bfAttributes = AF_ICON

    ubyte[] rate;
    foreach (j; jiffies)
        appendLe32(rate, j);

    ubyte[] framBody;
    framBody ~= cast(const(ubyte)[]) "fram";
    foreach (cf; curFrames)
    {
        appendChunk(framBody, "icon", cf);
    }

    ubyte[] aconBody;
    aconBody ~= cast(const(ubyte)[]) "ACON";
    appendChunk(aconBody, "anih", anih);
    if (loop || jiffies.length > 1)
        appendChunk(aconBody, "rate", rate);
    appendChunk(aconBody, "LIST", framBody);

    ubyte[] riff;
    riff ~= cast(const(ubyte)[]) "RIFF";
    appendLe32(riff, cast(uint) aconBody.length);
    riff ~= aconBody;
    return riff;
}

/// Export multi-size / animated frames as a Freedesktop X11/Wayland `Xcursor` binary.
ubyte[] exportXcursor(const(RasterizedCursorImage)[] images) @safe
{
    if (!images.length)
        return null;

    enum uint XCUR_IMAGE_TYPE = 0xfffd0002u;
    enum uint headerSize = 16;
    const uint tocCount = cast(uint) images.length;

    ubyte[] out_;
    // Header: magic "Xcur", header size (16), version (0x00010000), ntoc
    out_ ~= cast(const(ubyte)[]) "Xcur";
    appendLe32(out_, headerSize);
    appendLe32(out_, 0x00010000u);
    appendLe32(out_, tocCount);

    uint pos = headerSize + tocCount * 12;
    foreach (ref im; images)
    {
        appendLe32(out_, XCUR_IMAGE_TYPE);
        appendLe32(out_, im.width); // subtype = nominal size
        appendLe32(out_, pos);
        pos += 36u + im.width * im.height * 4u;
    }

    foreach (ref im; images)
    {
        appendLe32(out_, 36); // chunk header size
        appendLe32(out_, XCUR_IMAGE_TYPE);
        appendLe32(out_, im.width); // subtype
        appendLe32(out_, 1); // image chunk version
        appendLe32(out_, im.width);
        appendLe32(out_, im.height);
        appendLe32(out_, im.hotspotX);
        appendLe32(out_, im.hotspotY);
        appendLe32(out_, im.durationMs > 0 ? im.durationMs : 100);

        // Premultiplied ARGB32 (little-endian BGRA bytes)
        const pxCount = cast(size_t) im.width * im.height;
        foreach (p; 0 .. pxCount)
        {
            const off = p * 4;
            const ubyte r = off + 3 < im.rgba.length ? im.rgba[off] : 0;
            const ubyte g = off + 3 < im.rgba.length ? im.rgba[off + 1] : 0;
            const ubyte b = off + 3 < im.rgba.length ? im.rgba[off + 2] : 0;
            const ubyte a = off + 3 < im.rgba.length ? im.rgba[off + 3] : 0;
            const ubyte pr = cast(ubyte)((r * a + 127) / 255);
            const ubyte pg = cast(ubyte)((g * a + 127) / 255);
            const ubyte pb = cast(ubyte)((b * a + 127) / 255);
            out_ ~= pb;
            out_ ~= pg;
            out_ ~= pr;
            out_ ~= a;
        }
    }
    return out_;
}

/// Export a macOS cursor bundle (`Info.plist`, `metadata.json`, `@1x`/`@2x`/`@3x` PNGs).
MacOsCursorBundle exportMacOsCursorBundle(const ref CursorSpec spec, string variantName = "light") @trusted
{
    MacOsCursorBundle bundle;
    const base = cast(uint)(spec.logicalSize > 0 ? spec.logicalSize : 24f);
    foreach (uint scale; [1u, 2u, 3u])
    {
        auto im = rasterizeCursorFrame(spec, 0, base * scale, variantName);
        bundle.pngByScale[scale] = encodeRgbaToPng(im.rgba, im.width, im.height);
    }
    bundle.infoPlist = format(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" ~
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" ~
        "<plist version=\"1.0\"><dict>\n" ~
        "  <key>CFBundleName</key><string>%s</string>\n" ~
        "  <key>hotx</key><real>%.2f</real>\n" ~
        "  <key>hoty</key><real>%.2f</real>\n" ~
        "  <key>frames</key><integer>%u</integer>\n" ~
        "</dict></plist>\n",
        spec.name, spec.hotspotX, spec.hotspotY, cast(uint) spec.frames.length);
    bundle.metadataJson = format(
        `{"name":"%s","logicalSize":%.1f,"hotspotX":%.2f,"hotspotY":%.2f,"frames":%u,"loop":%s}`,
        spec.name, spec.logicalSize, spec.hotspotX, spec.hotspotY, cast(uint) spec.frames.length,
        spec.loop ? "true" : "false");
    return bundle;
}

/// Export a Web CSS `cursor:` declaration using an inline SVG data URI and role fallback.
string exportWebCssCursor(const ref CursorSpec spec, string variantName = "light") @safe
{
    string fallback = "default";
    final switch (spec.role)
    {
    case CursorShape.Default: fallback = "default"; break;
    case CursorShape.IBeam: fallback = "text"; break;
    case CursorShape.Pointer: fallback = "pointer"; break;
    case CursorShape.ResizeEW: fallback = "ew-resize"; break;
    case CursorShape.ResizeNS: fallback = "ns-resize"; break;
    case CursorShape.Grab: fallback = "grab"; break;
    case CursorShape.Grabbing: fallback = "grabbing"; break;
    case CursorShape.ScrollAll: fallback = "all-scroll"; break;
    case CursorShape.ScrollNS: fallback = "ns-resize"; break;
    case CursorShape.ScrollN: fallback = "n-resize"; break;
    case CursorShape.ScrollS: fallback = "s-resize"; break;
    }
    if (!spec.frames.length)
        return "cursor: " ~ fallback ~ ";";
    const varSpec = spec.resolveVariant(variantName);
    string svg = spec.frames[0].svg;
    import std.array : replace;
    svg = svg.replace("currentColor", format("#%02X%02X%02X", varSpec.fill.r, varSpec.fill.g, varSpec.fill.b));
    return format(`cursor: url("data:image/svg+xml,%s") %.0f %.0f, %s;`,
        urlEncodeMinimal(svg), spec.hotspotX, spec.hotspotY, fallback);
}

private string urlEncodeMinimal(string s) @safe pure
{
    string r;
    foreach (char c; s)
    {
        if (c == '<') r ~= "%3C";
        else if (c == '>') r ~= "%3E";
        else if (c == '"') r ~= "%27";
        else if (c == '#') r ~= "%23";
        else if (c == '\r' || c == '\n') r ~= " ";
        else r ~= c;
    }
    return r;
}

private void appendLe16(ref ubyte[] dst, ushort v) @safe pure nothrow
{
    dst ~= cast(ubyte)(v & 0xFF);
    dst ~= cast(ubyte)((v >> 8) & 0xFF);
}

private void appendLe32(ref ubyte[] dst, uint v) @safe pure nothrow
{
    dst ~= cast(ubyte)(v & 0xFF);
    dst ~= cast(ubyte)((v >> 8) & 0xFF);
    dst ~= cast(ubyte)((v >> 16) & 0xFF);
    dst ~= cast(ubyte)((v >> 24) & 0xFF);
}

private void appendChunk(ref ubyte[] dst, const(char)[4] id, const(ubyte)[] data) @safe pure nothrow
{
    dst ~= cast(const(ubyte)[]) id[];
    appendLe32(dst, cast(uint) data.length);
    dst ~= data;
    if (data.length & 1)
        dst ~= 0; // RIFF word alignment
}

private CursorShape parseCursorRole(string s) @safe @nogc pure nothrow
{
    switch (s)
    {
    case "ibeam":
    case "text":
        return CursorShape.IBeam;
    case "pointer":
        return CursorShape.Pointer;
    case "grab":
        return CursorShape.Grab;
    case "grabbing":
        return CursorShape.Grabbing;
    case "resize-ew":
        return CursorShape.ResizeEW;
    case "resize-ns":
        return CursorShape.ResizeNS;
    default:
        return CursorShape.Default;
    }
}

private bool parseHexRgba(string s, out ColorRgba col) @safe @nogc pure nothrow
{
    if (!s.length || s[0] != '#' || (s.length != 7 && s.length != 9))
        return false;
    static int hx(char c) @safe @nogc pure nothrow
    {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return 10 + c - 'a';
        if (c >= 'A' && c <= 'F') return 10 + c - 'A';
        return -1;
    }
    int[8] d;
    const n = s.length - 1;
    foreach (k; 0 .. n)
    {
        d[k] = hx(s[k + 1]);
        if (d[k] < 0) return false;
    }
    col = ColorRgba(cast(ubyte)(d[0] * 16 + d[1]), cast(ubyte)(d[2] * 16 + d[3]),
        cast(ubyte)(d[4] * 16 + d[5]), n == 8 ? cast(ubyte)(d[6] * 16 + d[7]) : 255);
    return true;
}

private float parseF(string s, float fb) @safe pure
{
    if (!s.length) return fb;
    try return to!float(s);
    catch (Exception) return fb;
}

private void skipHorizWs(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && (s[i] == ' ' || s[i] == '\t'))
        i++;
}

private void skipWsComments(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length)
    {
        if (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')
        {
            i++;
            continue;
        }
        if (s[i] == '/' && i + 1 < s.length && s[i + 1] == '/')
        {
            while (i < s.length && s[i] != '\n') i++;
            continue;
        }
        break;
    }
}

private void skipLine(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && s[i] != '\n') i++;
    if (i < s.length) i++;
}

private void skipSemiOrNewline(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && (s[i] == ' ' || s[i] == '\t' || s[i] == ';' || s[i] == '\r' || s[i] == '\n'))
        i++;
}

private void skipToOpenBrace(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && s[i] != '{') i++;
}

private string readWord(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipHorizWs(s, i);
    const st = i;
    while (i < s.length && s[i] != ' ' && s[i] != '\t' && s[i] != '\r' && s[i] != '\n'
        && s[i] != '{' && s[i] != '}' && s[i] != ';')
        i++;
    return s[st .. i];
}

private string readQuoted(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipHorizWs(s, i);
    if (i >= s.length || s[i] != '"') return null;
    i++;
    const st = i;
    while (i < s.length && s[i] != '"') i++;
    const res = s[st .. i];
    if (i < s.length) i++;
    return res;
}

private string readQuotedOrWord(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipHorizWs(s, i);
    if (i < s.length && s[i] == '"') return readQuoted(s, i);
    return readWord(s, i);
}

unittest
{
    enum sampleKdl = `
        cursor "dew-ibeam" {
            role "ibeam"
            logical-size 24
            hotspot 12 12
            sizes 24 48
            loop true
            variant "light" {
                fill "#111827"
                outline "#FFFFFF"
                outline-width 1.5
            }
            frame duration=120 {
                svg "<svg viewBox='0 0 24 24'><path d='M9 4h6M12 4v16M9 20h6' stroke='currentColor' stroke-width='2'/></svg>"
            }
            frame duration=120 {
                svg "<svg viewBox='0 0 24 24'><path d='M8 4h8M12 4v16M8 20h8' stroke='currentColor' stroke-width='2'/></svg>"
            }
        }
    `;
    auto spec = parseCursorKdl(sampleKdl);
    assert(spec.name == "dew-ibeam");
    assert(spec.role == CursorShape.IBeam);
    assert(spec.hotspotX == 12f && spec.hotspotY == 12f);
    assert(spec.sizes == [24, 48]);
    assert(spec.frames.length == 2);

    auto f0_24 = rasterizeCursorFrame(spec, 0, 24, "light");
    auto f0_48 = rasterizeCursorFrame(spec, 0, 48, "light");
    assert(f0_24.width == 24 && f0_24.hotspotX == 12 && f0_24.hotspotY == 12);
    assert(f0_48.width == 48 && f0_48.hotspotX == 24 && f0_48.hotspotY == 24);
    assert(f0_24.rgba.length == 24 * 24 * 4);

    // Windows .cur header: reserved=0, type=2, count=2
    auto cur = exportWindowsCur([f0_24, f0_48]);
    assert(cur.length > 6 + 32);
    assert(cur[0] == 0 && cur[1] == 0 && cur[2] == 2 && cur[3] == 0 && cur[4] == 2 && cur[5] == 0);
    // Hotspot X=12, Y=12 in entry 0
    assert(cur[10] == 12 && cur[12] == 12);

    // Windows .ani RIFF ACON
    auto f1_24 = rasterizeCursorFrame(spec, 1, 24, "light");
    auto ani = exportWindowsAni([[f0_24], [f1_24]], true);
    assert(ani.length > 40);
    assert(cast(string) ani[0 .. 4] == "RIFF");
    assert(cast(string) ani[8 .. 12] == "ACON");

    // Freedesktop Xcursor
    auto xcur = exportXcursor([f0_24, f0_48]);
    assert(xcur.length > 16 + 24);
    assert(cast(string) xcur[0 .. 4] == "Xcur");

    // macOS bundle
    auto mac = exportMacOsCursorBundle(spec, "light");
    assert(1u in mac.pngByScale && 2u in mac.pngByScale && 3u in mac.pngByScale);
    assert(mac.infoPlist.length > 40);

    // Web CSS
    auto css = exportWebCssCursor(spec, "light");
    assert(css.length > 20);
}
