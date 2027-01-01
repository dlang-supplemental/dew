/// Shared last-frame buffer for a thin window host and a renderer process.
module dew.isolate.frame;

enum uint isolateFrameMagic = 0x44574652; // DWFR
enum uint isolateFrameVersion = 1;
enum uint isolateMaxWidth = 7680;
enum uint isolateMaxHeight = 4320;
enum uint isolateInputCap = 256;

enum IsolateInputKind : uint
{
    none = 0,
    mouseMove = 1,
    mouseDown = 2,
    mouseUp = 3,
    mouseWheel = 4,
    keyDown = 5,
    keyUp = 6,
    close = 7,
    resize = 8,
}

struct IsolateChrome
{
    float captionX, captionY, captionW, captionH;
    float closeX, closeY, closeW, closeH;
    float minX, minY, minW, minH;
    float maxX, maxY, maxW, maxH;
}

struct IsolateInput
{
    IsolateInputKind kind;
    int x, y;
    int wheel;
    uint key;
    uint buttons;
}

struct IsolateFrameHeader
{
    uint magic = isolateFrameMagic;
    uint version_ = isolateFrameVersion;
    uint width;
    uint height;
    uint stride;
    uint seq; /// even = stable, odd = writer in progress
    uint generation;
    uint rendererAlive;
    uint hostAlive;
    uint inputWrite;
    uint inputRead;
    IsolateChrome chrome;
    IsolateInput[isolateInputCap] inputs;
}

size_t isolateMappingBytes(uint width, uint height) @safe @nogc pure nothrow
{
    return IsolateFrameHeader.sizeof + cast(size_t) width * height * 4;
}

/// In-process stand-in used by tests and by the renderer before a mapping exists.
struct IsolateLocalFrame
{
    IsolateFrameHeader header;
    ubyte[] pixels;

    void resize(uint w, uint h) @safe
    {
        header.width = w;
        header.height = h;
        header.stride = w * 4;
        pixels.length = cast(size_t) w * h * 4;
    }

    void publish(const(ubyte)[] rgba, uint w, uint h, IsolateChrome chrome = IsolateChrome.init) @safe
    {
        if (w == 0 || h == 0 || rgba.length < cast(size_t) w * h * 4)
            return;
        header.seq |= 1;
        resize(w, h);
        pixels[] = rgba[0 .. pixels.length];
        header.chrome = chrome;
        header.generation++;
        header.rendererAlive = 1;
        header.seq = (header.seq + 1) & ~1u;
    }

    bool copyLatest(out ubyte[] rgba, out uint w, out uint h) @safe
    {
        if ((header.seq & 1) || header.width == 0 || pixels.length == 0)
            return false;
        w = header.width;
        h = header.height;
        rgba = pixels.dup;
        return true;
    }
}

