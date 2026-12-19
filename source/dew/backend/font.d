/**
 * Default UI font bytes + lightweight OpenType advance-width measurement
 * for Vello glyph runs (`regular` and `bold`).
 *
 * Loads a system TrueType/OpenType once; callers may replace via `setUiFont`.
 */
module dew.backend.font;

import dew.layout : setTextMeasure, setTextMeasureWithFont;
import std.file : exists, read;
import std.path : buildPath;

private struct TtfMetrics
{
    bool ready;
    ushort unitsPerEm = 2048;
    ushort defaultAdv = 1024;
    ushort[128] asciiAdv;
    const(ubyte)[] bytes;
    uint cmapFmt4Off;
    uint cmapFmt12Off;
    uint hmtxOff;
    ushort numHMetrics;
}

private __gshared ubyte[] gFontBytes;
private __gshared uint gFontIndex;
private __gshared bool gTriedLoad;
private __gshared TtfMetrics gRegMetrics;

private __gshared ubyte[] gBoldFontBytes;
private __gshared uint gBoldFontIndex;
private __gshared bool gTriedBoldLoad;
private __gshared TtfMetrics gBoldMetrics;

private struct RegisteredFontFamily
{
    string key;
    ubyte[] regularBytes;
    uint regularIndex;
    TtfMetrics regularMetrics;
    ubyte[] boldBytes;
    uint boldIndex;
    TtfMetrics boldMetrics;
}

private __gshared RegisteredFontFamily[] gExtraFamilies;
private __gshared bool[string] gMissingFamilies;

private string asciiLowerKey(const(char)[] s) @trusted
{
    char[] outBuf = new char[s.length];
    foreach (i, c; s)
        outBuf[i] = (c >= 'A' && c <= 'Z') ? cast(char)(c + 32) : c;
    return cast(string) outBuf;
}

private string trimAscii(const(char)[] s) @safe @nogc pure nothrow
{
    size_t a = 0;
    size_t b = s.length;
    while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n' || s[a] == '"' || s[a] == '\''))
        a++;
    while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n' || s[b - 1] == '"' || s[b - 1] == '\''))
        b--;
    return (() @trusted => cast(string) s[a .. b])();
}

private int findExtraFamilyIndex(const(char)[] family) @trusted @nogc nothrow
{
    foreach (idx, ref fam; gExtraFamilies)
    {
        if (fam.key.length != family.length)
            continue;
        bool eq = true;
        foreach (i; 0 .. family.length)
        {
            char c = family[i];
            if (c >= 'A' && c <= 'Z')
                c = cast(char)(c + 32);
            if (c != fam.key[i])
            {
                eq = false;
                break;
            }
        }
        if (eq)
            return cast(int) idx;
    }
    return -1;
}

/// Register a named UI font family (e.g. `"Google Sans"`, `"Segoe UI"`) for GPU text rendering
/// and metric lookup without disturbing the global default.
void registerUiFontFamily(const(char)[] family, const(ubyte)[] regularBytes,
    uint regularIndex = 0, const(ubyte)[] boldBytes = null, uint boldIndex = 0) @trusted
{
    if (!family.length || !regularBytes.length)
        return;
    const key = asciiLowerKey(family);
    gMissingFamilies.remove(key);
    const existing = findExtraFamilyIndex(family);
    if (existing >= 0)
    {
        ref fam = gExtraFamilies[existing];
        fam.regularBytes = regularBytes.dup;
        fam.regularIndex = regularIndex;
        parseTtfMetrics(fam.regularBytes, fam.regularMetrics, fam.regularIndex);
        if (boldBytes.length)
        {
            fam.boldBytes = boldBytes.dup;
            fam.boldIndex = boldIndex;
            parseTtfMetrics(fam.boldBytes, fam.boldMetrics, fam.boldIndex);
        }
        return;
    }
    RegisteredFontFamily entry;
    entry.key = key;
    entry.regularBytes = regularBytes.dup;
    entry.regularIndex = regularIndex;
    parseTtfMetrics(entry.regularBytes, entry.regularMetrics, entry.regularIndex);
    if (boldBytes.length)
    {
        entry.boldBytes = boldBytes.dup;
        entry.boldIndex = boldIndex;
        parseTtfMetrics(entry.boldBytes, entry.boldMetrics, entry.boldIndex);
    }
    gExtraFamilies ~= entry;
}

