/// Pure D ICC v2 / v4 RGB matrix+TRC profile parser (zero external dependencies).
/// Supports `desc`/`mluc`, `rXYZ`/`gXYZ`/`bXYZ`/`wtpt`/`chad` (Bradford D50->D65 adaptation),
/// `curv` (count 0/1/N), `para` (function types 0..4), and CLUT-only detection (`A2B0`/`B2A0`).
module dew.icc;

import dew.color;
import std.algorithm : clamp, max, min;
import std.math : fabs, isFinite;
import std.string : strip;

/// Parsed ICC profile metadata plus normalized D65 `RgbColorProfile` (when matrix+TRC is valid).
struct ParsedIccProfile
{
    bool valid;
    bool usableMatrixTrc;
    bool isLutOnly;
    ubyte majorVersion;
    ubyte minorVersion;
    string profileClass;
    string dataColorSpace;
    string pcsSpace;
    string description;
    string estimatedGamutLabel = "sRGB-class";
    float gamutAreaRatioSrgb = 1.0f;
    RgbColorProfile profile;
}

private uint readU32BE(const(ubyte)[] b, size_t off) @safe @nogc pure nothrow
{
    return (cast(uint) b[off] << 24)
         | (cast(uint) b[off + 1] << 16)
         | (cast(uint) b[off + 2] << 8)
         | cast(uint) b[off + 3];
}

private ushort readU16BE(const(ubyte)[] b, size_t off) @safe @nogc pure nothrow
{
    return cast(ushort)((cast(uint) b[off] << 8) | cast(uint) b[off + 1]);
}

private int readS32BE(const(ubyte)[] b, size_t off) @safe @nogc pure nothrow
{
    return cast(int) readU32BE(b, off);
}

private float readS15Fixed16(const(ubyte)[] b, size_t off) @safe @nogc pure nothrow
{
    return cast(float) readS32BE(b, off) / 65536.0f;
}

private string readTagSig(const(ubyte)[] b, size_t off) @safe pure nothrow
{
    char[4] buf;
    foreach (i; 0 .. 4)
    {
        const ubyte ch = b[off + i];
        buf[i] = (ch >= 32 && ch < 127) ? cast(char) ch : '?';
    }
    return buf.idup;
}

private struct TagSpan
{
    string sig;
    size_t offset;
    size_t size;
}

private bool parseXyzTag(const(ubyte)[] bytes, TagSpan sp, out Vec3 xyz) @safe @nogc pure nothrow
{
    if (sp.size < 20 || sp.offset + 20 > bytes.length)
        return false;
    if (bytes[sp.offset .. sp.offset + 4] != "XYZ ")
        return false;
    xyz.x = readS15Fixed16(bytes, sp.offset + 8);
    xyz.y = readS15Fixed16(bytes, sp.offset + 12);
    xyz.z = readS15Fixed16(bytes, sp.offset + 16);
    return isFinite(xyz.x) && isFinite(xyz.y) && isFinite(xyz.z);
}

private bool parseChadTag(const(ubyte)[] bytes, TagSpan sp, out Mat3 chad) @safe @nogc pure nothrow
{
    if (sp.size < 44 || sp.offset + 44 > bytes.length)
        return false;
    if (bytes[sp.offset .. sp.offset + 4] != "sf32")
        return false;
    foreach (i; 0 .. 9)
    {
        chad.m[i] = readS15Fixed16(bytes, sp.offset + 8 + i * 4);
        if (!isFinite(chad.m[i]))
            return false;
    }
    return fabs(chad.determinant()) > 1e-6;
}

