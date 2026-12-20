/// Contiguous pointer-stable chunked bump allocator for UI frame / tree storage.
module dew.arena;

import core.stdc.stdlib : malloc, free;
import core.stdc.string : memcpy;

/// Linear chunked arena; reset between frames or rebuilds. Not thread-safe.
/// Never calls `realloc`: all returned pointers stay valid until `reset()` or `dispose()`.
struct Arena
{
    private struct Chunk
    {
        Chunk* next;
        ubyte* data;
        size_t capacity;
        size_t used;
    }

    enum size_t defaultChunkSize = 16384;

    private Chunk* head;
    private Chunk* current;
    private size_t totalUsed;
    private size_t totalCap;

    @disable this(this);

    private static Chunk* allocChunk(size_t minBytes) @trusted @nogc nothrow
    {
        enum size_t hdrAligned = (Chunk.sizeof + 15) & ~size_t(15);
        const size_t cap = minBytes < defaultChunkSize ? defaultChunkSize : minBytes;
        auto raw = cast(ubyte*) malloc(hdrAligned + cap);
        if (!raw)
            assert(0, "Arena.allocChunk OOM");
        auto c = cast(Chunk*) raw;
        c.next = null;
        c.data = raw + hdrAligned;
        c.capacity = cap;
        c.used = 0;
        return c;
    }

    @property size_t used() const @safe @nogc pure nothrow
    {
        return totalUsed;
    }

    @property size_t capacity() const @safe @nogc pure nothrow
    {
        return totalCap;
    }

    void reserve(size_t bytes) @trusted @nogc nothrow
    {
        if (head is null)
        {
            auto c = allocChunk(bytes);
            head = c;
            current = c;
            totalCap = c.capacity;
            return;
        }
        if (current.capacity - current.used >= bytes)
            return;
        // Reuse subsequent already-allocated chunks after reset()
        for (auto next = current.next; next !is null; next = next.next)
        {
            if (next.capacity >= bytes)
            {
                current = next;
                return;
            }
        }
        size_t want = current.capacity * 2;
        if (want < bytes)
            want = bytes;
        auto c = allocChunk(want);
        c.next = current.next;
        current.next = c;
        current = c;
        totalCap += c.capacity;
    }

    void* alloc(size_t bytes, size_t align_ = (void*).sizeof) @trusted @nogc nothrow
    {
        if (align_ == 0)
            align_ = 1;
        if (current is null)
            reserve(bytes + align_);
        size_t addr = cast(size_t)(current.data + current.used);
        size_t pad = (align_ - (addr % align_)) % align_;
        if (current.used + pad + bytes > current.capacity)
        {
            reserve(bytes + align_);
            addr = cast(size_t)(current.data + current.used);
            pad = (align_ - (addr % align_)) % align_;
        }
        current.used += pad;
        void* p = current.data + current.used;
        current.used += bytes;
        totalUsed += pad + bytes;
        return p;
    }

    T* make(T)(auto ref T value) @trusted @nogc nothrow
    {
        auto p = cast(T*) alloc(T.sizeof, T.alignof);
        *p = value;
        return p;
    }

    T[] allocArray(T)(size_t count) @trusted @nogc nothrow
    {
        if (!count)
            return null;
        auto p = cast(T*) alloc(T.sizeof * count, T.alignof);
        foreach (i; 0 .. count)
            p[i] = T.init;
        return p[0 .. count];
    }

    T[] dupSlice(T)(const(T)[] src) @trusted @nogc nothrow
    {
        if (!src.length)
            return null;
        auto p = cast(T*) alloc(T.sizeof * src.length, T.alignof);
        memcpy(p, src.ptr, T.sizeof * src.length);
        return p[0 .. src.length];
    }

    char[] dupString(const(char)[] s) @trusted @nogc nothrow
    {
        if (!s.length)
            return null;
        auto p = cast(char*) alloc(s.length, 1);
        memcpy(p, s.ptr, s.length);
        return p[0 .. s.length];
    }

    size_t bytesUsed() const @safe @nogc pure nothrow
    {
        return totalUsed;
    }

    size_t bytesCapacity() const @safe @nogc pure nothrow
    {
        return totalCap;
    }

    void reset() @trusted @nogc nothrow
    {
        for (auto c = head; c !is null; c = c.next)
            c.used = 0;
        current = head;
        totalUsed = 0;
    }

    void dispose() @trusted @nogc nothrow
    {
        auto c = head;
        while (c !is null)
        {
            auto next = c.next;
            free(c);
            c = next;
        }
        head = null;
        current = null;
        totalUsed = 0;
        totalCap = 0;
    }

    ~this() @trusted @nogc nothrow
    {
        dispose();
    }
}

unittest
{
    @safe @nogc nothrow void runTest()
    {
        Arena a;
        auto raw = a.alloc(16, 8);
        assert(raw !is null);
        auto ip = a.make!int(42);
        assert(*ip == 42);
        auto arr = a.allocArray!int(4);
        assert(arr.length == 4);
        assert(arr[0] == 0 && arr[3] == 0);
        arr[2] = 99;
        auto s = a.dupString("dew-arena");
        assert(s == "dew-arena");
        auto cp = a.dupSlice(arr);
        assert(cp.length == 4 && cp[2] == 99);
        assert(a.bytesUsed() > 0);
        assert(a.bytesCapacity() >= a.bytesUsed());
        a.reset();
        assert(a.bytesUsed() == 0);
        a.dispose();
        assert(a.bytesCapacity() == 0);
    }

    runTest();
}

unittest
{
    // Regression test: pointer stability across multi-chunk growth (no realloc UAF)
    @trusted @nogc nothrow void runGrowthTest()
    {
        Arena a;
        auto stable = a.dupString("stable-before-growth");
        const origPtr = stable.ptr;
        // Allocate > 64 KB across multiple chunks to force growth
        foreach (_; 0 .. 8)
        {
            auto big = a.allocArray!ubyte(10 * 1024);
            assert(big.length == 10 * 1024);
            big[0] = 0xAA;
            big[$ - 1] = 0x55;
        }
        assert(stable.ptr is origPtr);
        assert(stable == "stable-before-growth");
        const capBeforeReset = a.bytesCapacity();
        assert(capBeforeReset >= 65536);
        a.reset();
        assert(a.bytesUsed() == 0);
        assert(a.bytesCapacity() == capBeforeReset);
        // Re-allocating after reset reuses existing chunks without growing
        auto reused = a.dupString("reused");
        assert(reused == "reused");
        assert(a.bytesCapacity() == capBeforeReset);
    }

    runGrowthTest();
}
