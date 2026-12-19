/// High-speed reusable caches for 2D engines: O(1) LRU cache, resampled image cache,
/// vector sprite cache, and text-wrap measurement cache.
module dew.cache;

import std.algorithm : max;

/// Fast sampled 64-bit FNV-1a hash for pixel buffers (touches up to 64 evenly-spaced
/// 8-byte words plus length and tail bytes; nanoseconds even on multi-MB buffers).
ulong fastBytesHash64(const(ubyte)[] data) @trusted @nogc pure nothrow
{
    ulong h = 0xcbf29ce484222325UL ^ cast(ulong) data.length;
    enum ulong prime = 0x100000001b3UL;
    if (data.length == 0)
        return h;

    const size_t len = data.length;
    const size_t step = max(cast(size_t) 1, len / 64);
    for (size_t i = 0; i < len; i += step)
    {
        ulong word = 0;
        const size_t rem = len - i;
        if (rem >= 8)
        {
            const ubyte* p = data.ptr + i;
            word = cast(ulong) p[0]
                | (cast(ulong) p[1] << 8)
                | (cast(ulong) p[2] << 16)
                | (cast(ulong) p[3] << 24)
                | (cast(ulong) p[4] << 32)
                | (cast(ulong) p[5] << 40)
                | (cast(ulong) p[6] << 48)
                | (cast(ulong) p[7] << 56);
        }
        else
        {
            foreach (k; 0 .. rem)
                word |= cast(ulong) data[i + k] << (k * 8);
        }
        h ^= word;
        h *= prime;
    }

    const size_t tailStart = len > 8 ? len - 8 : 0;
    ulong tailWord = 0;
    foreach (k; tailStart .. len)
        tailWord |= cast(ulong) data[k] << ((k - tailStart) * 8);
    h ^= tailWord;
    h *= prime;
    return h;
}

/// Hash a UTF-8 string slice completely for text-layout cache keys.
ulong fastStrHash64(const(char)[] s) @safe @nogc pure nothrow
{
    ulong h = 0xcbf29ce484222325UL ^ cast(ulong) s.length;
    enum ulong prime = 0x100000001b3UL;
    foreach (c; s)
    {
        h ^= cast(ubyte) c;
        h *= prime;
    }
    return h;
}

/// Generic O(1) LRU cache supporting both entry-count and byte-budget caps.
struct LruCache(K, V)
{
    private struct Slot
    {
        K key;
        V value;
        size_t bytes;
        int prev = -1;
        int next = -1;
        bool alive;
    }

    size_t maxEntries = 256;
    size_t maxBytes = 32 * 1024 * 1024;

    private Slot[] _slots;
    private int[] _freeSlots;
    private int[K] _index;
    private int _head = -1; // Most recently used
    private int _tail = -1; // Least recently used
    private size_t _liveCount;
    private size_t _totalBytes;

    size_t hits;
    size_t misses;
    size_t evictions;

    this(size_t maxEntries, size_t maxBytes = 32 * 1024 * 1024) @safe nothrow
    {
        this.maxEntries = maxEntries;
        this.maxBytes = maxBytes;
    }

    size_t length() const @safe @nogc pure nothrow
    {
        return _liveCount;
    }

    size_t bytesUsed() const @safe @nogc pure nothrow
    {
        return _totalBytes;
    }

    void clear() @trusted nothrow
    {
        _slots.length = 0;
        _slots.assumeSafeAppend();
        _freeSlots.length = 0;
        _freeSlots.assumeSafeAppend();
        _index.clear();
        _head = -1;
        _tail = -1;
        _liveCount = 0;
        _totalBytes = 0;
    }

    /// Look up `key`; returns pointer to cached `V` (moving it to MRU) or `null` on miss.
    V* get(K key) @trusted nothrow
    {
        if (auto pIdx = key in _index)
        {
            const int idx = *pIdx;
            if (idx >= 0 && idx < cast(int) _slots.length && _slots[idx].alive)
            {
                moveToFront(idx);
                hits++;
                return &_slots[idx].value;
            }
        }
        misses++;
        return null;
    }