/// Eagerly probe & cache a system font family (or comma-separated fallback chain) for GPU rendering.
bool preloadSystemFontFamily(const(char)[] familyList) @trusted
{
    if (!familyList.length)
        return false;
    return resolveFamilySlot(familyList) >= 0;
}

/// Set the default UI font family from an installed OS font or previously registered family.
bool setDefaultUiFontFamily(const(char)[] family) @trusted
{
    if (!family.length)
        return false;
    const slot = resolveFamilySlot(family);
    if (slot < 0)
        return false;
    ref fam = gExtraFamilies[slot];
    if (!fam.regularBytes.length)
        return false;
    gFontBytes = fam.regularBytes;
    gFontIndex = fam.regularIndex;
    gTriedLoad = true;
    gRegMetrics = fam.regularMetrics;
    if (fam.boldBytes.length)
    {
        gBoldFontBytes = fam.boldBytes;
        gBoldFontIndex = fam.boldIndex;
        gTriedBoldLoad = true;
        gBoldMetrics = fam.boldMetrics;
    }
    return true;
}

private int resolveFamilySlot(const(char)[] familyList) @trusted
{
    size_t start = 0;
    for (size_t i = 0; i <= familyList.length; i++)
    {
        if (i == familyList.length || familyList[i] == ',')
        {
            const name = trimAscii(familyList[start .. i]);
            if (name.length)
            {
                const existing = findExtraFamilyIndex(name);
                if (existing >= 0)
                    return existing;
                const key = asciiLowerKey(name);
                if (key !in gMissingFamilies)
                {
                    ubyte[] regBytes;
                    uint regIdx = 0;
                    ubyte[] boldBytes;
                    uint boldIdx = 0;
                    if (tryLoadSystemFontFace(name, false, regBytes, regIdx) && regBytes.length)
                    {
                        tryLoadSystemFontFace(name, true, boldBytes, boldIdx);
                        registerUiFontFamily(name, regBytes, regIdx, boldBytes, boldIdx);
                        return findExtraFamilyIndex(name);
                    }
                    gMissingFamilies[key] = true;
                }
            }
            start = i + 1;
        }
    }
    return -1;
}

/// Look up font bytes for `family` (supports comma-separated fallback chains & lazy OS font loading).
const(ubyte)[] uiFontBytesForFamily(const(char)[] family, bool bold = false, out uint fontIndex) @trusted
{
    if (family.length)
    {
        const slot = resolveFamilySlot(family);
        if (slot >= 0)
        {
            ref fam = gExtraFamilies[slot];
            if (bold && fam.boldBytes.length)
            {
                fontIndex = fam.boldIndex;
                return fam.boldBytes;
            }
            fontIndex = fam.regularIndex;
            return fam.regularBytes;
        }
    }
    fontIndex = uiFontIndex(bold);
    return uiFontBytes(bold);
}

/// Replace the regular (or bold) UI font blob (TrueType/OpenType). Copied into owned storage.
void setUiFont(const(ubyte)[] bytes, uint fontIndex = 0, bool bold = false) @trusted
{
    if (bold)
    {
        gBoldFontBytes = bytes.dup;
        gBoldFontIndex = fontIndex;
        gTriedBoldLoad = true;
        parseTtfMetrics(gBoldFontBytes, gBoldMetrics);
    }
    else
    {
        gFontBytes = bytes.dup;
        gFontIndex = fontIndex;
        gTriedLoad = true;
        parseTtfMetrics(gFontBytes, gRegMetrics);
    }
}

/// Font face index inside a collection (usually 0).
uint uiFontIndex(bool bold = false) @trusted @nogc nothrow
{
    if (bold && gBoldFontBytes.length)
        return gBoldFontIndex;
    return gFontIndex;
}