version (Windows)
{
    import core.sys.windows.windows;
    import std.utf : toUTF16z;

    /// Named mapping shared by the window host and the renderer.
    struct IsolateSharedFrame
    {
        HANDLE mapping;
        IsolateFrameHeader* header;
        ubyte* pixels;
        size_t bytes;
        bool owner;

        bool create(string name, uint width, uint height) @trusted
        {
            close();
            if (width == 0 || height == 0 || width > isolateMaxWidth || height > isolateMaxHeight)
                return false;
            bytes = isolateMappingBytes(width, height);
            mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, null, PAGE_READWRITE,
                0, cast(DWORD) bytes, name.toUTF16z);
            if (mapping is null)
                return false;
            owner = true;
            return map(width, height);
        }

        bool open(string name) @trusted
        {
            close();
            mapping = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, name.toUTF16z);
            if (mapping is null)
                return false;
            owner = false;
            auto view = MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS, 0, 0, IsolateFrameHeader.sizeof);
            if (view is null)
            {
                close();
                return false;
            }
            auto probe = cast(IsolateFrameHeader*) view;
            const magic = probe.magic;
            const width = probe.width;
            const height = probe.height;
            UnmapViewOfFile(view);
            if (magic != isolateFrameMagic || width == 0 || height == 0)
            {
                close();
                return false;
            }
            return map(width, height);
        }

        bool publish(const(ubyte)[] rgba, uint width, uint height, IsolateChrome chrome = IsolateChrome.init) @trusted
        {
            if (header is null || width == 0 || height == 0)
                return false;
            if (width != header.width || height != header.height)
            {
                if (!owner)
                    return false;
                auto nameKeep = true;
                cast(void) nameKeep;
                // Recreate is the host's job. Renderer publishes only into the current size
                // unless the mapping was created large enough.
                if (cast(size_t) width * height * 4 + IsolateFrameHeader.sizeof > bytes)
                    return false;
            }
            header.seq |= 1;
            header.width = width;
            header.height = height;
            header.stride = width * 4;
            header.chrome = chrome;
            auto n = cast(size_t) width * height * 4;
            if (rgba.length < n)
            {
                header.seq = (header.seq + 1) & ~1u;
                return false;
            }
            pixels[0 .. n] = rgba[0 .. n];
            header.generation++;
            header.rendererAlive = 1;
            header.seq = (header.seq + 1) & ~1u;
            return true;
        }

        bool copyLatest(out ubyte[] rgba, out uint width, out uint height) @trusted
        {
            if (header is null)
                return false;
            const seq1 = header.seq;
            if (seq1 & 1)
                return false;
            width = header.width;
            height = header.height;
            if (width == 0 || height == 0)
                return false;
            auto n = cast(size_t) width * height * 4;
            rgba.length = n;
            rgba[] = pixels[0 .. n];
            return header.seq == seq1;
        }

        bool pushInput(IsolateInput ev) @trusted @nogc nothrow
        {
            if (header is null)
                return false;
            const next = (header.inputWrite + 1) % isolateInputCap;
            if (next == header.inputRead)
                return false;
            header.inputs[header.inputWrite] = ev;
            header.inputWrite = next;
            return true;
        }

        bool popInput(out IsolateInput ev) @trusted @nogc nothrow
        {
            if (header is null || header.inputRead == header.inputWrite)
                return false;
            ev = header.inputs[header.inputRead];
            header.inputRead = (header.inputRead + 1) % isolateInputCap;
            return true;
        }

        void close() @trusted
        {
            if (header !is null)
            {
                UnmapViewOfFile(header);
                header = null;
                pixels = null;
            }
            if (mapping !is null)
            {
                CloseHandle(mapping);
                mapping = null;
            }
            bytes = 0;
        }

    private:
        uint headerSafeWidth() @trusted
        {
            return header is null ? 0 : header.width;
        }

        uint headerSafeHeight() @trusted
        {
            return header is null ? 0 : header.height;
        }

        bool map(uint width, uint height) @trusted
        {
            bytes = isolateMappingBytes(width, height);
            auto view = MapViewOfFile(mapping, FILE_MAP_ALL_ACCESS, 0, 0, bytes);
            if (view is null)
            {
                close();
                return false;
            }
            header = cast(IsolateFrameHeader*) view;
            pixels = cast(ubyte*) view + IsolateFrameHeader.sizeof;
            if (owner)
            {
                *header = IsolateFrameHeader.init;
                header.magic = isolateFrameMagic;
                header.version_ = isolateFrameVersion;
                header.width = width;
                header.height = height;
                header.stride = width * 4;
                header.hostAlive = 1;
            }
            return header.magic == isolateFrameMagic;
        }
    }
}

unittest
{
    IsolateLocalFrame frame;
    ubyte[] src = new ubyte[8 * 4 * 4];
    src[0] = 9;
    frame.publish(src, 8, 4);
    ubyte[] outPx;
    uint w, h;
    assert(frame.copyLatest(outPx, w, h));
    assert(w == 8 && h == 4);
    assert(outPx[0] == 9);
}