    /// Insert or replace `key` with byte weight `entryBytes`, evicting LRU entries to fit limits.
    V* put(K key, V value, size_t entryBytes = 0) @trusted nothrow
    {
        if (auto pIdx = key in _index)
        {
            const int idx = *pIdx;
            if (idx >= 0 && idx < cast(int) _slots.length && _slots[idx].alive)
            {
                _totalBytes = _totalBytes >= _slots[idx].bytes ? (_totalBytes - _slots[idx].bytes) : 0;
                _slots[idx].value = value;
                _slots[idx].bytes = entryBytes;
                _totalBytes += entryBytes;
                moveToFront(idx);
                evictIfNeeded(idx);
                return &_slots[idx].value;
            }
        }

        if (maxEntries == 0)
            return null;

        int idx;
        if (_freeSlots.length)
        {
            idx = _freeSlots[$ - 1];
            _freeSlots.length--;
            _freeSlots.assumeSafeAppend();
        }
        else
        {
            idx = cast(int) _slots.length;
            _slots.length = _slots.length + 1;
        }

        _slots[idx] = Slot(key, value, entryBytes, -1, -1, true);
        _index[key] = idx;
        linkFront(idx);
        _liveCount++;
        _totalBytes += entryBytes;
        evictIfNeeded(idx);
        return _slots[idx].alive ? &_slots[idx].value : null;
    }

    bool remove(K key) @trusted nothrow
    {
        auto pIdx = key in _index;
        if (pIdx is null)
            return false;
        const int idx = *pIdx;
        removeSlot(idx);
        return true;
    }

private:
    void linkFront(int idx) @safe @nogc nothrow
    {
        _slots[idx].prev = -1;
        _slots[idx].next = _head;
        if (_head >= 0)
            _slots[_head].prev = idx;
        _head = idx;
        if (_tail < 0)
            _tail = idx;
    }

    void unlink(int idx) @safe @nogc nothrow
    {
        const p = _slots[idx].prev;
        const n = _slots[idx].next;
        if (p >= 0)
            _slots[p].next = n;
        else
            _head = n;
        if (n >= 0)
            _slots[n].prev = p;
        else
            _tail = p;
        _slots[idx].prev = -1;
        _slots[idx].next = -1;
    }

    void moveToFront(int idx) @safe @nogc nothrow
    {
        if (idx == _head)
            return;
        unlink(idx);
        linkFront(idx);
    }

    void removeSlot(int idx) @trusted nothrow
    {
        if (idx < 0 || idx >= cast(int) _slots.length || !_slots[idx].alive)
            return;
        unlink(idx);
        _index.remove(_slots[idx].key);
        _totalBytes = _totalBytes >= _slots[idx].bytes ? (_totalBytes - _slots[idx].bytes) : 0;
        _liveCount--;
        _slots[idx] = Slot.init;
        _freeSlots ~= idx;
    }

    void evictIfNeeded(int protectedIdx) @trusted nothrow
    {
        while ((_liveCount > maxEntries || (maxBytes > 0 && _totalBytes > maxBytes)) && _tail >= 0)
        {
            const int victim = _tail;
            if (victim == protectedIdx)
            {
                if (_liveCount == 1)
                    break;
                const int prevVictim = _slots[victim].prev;
                if (prevVictim < 0)
                    break;
                removeSlot(prevVictim);
            }
            else
            {
                removeSlot(victim);
            }
            evictions++;
        }
    }
}

/// Cached resampled RGBA8 or BGRA8 raster surface.
struct ResampledSurface
{
    ubyte[] pixels;
    uint width;
    uint height;
    bool opaque;
    bool isBgra;
}