/// Lazily load a system UI font (regular or bold); empty if none found.
const(ubyte)[] uiFontBytes(bool bold = false) @trusted
{
    if (!gTriedLoad)
    {
        gTriedLoad = true;
        loadDefaultFont();
    }
    if (bold)
    {
        if (!gTriedBoldLoad)
        {
            gTriedBoldLoad = true;
            loadDefaultBoldFont();
        }
        if (gBoldFontBytes.length)
            return gBoldFontBytes;
    }
    return gFontBytes;
}

/// Wire pure-D TrueType metric measurement into `dew.layout.setTextMeasure` & `setTextMeasureWithFont`.
void installUiFontTextMeasure() @trusted
{
    cast(void) uiFontBytes(false);
    cast(void) uiFontBytes(true);
    setTextMeasure(&measureUiFontText);
    setTextMeasureWithFont(&measureUiFontTextWithFont);
}

/// Proportional advance-width measurement backed by parsed `head`/`hhea`/`hmtx`/`cmap` tables.
float measureUiFontText(const(char)[] text, float fontSize, bool bold) @trusted @nogc nothrow
{
    if (!text.length || fontSize <= 0)
        return 0;
    const TtfMetrics* m = (bold && gBoldMetrics.ready) ? &gBoldMetrics : &gRegMetrics;
    return measureWithMetrics(m, text, fontSize, bold, 1.0f);
}

/// Font-family-aware measure helper (checks registered extra families before global fallback).
float measureUiFontTextWithFont(const(char)[] text, float fontSize, bool bold,
    const(char)[] fontFamily) @trusted @nogc nothrow
{
    if (!text.length || fontSize <= 0)
        return 0;
    if (fontFamily.length)
    {
        foreach (ref fam; gExtraFamilies)
        {
            if (fam.key.length != fontFamily.length)
                continue;
            bool eq = true;
            foreach (i; 0 .. fontFamily.length)
            {
                char c = fontFamily[i];
                if (c >= 'A' && c <= 'Z')
                    c = cast(char)(c + 32);
                if (c != fam.key[i])
                {
                    eq = false;
                    break;
                }
            }
            if (!eq)
                continue;
            if (bold && fam.boldMetrics.ready)
                return measureWithMetrics(&fam.boldMetrics, text, fontSize, true, 1.0f);
            if (fam.regularMetrics.ready)
                return measureWithMetrics(&fam.regularMetrics, text, fontSize, bold, 1.0f);
        }
    }
    return measureUiFontText(text, fontSize, bold);
}

private float measureWithMetrics(const TtfMetrics* m, const(char)[] text,
    float fontSize, bool bold, float scaleBold) @trusted @nogc nothrow
{
    if (!m.ready || m.unitsPerEm == 0)
        return text.length * fontSize * (bold ? 0.58f : 0.53f);

    ulong sumUnits = 0;
    size_t i = 0;
    while (i < text.length)
    {
        const ubyte b0 = cast(ubyte) text[i];
        dchar cp = 0;
        if (b0 < 0x80)
        {
            sumUnits += m.asciiAdv[b0];
            i++;
            continue;
        }
        else if ((b0 & 0xE0) == 0xC0 && i + 1 < text.length)
        {
            cp = ((b0 & 0x1F) << 6) | (cast(ubyte) text[i + 1] & 0x3F);
            i += 2;
        }
        else if ((b0 & 0xF0) == 0xE0 && i + 2 < text.length)
        {
            cp = ((b0 & 0x0F) << 12)
                | ((cast(ubyte) text[i + 1] & 0x3F) << 6)
                | (cast(ubyte) text[i + 2] & 0x3F);
            i += 3;
        }
        else if ((b0 & 0xF8) == 0xF0 && i + 3 < text.length)
        {
            cp = ((b0 & 0x07) << 18)
                | ((cast(ubyte) text[i + 1] & 0x3F) << 12)
                | ((cast(ubyte) text[i + 2] & 0x3F) << 6)
                | (cast(ubyte) text[i + 3] & 0x3F);
            i += 4;
        }
        else
        {
            cp = '?';
            i++;
        }
        sumUnits += glyphAdvanceUnits(m, cast(uint) cp);
    }
    return (cast(float) sumUnits / cast(float) m.unitsPerEm) * fontSize * scaleBold;
}

