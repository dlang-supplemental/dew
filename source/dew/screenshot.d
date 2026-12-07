/// Pure-D RGBA8 -> PNG encoder and optional screenshot capture backend interface.
module dew.screenshot;

import std.zlib : compress;

/// Implemented by backends (`SoftwareBackend`, `GdiBackend`) that can read back RGBA8 pixels.
interface ScreenshotBackend
{
    bool captureRgba(out ubyte[] rgba, out uint width, out uint height) @safe;
}

/// Encode unpremultiplied RGBA8 row-major pixel data into a PNG byte buffer.
ubyte[] encodeRgbaToPng(const(ubyte)[] rgba, uint width, uint height) @trusted
{
    if (width == 0 || height == 0 || rgba.length < cast(size_t) width * height * 4)
        return null;

    // Build scanlines with filter byte 0 per row
    const stride = cast(size_t) width * 4;
    ubyte[] raw;
    raw.length = cast(size_t) height * (stride + 1);
    foreach (y; 0 .. height)
    {
        const dstOff = cast(size_t) y * (stride + 1);
        raw[dstOff] = 0; // filter None
        const srcOff = cast(size_t) y * stride;
        raw[dstOff + 1 .. dstOff + 1 + stride] = rgba[srcOff .. srcOff + stride];
    }

    auto compressed = cast(ubyte[]) compress(raw, 6);

    static immutable ubyte[8] sig = [0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A];
    ubyte[] png;
    png ~= sig[];

    ubyte[13] ihdr;
    writeBe32(ihdr[0 .. 4], width);
    writeBe32(ihdr[4 .. 8], height);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    appendChunk(png, "IHDR", ihdr[]);
    appendChunk(png, "IDAT", compressed);
    appendChunk(png, "IEND", null);
    return png;
}

private void writeBe32(ubyte[] dst, uint v) @safe @nogc pure nothrow
{
    dst[0] = cast(ubyte)(v >> 24);
    dst[1] = cast(ubyte)(v >> 16);
    dst[2] = cast(ubyte)(v >> 8);
    dst[3] = cast(ubyte)(v);
}

private void appendChunk(ref ubyte[] dst, const(char)[4] type, const(ubyte)[] data) @safe nothrow
{
    ubyte[4] lenBuf;
    writeBe32(lenBuf[], cast(uint) data.length);
    dst ~= lenBuf[];
    const typeStart = dst.length;
    dst ~= cast(const(ubyte)[]) type[];
    if (data.length)
        dst ~= data;
    const crc = crc32(dst[typeStart .. $]);
    ubyte[4] crcBuf;
    writeBe32(crcBuf[], crc);
    dst ~= crcBuf[];
}

private uint crc32(const(ubyte)[] data) @safe @nogc pure nothrow
{
    uint crc = 0xFFFF_FFFF;
    foreach (b; data)
    {
        crc ^= b;
        foreach (_; 0 .. 8)
            crc = (crc & 1) ? ((crc >> 1) ^ 0xEDB8_8320u) : (crc >> 1);
    }
    return crc ^ 0xFFFF_FFFF;
}

unittest
{
    ubyte[16] px;
    px[] = 255;
    auto png = encodeRgbaToPng(px[], 2, 2);
    assert(png.length > 32);
    assert(png[0 .. 8] == [0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A]);
}