private bool parseTrcTag(const(ubyte)[] bytes, TagSpan sp, out TransferCurve tc) @safe @nogc pure nothrow
{
    if (sp.size < 12 || sp.offset + 12 > bytes.length)
        return false;
    const auto typeSig = bytes[sp.offset .. sp.offset + 4];
    if (typeSig == "curv")
    {
        const uint count = readU32BE(bytes, sp.offset + 8);
        if (count == 0)
        {
            tc = TransferCurve.linearCurve();
            return true;
        }
        if (count == 1)
        {
            if (sp.size < 14 || sp.offset + 14 > bytes.length)
                return false;
            const float g = cast(float) readU16BE(bytes, sp.offset + 12) / 256.0f;
            tc = TransferCurve.gammaCurve(g);
            return true;
        }
        if (sp.offset + 12 + cast(size_t) count * 2 > bytes.length)
            return false;
        tc = TransferCurve.init;
        tc.kind = TransferKind.lut1D;
        foreach (i; 0 .. 256)
        {
            const double pos = (cast(double) i / 255.0) * (count - 1);
            const size_t idx0 = cast(size_t) pos;
            const size_t idx1 = min(cast(size_t)(count - 1), idx0 + 1);
            const float frac = cast(float)(pos - idx0);
            const float v0 = cast(float) readU16BE(bytes, sp.offset + 12 + idx0 * 2) / 65535.0f;
            const float v1 = cast(float) readU16BE(bytes, sp.offset + 12 + idx1 * 2) / 65535.0f;
            tc.lut[i] = clamp(v0 * (1.0f - frac) + v1 * frac, 0.0f, 1.0f);
        }
        return true;
    }
    if (typeSig == "para")
    {
        if (sp.size < 16 || sp.offset + 16 > bytes.length)
            return false;
        const ushort funcType = readU16BE(bytes, sp.offset + 8);
        static immutable size_t[5] paramCounts = [1, 3, 4, 5, 7];
        if (funcType >= paramCounts.length)
            return false;
        const size_t need = 12 + paramCounts[funcType] * 4;
        if (sp.size < need || sp.offset + need > bytes.length)
            return false;
        float[7] p = 0;
        foreach (i; 0 .. paramCounts[funcType])
            p[i] = readS15Fixed16(bytes, sp.offset + 12 + i * 4);

        tc = TransferCurve.init;
        tc.kind = TransferKind.parametric;
        final switch (funcType)
        {
        case 0: // Y = X^g
            tc = TransferCurve.gammaCurve(p[0]);
            return true;
        case 1: // Y = (aX + b)^g for X >= -b/a else 0
            tc.pG = p[0]; tc.pA = p[1]; tc.pB = p[2];
            tc.pC = 0; tc.pD = p[1] != 0 ? -p[2] / p[1] : 0; tc.pE = 0; tc.pF = 0;
            return true;
        case 2: // Y = (aX + b)^g + c for X >= -b/a else c
            tc.pG = p[0]; tc.pA = p[1]; tc.pB = p[2];
            tc.pC = 0; tc.pD = p[1] != 0 ? -p[2] / p[1] : 0; tc.pE = p[3]; tc.pF = p[3];
            return true;
        case 3: // Y = (aX + b)^g for X >= d else cX
            tc.pG = p[0]; tc.pA = p[1]; tc.pB = p[2];
            tc.pC = p[3]; tc.pD = p[4]; tc.pE = 0; tc.pF = 0;
            return true;
        case 4: // Y = (aX + b)^g + e for X >= d else cX + f
            tc.pG = p[0]; tc.pA = p[1]; tc.pB = p[2];
            tc.pC = p[3]; tc.pD = p[4]; tc.pE = p[5]; tc.pF = p[6];
            return true;
        }
    }
    return false;
}