private void loadDefaultFont() @trusted
{
    version (Windows)
    {
        auto windir = environmentGet("WINDIR");
        if (!windir.length)
            windir = `C:\Windows`;
        immutable candidates = [
            buildPath(windir, "Fonts", "segoeui.ttf"),
            buildPath(windir, "Fonts", "arial.ttf"),
            buildPath(windir, "Fonts", "calibri.ttf"),
        ];
        if (tryLoadInto(candidates, false))
            return;
    }
    else version (linux)
    {
        immutable candidates = [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
            "/usr/share/fonts/truetype/freefont/FreeSans.ttf",
        ];
        if (tryLoadInto(candidates, false))
            return;
    }
    else version (OSX)
    {
        immutable candidates = [
            "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/Library/Fonts/Arial.ttf",
            "/System/Library/Fonts/SFNS.ttf",
        ];
        if (tryLoadInto(candidates, false))
            return;
    }
}

private void loadDefaultBoldFont() @trusted
{
    version (Windows)
    {
        auto windir = environmentGet("WINDIR");
        if (!windir.length)
            windir = `C:\Windows`;
        immutable candidates = [
            buildPath(windir, "Fonts", "segoeuib.ttf"),
            buildPath(windir, "Fonts", "arialbd.ttf"),
            buildPath(windir, "Fonts", "calibrib.ttf"),
        ];
        if (tryLoadInto(candidates, true))
            return;
    }
    else version (linux)
    {
        immutable candidates = [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
            "/usr/share/fonts/truetype/freefont/FreeSansBold.ttf",
        ];
        if (tryLoadInto(candidates, true))
            return;
    }
    else version (OSX)
    {
        immutable candidates = [
            "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
            "/Library/Fonts/Arial Bold.ttf",
        ];
        if (tryLoadInto(candidates, true))
            return;
    }
}

private bool tryLoadInto(const(string)[] candidates, bool bold) @trusted
{
    foreach (p; candidates)
    {
        if (!exists(p))
            continue;
        try
        {
            auto data = cast(ubyte[]) read(p);
            if (bold)
            {
                gBoldFontBytes = data;
                gBoldFontIndex = 0;
                parseTtfMetrics(gBoldFontBytes, gBoldMetrics);
            }
            else
            {
                gFontBytes = data;
                gFontIndex = 0;
                parseTtfMetrics(gFontBytes, gRegMetrics);
            }
            return true;
        }
        catch (Exception)
        {
        }
    }
    return false;
}

private ushort be16(const(ubyte)[] b, size_t off) @trusted @nogc pure nothrow
{
    if (off + 2 > b.length)
        return 0;
    return cast(ushort) ((cast(ushort) b[off] << 8) | b[off + 1]);
}

private uint be32(const(ubyte)[] b, size_t off) @trusted @nogc pure nothrow
{
    if (off + 4 > b.length)
        return 0;
    return (cast(uint) b[off] << 24)
        | (cast(uint) b[off + 1] << 16)
        | (cast(uint) b[off + 2] << 8)
        | cast(uint) b[off + 3];
}