struct ResampledImageKey
{
    size_t srcPtr;
    size_t srcLen;
    ulong srcHash;
    uint srcW;
    uint srcH;
    uint dstW;
    uint dstH;
    ubyte fit;
    ubyte algo;
    uint scaleQ;
    uint tileScaleQ;
    uint alignXQ;
    uint alignYQ;
    bool isBgra;
}

/// LRU cache for resampled images (cards, thumbnails, scaled/tiled backdrops).
struct ResampledImageCache
{
    LruCache!(ResampledImageKey, ResampledSurface) lru = LruCache!(ResampledImageKey, ResampledSurface)(128, 32 * 1024 * 1024);

    static ResampledImageKey makeKey(const(ubyte)[] src, uint srcW, uint srcH,
        uint dstW, uint dstH, ubyte fit, ubyte algo,
        float scale = 1.0f, float tileScale = 1.0f,
        float alignX = 0.5f, float alignY = 0.5f, bool isBgra = false) @trusted @nogc pure nothrow
    {
        return ResampledImageKey(
            cast(size_t) src.ptr,
            src.length,
            fastBytesHash64(src),
            srcW,
            srcH,
            dstW,
            dstH,
            fit,
            algo,
            cast(uint)(scale * 256.0f + 0.5f),
            cast(uint)(tileScale * 256.0f + 0.5f),
            cast(uint)(alignX * 256.0f + 0.5f),
            cast(uint)(alignY * 256.0f + 0.5f),
            isBgra,
        );
    }

    ResampledSurface* get(ResampledImageKey key) @safe nothrow
    {
        return lru.get(key);
    }

    ResampledSurface* put(ResampledImageKey key, ubyte[] pixels, uint w, uint h, bool opaque, bool isBgra) @safe nothrow
    {
        return lru.put(key, ResampledSurface(pixels, w, h, opaque, isBgra), pixels.length);
    }

    void clear() @safe nothrow
    {
        lru.clear();
    }
}

/// Cached pre-rasterized premultiplied RGBA8 or BGRA8 vector icon sprite.
struct VectorSprite
{
    ubyte[] pixels;
    uint width;
    uint height;
    bool isBgra;
}

struct VectorSpriteKey
{
    size_t glyphPtr;
    uint pxW;
    uint pxH;
    uint fgRgba;
    uint mutedRgba;
    uint accentRgba;
    uint dangerRgba;
    bool isBgra;
}

struct VectorSpriteCache
{
    LruCache!(VectorSpriteKey, VectorSprite) lru = LruCache!(VectorSpriteKey, VectorSprite)(512, 16 * 1024 * 1024);

    VectorSprite* get(VectorSpriteKey key) @safe nothrow
    {
        return lru.get(key);
    }

    VectorSprite* put(VectorSpriteKey key, ubyte[] pixels, uint w, uint h, bool isBgra) @safe nothrow
    {
        return lru.put(key, VectorSprite(pixels, w, h, isBgra), pixels.length);
    }

    void clear() @safe nothrow
    {
        lru.clear();
    }
}

/// Cached line wrapping + advance-width measurement result.
struct TextWrapKey
{
    ulong textHash;
    uint textLen;
    uint fontSizeQ;
    bool bold;
    ulong familyHash;
    uint maxWidthQ;
}

struct TextWrapEntry
{
    string[] lines;
    float width = 0;
    float minW = 0;
    float maxW = float.infinity;
}

struct TextWrapIntervalKey
{
    ulong textHash;
    uint textLen;
    uint fontSizeQ;
    bool bold;
    ulong familyHash;
}

struct TextWrapCache
{
    LruCache!(TextWrapKey, TextWrapEntry) lru = LruCache!(TextWrapKey, TextWrapEntry)(2048, 4 * 1024 * 1024);
    /// Secondary interval cache: hits across continuous horizontal resize drags without re-wrapping.
    LruCache!(TextWrapIntervalKey, TextWrapEntry) intervalLru = LruCache!(TextWrapIntervalKey, TextWrapEntry)(1024, 2 * 1024 * 1024);