private string parseDescTag(const(ubyte)[] bytes, TagSpan sp) @safe pure nothrow
{
    if (sp.size < 12 || sp.offset + 12 > bytes.length)
        return "";
    const auto typeSig = bytes[sp.offset .. sp.offset + 4];
    if (typeSig == "desc")
    {
        const uint ascLen = readU32BE(bytes, sp.offset + 8);
        if (ascLen == 0 || sp.offset + 12 + ascLen > bytes.length)
            return "";
        size_t n = ascLen;
        while (n > 0 && bytes[sp.offset + 12 + n - 1] == 0)
            n--;
        char[] outStr = new char[n];
        foreach (i; 0 .. n)
        {
            const ubyte ch = bytes[sp.offset + 12 + i];
            outStr[i] = (ch >= 32 && ch < 127) ? cast(char) ch : ' ';
        }
        return outStr.idup.strip;
    }
    if (typeSig == "mluc")
    {
        if (sp.size < 28 || sp.offset + 28 > bytes.length)
            return "";
        const uint recCount = readU32BE(bytes, sp.offset + 8);
        if (recCount == 0)
            return "";
        const uint strLen = readU32BE(bytes, sp.offset + 20);
        const uint strOff = readU32BE(bytes, sp.offset + 24);
        if (strLen < 2 || sp.offset + strOff + strLen > bytes.length)
            return "";
        const size_t wCount = strLen / 2;
        char[] ascii;
        ascii.reserve(wCount);
        foreach (i; 0 .. wCount)
        {
            const ushort wc = readU16BE(bytes, sp.offset + strOff + i * 2);
            if (wc == 0)
                break;
            ascii ~= (wc >= 32 && wc < 127) ? cast(char) wc : '?';
        }
        return ascii.idup.strip;
    }
    return "";
}

private float gamutTriangleArea(const ref Mat3 toXyzD65) @safe @nogc pure nothrow
{
    static void toXy(Vec3 xyz, out float x, out float y) @safe @nogc pure nothrow
    {
        const float sum = xyz.x + xyz.y + xyz.z;
        if (fabs(sum) < 1e-6f) { x = 0; y = 0; return; }
        x = xyz.x / sum;
        y = xyz.y / sum;
    }
    float rx, ry, gx, gy, bx, by;
    toXy(Vec3(toXyzD65.m[0], toXyzD65.m[3], toXyzD65.m[6]), rx, ry);
    toXy(Vec3(toXyzD65.m[1], toXyzD65.m[4], toXyzD65.m[7]), gx, gy);
    toXy(Vec3(toXyzD65.m[2], toXyzD65.m[5], toXyzD65.m[8]), bx, by);
    return 0.5f * fabs((rx * (gy - by)) + (gx * (by - ry)) + (bx * (ry - gy)));
}