private void parseTtfMetrics(const(ubyte)[] b, ref TtfMetrics m, uint fontIndex = 0) @trusted @nogc nothrow
{
    m = TtfMetrics.init;
    if (b.length < 12)
        return;
    m.bytes = b;
    size_t tableDirBase = 0;
    if (b[0] == 't' && b[1] == 't' && b[2] == 'c' && b[3] == 'f')
    {
        const numFonts = be32(b, 8);
        if (numFonts == 0 || fontIndex >= numFonts)
            return;
        const offPos = 12 + cast(size_t) fontIndex * 4;
        if (offPos + 4 > b.length)
            return;
        tableDirBase = be32(b, offPos);
        if (tableDirBase + 12 > b.length)
            return;
    }
    const numTables = be16(b, tableDirBase + 4);
    uint headOff, hheaOff, hmtxOff, cmapOff;
    foreach (i; 0 .. numTables)
    {
        const rec = tableDirBase + 12 + cast(size_t) i * 16;
        if (rec + 16 > b.length)
            break;
        const tag = b[rec .. rec + 4];
        const off = be32(b, rec + 8);
        if (tag == "head")
            headOff = off;
        else if (tag == "hhea")
            hheaOff = off;
        else if (tag == "hmtx")
            hmtxOff = off;
        else if (tag == "cmap")
            cmapOff = off;
    }
    if (!headOff || !hheaOff || !hmtxOff || !cmapOff)
        return;
    const upem = be16(b, headOff + 18);
    if (upem == 0)
        return;
    m.unitsPerEm = upem;
    m.defaultAdv = cast(ushort) (upem / 2);
    m.numHMetrics = be16(b, hheaOff + 34);
    m.hmtxOff = hmtxOff;
    if (m.numHMetrics == 0)
        return;

    const numSub = be16(b, cmapOff + 2);
    foreach (i; 0 .. numSub)
    {
        const subRec = cmapOff + 4 + cast(size_t) i * 8;
        if (subRec + 8 > b.length)
            break;
        const plat = be16(b, subRec);
        const enc = be16(b, subRec + 2);
        const rel = be32(b, subRec + 4);
        const subOff = cmapOff + rel;
        if (subOff + 4 > b.length)
            continue;
        const fmt = be16(b, subOff);
        if (fmt == 4 && (plat == 3 || plat == 0) && m.cmapFmt4Off == 0)
            m.cmapFmt4Off = subOff;
        else if (fmt == 12 && (plat == 3 || plat == 0) && enc != 0 && m.cmapFmt12Off == 0)
            m.cmapFmt12Off = subOff;
    }
    if (m.cmapFmt4Off == 0 && m.cmapFmt12Off == 0)
        return;

    m.ready = true;
    foreach (uint cp; 0 .. 128)
        m.asciiAdv[cp] = glyphAdvanceUnits(&m, cp);
}

private ushort glyphAdvanceUnits(const(TtfMetrics)* m, uint cp) @trusted @nogc nothrow
{
    uint gid = 0;
    const b = m.bytes;
    if (cp <= 0xFFFF && m.cmapFmt4Off != 0)
        gid = cmap4Lookup(b, m.cmapFmt4Off, cast(ushort) cp);
    else if (m.cmapFmt12Off != 0)
        gid = cmap12Lookup(b, m.cmapFmt12Off, cp);

    if (gid == 0)
        return 0;
    const idx = gid < m.numHMetrics ? gid : cast(uint) (m.numHMetrics - 1);
    const advOff = m.hmtxOff + cast(size_t) idx * 4;
    if (advOff + 2 > b.length)
        return m.defaultAdv;
    const adv = be16(b, advOff);
    return adv > 0 ? adv : m.defaultAdv;
}

private uint cmap4Lookup(const(ubyte)[] b, uint off, ushort cp) @trusted @nogc nothrow
{
    if (off + 14 > b.length)
        return 0;
    const segCountX2 = be16(b, off + 6);
    const segCount = segCountX2 / 2;
    const endCodes = off + 14;
    const startCodes = endCodes + segCountX2 + 2;
    const idDeltas = startCodes + segCountX2;
    const idRangeOffsets = idDeltas + segCountX2;
    if (idRangeOffsets + segCountX2 > b.length)
        return 0;

    foreach (uint i; 0 .. segCount)
    {
        const endC = be16(b, endCodes + i * 2);
        if (cp > endC)
            continue;
        const startC = be16(b, startCodes + i * 2);
        if (cp < startC)
            return 0;
        const rangeOff = be16(b, idRangeOffsets + i * 2);
        if (rangeOff == 0)
        {
            const delta = cast(short) be16(b, idDeltas + i * 2);
            return cast(ushort) (cp + delta);
        }
        const roPos = idRangeOffsets + i * 2;
        const glyphOff = roPos + rangeOff + cast(size_t) (cp - startC) * 2;
        if (glyphOff + 2 > b.length)
            return 0;
        const g = be16(b, glyphOff);
        if (g == 0)
            return 0;
        const delta = cast(short) be16(b, idDeltas + i * 2);
        return cast(ushort) (g + delta);
    }
    return 0;
}