    static TextWrapKey makeKey(const(char)[] text, float fontSize, bool bold,
        const(char)[] fontFamily, float maxWidth) @safe @nogc pure nothrow
    {
        return TextWrapKey(
            fastStrHash64(text),
            cast(uint) text.length,
            cast(uint)(fontSize * 64.0f + 0.5f),
            bold,
            fontFamily.length ? fastStrHash64(fontFamily) : 0,
            maxWidth > 0 ? cast(uint)(maxWidth * 16.0f + 0.5f) : 0,
        );
    }

    static TextWrapIntervalKey makeIntervalKey(const(char)[] text, float fontSize, bool bold,
        const(char)[] fontFamily) @safe @nogc pure nothrow
    {
        return TextWrapIntervalKey(
            fastStrHash64(text),
            cast(uint) text.length,
            cast(uint)(fontSize * 64.0f + 0.5f),
            bold,
            fontFamily.length ? fastStrHash64(fontFamily) : 0,
        );
    }

    TextWrapEntry* get(TextWrapKey key) @safe nothrow
    {
        return lru.get(key);
    }

    TextWrapEntry* getForWidth(TextWrapIntervalKey ikey, float availW) @safe nothrow
    {
        if (auto entry = intervalLru.get(ikey))
        {
            if (availW >= entry.minW && availW < entry.maxW)
                return entry;
        }
        return null;
    }

    TextWrapEntry* put(TextWrapKey key, string[] lines, float width,
        float minW = 0, float maxW = 0) @safe nothrow
    {
        size_t estBytes = 64 + lines.length * 32;
        foreach (l; lines)
            estBytes += l.length;
        return lru.put(key, TextWrapEntry(lines, width, minW, maxW), estBytes);
    }

    TextWrapEntry* putInterval(TextWrapIntervalKey ikey, string[] lines, float width,
        float minW, float maxW) @safe nothrow
    {
        size_t estBytes = 64 + lines.length * 32;
        foreach (l; lines)
            estBytes += l.length;
        return intervalLru.put(ikey, TextWrapEntry(lines, width, minW, maxW), estBytes);
    }

    void clear() @safe nothrow
    {
        lru.clear();
        intervalLru.clear();
    }
}

/// Thread-local shared caches so any CPU/software backend automatically benefits with zero locks.
ref ResampledImageCache tlsResampledImageCache() @safe nothrow
{
    static ResampledImageCache cache;
    return cache;
}

ref VectorSpriteCache tlsVectorSpriteCache() @safe nothrow
{
    static VectorSpriteCache cache;
    return cache;
}

ref TextWrapCache tlsTextWrapCache() @safe nothrow
{
    static TextWrapCache cache;
    return cache;
}

unittest
{
    LruCache!(int, int) c = LruCache!(int, int)(3, 100);
    c.put(1, 10, 40);
    c.put(2, 20, 40);
    assert(c.length == 2 && c.bytesUsed == 80);
    assert(*c.get(1) == 10); // 1 is now MRU, 2 is LRU
    c.put(3, 30, 40); // exceeds maxBytes 100 -> evicts 2
    assert(c.get(2) is null);
    assert(*c.get(1) == 10 && *c.get(3) == 30);

    ubyte[64] a = 1;
    ubyte[64] b = 1;
    assert(fastBytesHash64(a[]) == fastBytesHash64(b[]));
    b[31] = 2;
    assert(fastBytesHash64(a[]) != fastBytesHash64(b[]));

    auto k = ResampledImageCache.makeKey(a[], 4, 4, 8, 8, 0, 2);
    tlsResampledImageCache().put(k, new ubyte[8 * 8 * 4], 8, 8, true, false);
    assert(tlsResampledImageCache().get(k) !is null);
}