/// Parse an ICC v2 or v4 profile byte buffer into a normalized D65 `RgbColorProfile`.
bool parseIccProfile(const(ubyte)[] bytes, out ParsedIccProfile result) @safe pure nothrow
{
    result = ParsedIccProfile.init;
    if (bytes.length < 132)
        return false;
    const uint declSize = readU32BE(bytes, 0);
    if (declSize < 132 || declSize > bytes.length)
        return false;
    if (bytes[36 .. 40] != "acsp")
        return false;

    result.majorVersion = bytes[8];
    result.minorVersion = cast(ubyte)(bytes[9] >> 4);
    result.profileClass = readTagSig(bytes, 12);
    result.dataColorSpace = readTagSig(bytes, 16);
    result.pcsSpace = readTagSig(bytes, 20);
    result.valid = true;

    const uint tagCount = readU32BE(bytes, 128);
    if (tagCount > 1024 || 132 + cast(size_t) tagCount * 12 > bytes.length)
        return false;

    TagSpan rXyz, gXyz, bXyz, wtpt, chad, rTrc, gTrc, bTrc, desc;
    bool hasR, hasG, hasB, hasW, hasChad, hasRT, hasGT, hasBT, hasDesc, hasClut;

    foreach (i; 0 .. tagCount)
    {
        const size_t base = 132 + cast(size_t) i * 12;
        const string sig = readTagSig(bytes, base);
        const uint off = readU32BE(bytes, base + 4);
        const uint sz = readU32BE(bytes, base + 8);
        if (cast(size_t) off + sz > bytes.length)
            continue;
        auto sp = TagSpan(sig, off, sz);
        switch (sig)
        {
        case "rXYZ": rXyz = sp; hasR = true; break;
        case "gXYZ": gXyz = sp; hasG = true; break;
        case "bXYZ": bXyz = sp; hasB = true; break;
        case "wtpt": wtpt = sp; hasW = true; break;
        case "chad": chad = sp; hasChad = true; break;
        case "rTRC": rTrc = sp; hasRT = true; break;
        case "gTRC": gTrc = sp; hasGT = true; break;
        case "bTRC": bTrc = sp; hasBT = true; break;
        case "desc": desc = sp; hasDesc = true; break;
        case "A2B0":
        case "B2A0": hasClut = true; break;
        default: break;
        }
    }

    if (hasDesc)
        result.description = parseDescTag(bytes, desc);
    if (!result.description.length)
        result.description = "ICC Profile";

    if (result.dataColorSpace != "RGB " || result.pcsSpace != "XYZ ")
    {
        result.isLutOnly = hasClut;
        return true;
    }

    if (!hasR || !hasG || !hasB || !hasRT || !hasGT || !hasBT)
    {
        result.isLutOnly = hasClut;
        return true;
    }

    Vec3 cR, cG, cB;
    TransferCurve tcR, tcG, tcB;
    if (!parseXyzTag(bytes, rXyz, cR) || !parseXyzTag(bytes, gXyz, cG) || !parseXyzTag(bytes, bXyz, cB))
    {
        result.isLutOnly = hasClut;
        return true;
    }
    if (!parseTrcTag(bytes, rTrc, tcR) || !parseTrcTag(bytes, gTrc, tcG) || !parseTrcTag(bytes, bTrc, tcB))
    {
        result.isLutOnly = hasClut;
        return true;
    }

    // ICC PCS is D50; adapt matrix columns from D50 -> D65 (invert chad if valid, else standard Bradford).
    Mat3 toXyzD50 = Mat3.fromColumns(cR, cG, cB);
    Mat3 adaptToD65 = bradfordD50ToD65();
    if (hasChad)
    {
        Mat3 chadMat, chadInv;
        if (parseChadTag(bytes, chad, chadMat) && chadMat.invert(chadInv))
            adaptToD65 = chadInv;
    }
    Mat3 toXyzD65 = adaptToD65 * toXyzD50;
    Mat3 fromXyzD65;
    if (!toXyzD65.invert(fromXyzD65))
        return true;

    // Suppress unused warning when wtpt exists (kept for diagnostics).
    if (hasW)
    {
        Vec3 wp;
        parseXyzTag(bytes, wtpt, wp);
    }

    const float area = gamutTriangleArea(toXyzD65);
    const float srgbArea = gamutTriangleArea(RgbColorProfile.srgb().toXyzD65);
    const float ratio = srgbArea > 1e-6f ? (area / srgbArea) : 1.0f;
    result.gamutAreaRatioSrgb = ratio;
    if (ratio >= 1.50f)
        result.estimatedGamutLabel = "Wide Gamut (Rec. 2020-class)";
    else if (ratio >= 1.18f)
    {
        // Adobe RGB expands green significantly vs Display P3's red+green.
        const float p3Gx = toXyzD65.m[1] / max(1e-5f, toXyzD65.m[1] + toXyzD65.m[4] + toXyzD65.m[7]);
        result.estimatedGamutLabel = p3Gx < 0.235f ? "Adobe RGB-class" : "Display P3-class";
    }
    else
        result.estimatedGamutLabel = "sRGB-class";

    result.profile.name = result.description;
    result.profile.standardSpace = ColorSpace.srgb;
    result.profile.isCustomIcc = true;
    result.profile.toXyzD65 = toXyzD65;
    result.profile.fromXyzD65 = fromXyzD65;
    result.profile.trcR = tcR;
    result.profile.trcG = tcG;
    result.profile.trcB = tcB;
    result.profile.recomputeHash();
    result.usableMatrixTrc = true;
    return true;
}