private uint cmap12Lookup(const(ubyte)[] b, uint off, uint cp) @trusted @nogc nothrow
{
    if (off + 16 > b.length)
        return 0;
    const numGroups = be32(b, off + 12);
    const groupsOff = off + 16;
    if (groupsOff + cast(size_t) numGroups * 12 > b.length)
        return 0;
    foreach (uint i; 0 .. numGroups)
    {
        const g = groupsOff + cast(size_t) i * 12;
        const startC = be32(b, g);
        const endC = be32(b, g + 4);
        if (cp >= startC && cp <= endC)
            return be32(b, g + 8) + (cp - startC);
    }
    return 0;
}

version (Windows)
{
    import core.sys.windows.windows : HDC;
    pragma(lib, "gdi32");
    private extern (Windows) uint GetFontData(HDC, uint, uint, void*, uint) @nogc nothrow;
}

private bool tryLoadSystemFontFace(const(char)[] face, bool bold, out ubyte[] outBytes, out uint outIndex) @trusted
{
    outBytes = null;
    outIndex = 0;
    version (Windows)
    {
        import core.sys.windows.windows : CreateCompatibleDC, CreateFontW, DeleteDC, DeleteObject,
            GetTextFaceW, SelectObject, CLIP_DEFAULT_PRECIS, DEFAULT_CHARSET, DEFAULT_PITCH,
            DEFAULT_QUALITY, FF_DONTCARE, FW_BOLD, FW_NORMAL, GDI_ERROR, HDC, HFONT, OUT_TT_PRECIS;
        import std.utf : toUTF16z;

        enum uint TAG_TTCF = 0x66637474u; // 'ttcf' little-endian in GetFontData

        if (face.length == 0 || face.length > 63)
            return false;
        auto dc = CreateCompatibleDC(null);
        if (dc is null)
            return false;
        scope (exit)
            DeleteDC(dc);

        auto f = CreateFontW(-32, 0, 0, 0, bold ? FW_BOLD : FW_NORMAL, 0, 0, 0,
            DEFAULT_CHARSET, OUT_TT_PRECIS, CLIP_DEFAULT_PRECIS, DEFAULT_QUALITY,
            DEFAULT_PITCH | FF_DONTCARE, face.toUTF16z);
        if (f is null)
            return false;
        scope (exit)
            DeleteObject(f);

        auto old = SelectObject(dc, f);
        scope (exit)
            SelectObject(dc, old);

        wchar[64] actualBuf = 0;
        int actualLen = GetTextFaceW(dc, cast(int) actualBuf.length, actualBuf.ptr);
        while (actualLen > 0 && actualBuf[actualLen - 1] == 0)
            actualLen--;
        if (actualLen <= 0)
            return false;
        import std.utf : toUTF8;
        const actualName = actualBuf[0 .. actualLen].toUTF8;
        // Reject Windows silent font substitution (e.g. returning Arial for missing Iosevka).
        if (asciiLowerKey(actualName) != asciiLowerKey(face))
            return false;

        const ttcSize = GetFontData(dc, TAG_TTCF, 0, null, 0);
        if (ttcSize != GDI_ERROR && ttcSize > 12)
        {
            auto buf = new ubyte[ttcSize];
            if (GetFontData(dc, TAG_TTCF, 0, buf.ptr, ttcSize) == GDI_ERROR)
                return false;
            uint matchedIdx = 0;
            // Match active face's first sfnt table (tag + offset) against each TTC subfont header.
            ubyte[32] faceHdr = 0;
            if (GetFontData(dc, 0, 0, faceHdr.ptr, cast(uint) faceHdr.length) >= 28)
            {
                const targetTag = faceHdr[12 .. 16];
                const targetOff = be32(faceHdr[], 20);
                const numFonts = be32(buf[], 8);
                foreach (uint fi; 0 .. numFonts)
                {
                    const fp = 12 + cast(size_t) fi * 4;
                    if (fp + 4 > buf.length)
                        break;
                    const dirOff = be32(buf[], fp);
                    if (dirOff + 28 > buf.length)
                        continue;
                    if (buf[dirOff + 12 .. dirOff + 16] == targetTag && be32(buf[], dirOff + 20) == targetOff)
                    {
                        matchedIdx = fi;
                        break;
                    }
                }
            }
            outBytes = buf;
            outIndex = matchedIdx;
            return true;
        }

        const sfntSize = GetFontData(dc, 0, 0, null, 0);
        if (sfntSize == GDI_ERROR || sfntSize < 12)
            return false;
        auto buf = new ubyte[sfntSize];
        if (GetFontData(dc, 0, 0, buf.ptr, sfntSize) == GDI_ERROR)
            return false;
        outBytes = buf;
        outIndex = 0;
        return true;
    }
    else
    {
        import std.conv : to;
        import std.process : Config, execute;
        import std.string : split, strip;

        try
        {
            const pattern = bold ? (face.idup ~ ":weight=bold") : face.idup;
            auto r = execute(["fc-match", "-f", "%{family}\t%{file}\t%{index}\n", pattern],
                null, Config.suppressConsole);
            if (r.status != 0)
                return false;
            auto parts = r.output.strip.split('\t');
            if (parts.length < 2)
                return false;
            const wantLow = asciiLowerKey(face);
            bool matched = false;
            foreach (fam; parts[0].split(','))
                if (asciiLowerKey(fam.strip) == wantLow)
                    matched = true;
            if (!matched || !exists(parts[1]))
                return false;
            outBytes = cast(ubyte[]) read(parts[1]);
            outIndex = parts.length >= 3 ? to!uint(parts[2].strip) : 0;
            return outBytes.length > 0;
        }
        catch (Exception)
        {
            return false;
        }
    }
}

private string environmentGet(string name) @trusted
{
    import std.process : environment;
    try
        return environment.get(name, null);
    catch (Exception)
        return null;
}

unittest
{
    auto reg = uiFontBytes(false);
    auto bold = uiFontBytes(true);
    if (reg.length)
    {
        const wide = measureUiFontText("WWWW", 14, false);
        const narrow = measureUiFontText("iiii", 14, false);
        assert(wide > narrow * 1.5f);
    }
    if (bold.length)
    {
        assert(measureUiFontText("Open Browser", 13, true) > 40);
    }
    if (reg.length)
    {
        installUiFontTextMeasure();
        import dew.layout : textMeasureWithFont, measureText;
        assert(textMeasureWithFont !is null);
        // Unmapped control / missing glyphs must contribute 0 advance (matching Vello renderer)
        assert(measureUiFontText("\uFFFE", 14, false) == 0);
        // Without a separate bold font, measurement matches regular advance (no synthetic 1.08x drift)
        if (!bold.length)
            assert(measureUiFontText("Hello World", 14, true) == measureUiFontText("Hello World", 14, false));
        assert(measureText("Hello", 14, false, null) == measureUiFontText("Hello", 14, false));
    }
    version (Windows)
    {
        uint consIdx = 0;
        assert(preloadSystemFontFamily("Consolas"));
        auto consBytes = uiFontBytesForFamily("Consolas", false, consIdx);
        assert(consBytes.length > 0);
        if (reg.length)
            assert(consBytes != reg);
        assert(!preloadSystemFontFamily("DefinitelyNotARealFontFamilyXYZ"));
    }
}