// ---------------------------------------------------------------------------
// Unit tests (synthetic ICC v2 & v4 profiles)
// ---------------------------------------------------------------------------

unittest
{
    static void putU32(ref ubyte[] b, size_t off, uint v)
    {
        b[off + 0] = cast(ubyte)((v >> 24) & 0xFF);
        b[off + 1] = cast(ubyte)((v >> 16) & 0xFF);
        b[off + 2] = cast(ubyte)((v >> 8) & 0xFF);
        b[off + 3] = cast(ubyte)(v & 0xFF);
    }
    static void putU16(ref ubyte[] b, size_t off, ushort v)
    {
        b[off + 0] = cast(ubyte)((v >> 8) & 0xFF);
        b[off + 1] = cast(ubyte)(v & 0xFF);
    }
    static void putS15F16(ref ubyte[] b, size_t off, float v)
    {
        putU32(b, off, cast(uint) cast(int)(v * 65536.0f + (v >= 0 ? 0.5f : -0.5f)));
    }
    static ubyte[] makeXyzPayload(Vec3 v)
    {
        ubyte[] p = new ubyte[20];
        p[0 .. 4] = cast(const(ubyte)[]) "XYZ ";
        putS15F16(p, 8, v.x);
        putS15F16(p, 12, v.y);
        putS15F16(p, 16, v.z);
        return p;
    }
    static ubyte[] buildSyntheticIcc(ubyte majorVer, string descName, const ref RgbColorProfile srcD65,
        bool useParaSrgb, bool clutOnly)
    {
        static struct RawTag { string sig; ubyte[] data; }
        RawTag[] tags;
        if (majorVer >= 4)
        {
            ubyte[] ml = new ubyte[28 + descName.length * 2];
            ml[0 .. 4] = cast(const(ubyte)[]) "mluc";
            putU32(ml, 8, 1);
            putU32(ml, 12, 12);
            ml[16 .. 20] = cast(const(ubyte)[]) "enUS";
            putU32(ml, 20, cast(uint)(descName.length * 2));
            putU32(ml, 24, 28);
            foreach (i, char ch; descName)
                putU16(ml, 28 + i * 2, cast(ushort) ch);
            tags ~= RawTag("desc", ml);
        }
        else
        {
            ubyte[] ds = new ubyte[12 + descName.length + 1];
            ds[0 .. 4] = cast(const(ubyte)[]) "desc";
            putU32(ds, 8, cast(uint)(descName.length + 1));
            ds[12 .. 12 + descName.length] = cast(const(ubyte)[]) descName;
            tags ~= RawTag("desc", ds);
        }

        if (clutOnly)
        {
            ubyte[] dummy = new ubyte[16];
            tags ~= RawTag("A2B0", dummy);
        }
        else
        {
            const Mat3 d65ToD50 = bradfordAdaptationMatrix(illuminantD65, illuminantD50);
            const Mat3 mD50 = d65ToD50 * srcD65.toXyzD65;
            tags ~= RawTag("rXYZ", makeXyzPayload(Vec3(mD50.m[0], mD50.m[3], mD50.m[6])));
            tags ~= RawTag("gXYZ", makeXyzPayload(Vec3(mD50.m[1], mD50.m[4], mD50.m[7])));
            tags ~= RawTag("bXYZ", makeXyzPayload(Vec3(mD50.m[2], mD50.m[5], mD50.m[8])));
            tags ~= RawTag("wtpt", makeXyzPayload(illuminantD50));

            ubyte[] trc;
            if (useParaSrgb)
            {
                trc = new ubyte[32];
                trc[0 .. 4] = cast(const(ubyte)[]) "para";
                putU16(trc, 8, 3);
                putS15F16(trc, 12, 2.4f);
                putS15F16(trc, 16, 1.0f / 1.055f);
                putS15F16(trc, 20, 0.055f / 1.055f);
                putS15F16(trc, 24, 1.0f / 12.92f);
                putS15F16(trc, 28, 0.04045f);
            }
            else
            {
                trc = new ubyte[14];
                trc[0 .. 4] = cast(const(ubyte)[]) "curv";
                putU32(trc, 8, 1);
                putU16(trc, 12, cast(ushort)(2.2f * 256.0f + 0.5f));
            }
            tags ~= RawTag("rTRC", trc);
            tags ~= RawTag("gTRC", trc);
            tags ~= RawTag("bTRC", trc);
        }

        size_t dataOff = 132 + tags.length * 12;
        size_t total = dataOff;
        foreach (ref t; tags) total += t.data.length;

        ubyte[] blob = new ubyte[total];
        putU32(blob, 0, cast(uint) total);
        blob[8] = majorVer;
        blob[12 .. 16] = cast(const(ubyte)[]) "mntr";
        blob[16 .. 20] = cast(const(ubyte)[]) "RGB ";
        blob[20 .. 24] = cast(const(ubyte)[]) "XYZ ";
        blob[36 .. 40] = cast(const(ubyte)[]) "acsp";
        putU32(blob, 128, cast(uint) tags.length);

        size_t cur = dataOff;
        foreach (i, ref t; tags)
        {
            const size_t tb = 132 + i * 12;
            blob[tb .. tb + 4] = cast(const(ubyte)[]) t.sig;
            putU32(blob, tb + 4, cast(uint) cur);
            putU32(blob, tb + 8, cast(uint) t.data.length);
            blob[cur .. cur + t.data.length] = t.data[];
            cur += t.data.length;
        }
        return blob;
    }

    // 1. ICC v4 Display P3 with `para` type 3 and `mluc` description.
    const p3 = RgbColorProfile.forSpace(ColorSpace.displayP3);
    ParsedIccProfile parsedP3;
    assert(parseIccProfile(buildSyntheticIcc(4, "Test Display P3", p3, true, false), parsedP3));
    assert(parsedP3.valid && parsedP3.usableMatrixTrc && !parsedP3.isLutOnly);
    assert(parsedP3.description == "Test Display P3");
    assert(parsedP3.estimatedGamutLabel == "Display P3-class");
    foreach (i; 0 .. 9)
        assert(fabs(parsedP3.profile.toXyzD65.m[i] - p3.toXyzD65.m[i]) < 2e-3f);

    // 2. ICC v2 sRGB with `curv` gamma 2.2 and ASCII `desc`.
    const srgb = RgbColorProfile.srgb();
    ParsedIccProfile parsedV2;
    assert(parseIccProfile(buildSyntheticIcc(2, "Legacy sRGB", srgb, false, false), parsedV2));
    assert(parsedV2.valid && parsedV2.usableMatrixTrc);
    assert(parsedV2.description == "Legacy sRGB");
    assert(parsedV2.estimatedGamutLabel == "sRGB-class");
    assert(parsedV2.profile.trcR.kind == TransferKind.gamma);

    // 3. CLUT-only detection.
    ParsedIccProfile parsedLut;
    assert(parseIccProfile(buildSyntheticIcc(4, "LUT Monitor", srgb, true, true), parsedLut));
    assert(parsedLut.valid && parsedLut.isLutOnly && !parsedLut.usableMatrixTrc);

    // 4. Truncated/corrupt rejection.
    ParsedIccProfile bad;
    assert(!parseIccProfile([0, 1, 2, 3], bad));
    ubyte[] badMagic = buildSyntheticIcc(4, "Bad", srgb, true, false);
    badMagic[36] = 'X';
    assert(!parseIccProfile(badMagic, bad));
}
