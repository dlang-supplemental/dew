/**
 * Dynamic GDI+ smooth-text fallback for Windows GDI render hosts.
 *
 * Windows `win32k` GDI `TextOutW` silently drops all anti-aliasing / ClearType
 * smoothing on certain OpenType variable fonts (notably `Google Sans` /
 * `GoogleSans.ttf`) starting at `pixelHeight >= 28` regardless of `lfQuality`
 * or font weight. GDI+ (`gdiplus.dll` `GdipDrawString`) renders those same
 * variable fonts smoothly with `ClearTypeGridFit` / `AntiAlias` at every size.
 *
 * `gdiplus.dll` is loaded dynamically at runtime so `dew` requires no extra
 * linker flags on any platform.
 */
module dew.backend.win32_text;

/// Physical pixel height threshold where Windows GDI drops smoothing on variable fonts.
enum int Win32GdiVariableFontSmoothCutoffPx = 28;

version (Windows)
{
    import core.sys.windows.windows : DWORD, HDC, HMODULE, LoadLibraryW, GetProcAddress;
    import std.utf : toUTF16z;

    private enum int UnitPixel = 2;
    private enum int FontStyleRegular = 0;
    private enum int FontStyleBold = 1;
    private enum int TextRenderingHintAntiAliasGridFit = 3;
    private enum int TextRenderingHintAntiAlias = 4;
    private enum int TextRenderingHintClearTypeGridFit = 5;
    private enum int StringFormatFlagsMeasureTrailingSpaces = 0x00000800;
    private enum int StringFormatFlagsNoWrap = 0x00001000;
    private enum int StringFormatFlagsNoClip = 0x00004000;
    private enum int CombineModeReplace = 0;
    private enum int PixelFormat32bppPARGB = 0x000E200B;

    private struct GdiplusStartupInput
    {
        uint GdiplusVersion = 1;
        void* DebugEventCallback = null;
        int SuppressBackgroundThread = 0;
        int SuppressExternalCodecs = 0;
    }

    private struct GpRectF
    {
        float X = 0;
        float Y = 0;
        float Width = 0;
        float Height = 0;
    }

    private extern (Windows) nothrow @nogc
    {
        alias FnGdiplusStartup = int function(ulong*, const(GdiplusStartupInput)*, void*);
        alias FnGdipNewPrivateFontCollection = int function(void**);
        alias FnGdipPrivateAddFontFile = int function(void*, const(wchar)*);
        alias FnGdipCreateFromHDC = int function(HDC, void**);
        alias FnGdipDeleteGraphics = int function(void*);
        alias FnGdipSetTextRenderingHint = int function(void*, int);
        alias FnGdipSetClipRectI = int function(void*, int, int, int, int, int);
        alias FnGdipCreateFontFamilyFromName = int function(const(wchar)*, void*, void**);
        alias FnGdipDeleteFontFamily = int function(void*);
        alias FnGdipCreateFont = int function(void*, float, int, int, void**);
        alias FnGdipDeleteFont = int function(void*);
        alias FnGdipGetCellAscent = int function(void*, int, ushort*);
        alias FnGdipGetEmHeight = int function(void*, int, ushort*);
        alias FnGdipCreateSolidFill = int function(uint, void**);
        alias FnGdipDeleteBrush = int function(void*);
        alias FnGdipStringFormatGetGenericTypographic = int function(void**);
        alias FnGdipCloneStringFormat = int function(void*, void**);
        alias FnGdipGetStringFormatFlags = int function(void*, int*);
        alias FnGdipSetStringFormatFlags = int function(void*, int);
        alias FnGdipDrawString = int function(void*, const(wchar)*, int, void*, const(GpRectF)*, void*, void*);
        alias FnGdipCreateBitmapFromScan0 = int function(int, int, int, int, ubyte*, void**);
        alias FnGdipGetImageGraphicsContext = int function(void*, void**);
        alias FnGdipDisposeImage = int function(void*);
    }

    private struct GdipApi
    {
        bool attempted;
        bool ready;
        HMODULE mod;
        ulong token;
        void* privateFonts;
        bool hasPrivateFonts;
        void* stringFormat;

        FnGdiplusStartup startup;
        FnGdipNewPrivateFontCollection newPrivateFontCollection;
        FnGdipPrivateAddFontFile privateAddFontFile;
        FnGdipCreateFromHDC createFromHDC;
        FnGdipDeleteGraphics deleteGraphics;
        FnGdipSetTextRenderingHint setTextRenderingHint;
        FnGdipSetClipRectI setClipRectI;
        FnGdipCreateFontFamilyFromName createFontFamilyFromName;
        FnGdipDeleteFontFamily deleteFontFamily;
        FnGdipCreateFont createFont;
        FnGdipDeleteFont deleteFont;
        FnGdipGetCellAscent getCellAscent;
        FnGdipGetEmHeight getEmHeight;
        FnGdipCreateSolidFill createSolidFill;
        FnGdipDeleteBrush deleteBrush;
        FnGdipStringFormatGetGenericTypographic getGenericTypographic;
        FnGdipCloneStringFormat cloneStringFormat;
        FnGdipGetStringFormatFlags getStringFormatFlags;
        FnGdipSetStringFormatFlags setStringFormatFlags;
        FnGdipDrawString drawString;
        FnGdipCreateBitmapFromScan0 createBitmapFromScan0;
        FnGdipGetImageGraphicsContext getImageGraphicsContext;
        FnGdipDisposeImage disposeImage;
    }

    private struct FontCacheKey
    {
        string family;
        int pixelHeight;
        bool bold;
    }

    private struct CachedFont
    {
        void* fontFamily;
        void* font;
        float ascentPx;
        bool valid;
    }

    private __gshared GdipApi gGdip;
    private __gshared CachedFont[FontCacheKey] gFontCache;
    private __gshared bool[string] gRegisteredFiles;

    private bool ensureGdip() @trusted nothrow
    {
        if (gGdip.attempted)
            return gGdip.ready;
        gGdip.attempted = true;

        gGdip.mod = LoadLibraryW("gdiplus.dll"w.ptr);
        if (gGdip.mod is null)
            return false;

        T loadSym(T)(const(char)* name) nothrow
        {
            return cast(T) GetProcAddress(gGdip.mod, name);
        }

        gGdip.startup = loadSym!FnGdiplusStartup("GdiplusStartup");
        gGdip.newPrivateFontCollection = loadSym!FnGdipNewPrivateFontCollection("GdipNewPrivateFontCollection");
        gGdip.privateAddFontFile = loadSym!FnGdipPrivateAddFontFile("GdipPrivateAddFontFile");
        gGdip.createFromHDC = loadSym!FnGdipCreateFromHDC("GdipCreateFromHDC");
        gGdip.deleteGraphics = loadSym!FnGdipDeleteGraphics("GdipDeleteGraphics");
        gGdip.setTextRenderingHint = loadSym!FnGdipSetTextRenderingHint("GdipSetTextRenderingHint");
        gGdip.setClipRectI = loadSym!FnGdipSetClipRectI("GdipSetClipRectI");
        gGdip.createFontFamilyFromName = loadSym!FnGdipCreateFontFamilyFromName("GdipCreateFontFamilyFromName");
        gGdip.deleteFontFamily = loadSym!FnGdipDeleteFontFamily("GdipDeleteFontFamily");
        gGdip.createFont = loadSym!FnGdipCreateFont("GdipCreateFont");
        gGdip.deleteFont = loadSym!FnGdipDeleteFont("GdipDeleteFont");
        gGdip.getCellAscent = loadSym!FnGdipGetCellAscent("GdipGetCellAscent");
        gGdip.getEmHeight = loadSym!FnGdipGetEmHeight("GdipGetEmHeight");
        gGdip.createSolidFill = loadSym!FnGdipCreateSolidFill("GdipCreateSolidFill");
        gGdip.deleteBrush = loadSym!FnGdipDeleteBrush("GdipDeleteBrush");
        gGdip.getGenericTypographic = loadSym!FnGdipStringFormatGetGenericTypographic("GdipStringFormatGetGenericTypographic");
        gGdip.cloneStringFormat = loadSym!FnGdipCloneStringFormat("GdipCloneStringFormat");
        gGdip.getStringFormatFlags = loadSym!FnGdipGetStringFormatFlags("GdipGetStringFormatFlags");
        gGdip.setStringFormatFlags = loadSym!FnGdipSetStringFormatFlags("GdipSetStringFormatFlags");
        gGdip.drawString = loadSym!FnGdipDrawString("GdipDrawString");
        gGdip.createBitmapFromScan0 = loadSym!FnGdipCreateBitmapFromScan0("GdipCreateBitmapFromScan0");
        gGdip.getImageGraphicsContext = loadSym!FnGdipGetImageGraphicsContext("GdipGetImageGraphicsContext");
        gGdip.disposeImage = loadSym!FnGdipDisposeImage("GdipDisposeImage");

        if (gGdip.startup is null || gGdip.createFromHDC is null || gGdip.deleteGraphics is null
            || gGdip.setTextRenderingHint is null || gGdip.createFontFamilyFromName is null
            || gGdip.deleteFontFamily is null || gGdip.createFont is null || gGdip.deleteFont is null
            || gGdip.createSolidFill is null || gGdip.deleteBrush is null
            || gGdip.drawString is null)
            return false;

        GdiplusStartupInput input;
        if (gGdip.startup(&gGdip.token, &input, null) != 0)
            return false;

        if (gGdip.getGenericTypographic !is null)
        {
            void* baseFmt = null;
            if (gGdip.getGenericTypographic(&baseFmt) == 0 && baseFmt !is null)
            {
                if (gGdip.cloneStringFormat !is null && gGdip.getStringFormatFlags !is null
                    && gGdip.setStringFormatFlags !is null)
                {
                    void* cloned = null;
                    if (gGdip.cloneStringFormat(baseFmt, &cloned) == 0 && cloned !is null)
                    {
                        int flags = 0;
                        gGdip.getStringFormatFlags(cloned, &flags);
                        flags |= StringFormatFlagsNoWrap | StringFormatFlagsMeasureTrailingSpaces | StringFormatFlagsNoClip;
                        gGdip.setStringFormatFlags(cloned, flags);
                        gGdip.stringFormat = cloned;
                    }
                    else
                    {
                        gGdip.stringFormat = baseFmt;
                    }
                }
                else
                {
                    gGdip.stringFormat = baseFmt;
                }
            }
        }

        gGdip.ready = true;
        return true;
    }

    /**
     * Register a bundled TTF/OTF file in GDI+'s private font collection so
     * `drawWin32SmoothText` can resolve it by family name without requiring a
     * system install. Safe to call repeatedly for the same path.
     */
    bool registerWin32SmoothFontFile(const(char)[] path) @trusted nothrow
    {
        if (!path.length || !ensureGdip())
            return false;
        if (gGdip.newPrivateFontCollection is null || gGdip.privateAddFontFile is null)
            return false;
        try
        {
            const key = path.idup;
            if (key in gRegisteredFiles)
                return true;
            if (gGdip.privateFonts is null)
            {
                void* col = null;
                if (gGdip.newPrivateFontCollection(&col) != 0 || col is null)
                    return false;
                gGdip.privateFonts = col;
            }
            const wz = toUTF16z(path);
            if (gGdip.privateAddFontFile(gGdip.privateFonts, wz) != 0)
                return false;
            gGdip.hasPrivateFonts = true;
            gRegisteredFiles[key] = true;
            // Dispose cached GDI+ handles before clearing so registrations don't leak.
            foreach (ref cf; gFontCache)
            {
                if (cf.font !is null && gGdip.deleteFont !is null)
                    gGdip.deleteFont(cf.font);
                if (cf.fontFamily !is null && gGdip.deleteFontFamily !is null)
                    gGdip.deleteFontFamily(cf.fontFamily);
            }
            gFontCache = null;
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    private CachedFont getOrCreateCachedFont(const(char)[] family, int pixelHeight, bool bold) @trusted nothrow
    {
        CachedFont empty;
        if (pixelHeight <= 0 || !ensureGdip())
            return empty;

        try
        {
            const fam = family.length ? family.idup : "Segoe UI";
            const key = FontCacheKey(fam, pixelHeight, bold);
            if (auto found = key in gFontCache)
                return *found;

            const wf = toUTF16z(fam);
            void* fontFamily = null;
            if (gGdip.hasPrivateFonts && gGdip.privateFonts !is null)
            {
                if (gGdip.createFontFamilyFromName(wf, gGdip.privateFonts, &fontFamily) != 0)
                    fontFamily = null;
            }
            if (fontFamily is null)
            {
                if (gGdip.createFontFamilyFromName(wf, null, &fontFamily) != 0)
                    fontFamily = null;
            }
            if (fontFamily is null)
            {
                // Fallback to Segoe UI if requested family is unavailable.
                if (gGdip.createFontFamilyFromName("Segoe UI"w.ptr, null, &fontFamily) != 0)
                    fontFamily = null;
            }
            if (fontFamily is null)
            {
                gFontCache[key] = empty;
                return empty;
            }

            const int style = bold ? FontStyleBold : FontStyleRegular;
            void* font = null;
            if (gGdip.createFont(fontFamily, cast(float) pixelHeight, style, UnitPixel, &font) != 0 || font is null)
            {
                gGdip.deleteFontFamily(fontFamily);
                gFontCache[key] = empty;
                return empty;
            }

            float ascentPx = cast(float) pixelHeight * 0.8f;
            if (gGdip.getCellAscent !is null && gGdip.getEmHeight !is null)
            {
                ushort cellAsc = 0;
                ushort emH = 0;
                if (gGdip.getCellAscent(fontFamily, style, &cellAsc) == 0
                    && gGdip.getEmHeight(fontFamily, style, &emH) == 0
                    && emH > 0)
                {
                    ascentPx = cast(float) pixelHeight * (cast(float) cellAsc / cast(float) emH);
                }
            }

            CachedFont entry = CachedFont(fontFamily, font, ascentPx, true);
            gFontCache[key] = entry;
            return entry;
        }
        catch (Exception)
        {
            return empty;
        }
    }

    /**
     * Draw UTF-16 text via GDI+ with smooth anti-aliasing / ClearTypeGridFit.
     *
     * Color is specified as explicit `(r, g, b)` bytes to avoid `COLORREF` vs `ARGB` swaps.
     * When `topAligned` is `false`, `y` is interpreted as the text baseline (matching GDI `TA_BASELINE`).
     * When `clipW > 0 && clipH > 0`, drawing is clipped to `(clipX, clipY, clipW, clipH)`.
     */
    bool drawWin32SmoothTextW(
        HDC hdc,
        int x,
        int y,
        const(wchar)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        if (hdc is null || !text.length || pixelHeight <= 0 || !ensureGdip())
            return false;

        CachedFont cf = getOrCreateCachedFont(family, pixelHeight, bold);
        if (!cf.valid || cf.font is null)
            return false;

        void* graphics = null;
        if (gGdip.createFromHDC(hdc, &graphics) != 0 || graphics is null)
            return false;
        scope (exit)
            gGdip.deleteGraphics(graphics);

        gGdip.setTextRenderingHint(graphics, clearType ? TextRenderingHintClearTypeGridFit : TextRenderingHintAntiAlias);

        if (clipW > 0 && clipH > 0 && gGdip.setClipRectI !is null)
            gGdip.setClipRectI(graphics, clipX, clipY, clipW, clipH, CombineModeReplace);

        const uint argb = (0xFFu << 24) | (cast(uint) r << 16) | (cast(uint) g << 8) | cast(uint) b;
        void* brush = null;
        if (gGdip.createSolidFill(argb, &brush) != 0 || brush is null)
            return false;
        scope (exit)
            gGdip.deleteBrush(brush);

        const float drawY = topAligned ? cast(float) y : (cast(float) y - cf.ascentPx);
        GpRectF rect = GpRectF(cast(float) x, drawY, 0.0f, 0.0f);
        const int status = gGdip.drawString(
            graphics,
            text.ptr,
            cast(int) text.length,
            cf.font,
            &rect,
            gGdip.stringFormat,
            brush
        );
        return status == 0;
    }

    /// Draw UTF-16 text directly into a premultiplied-alpha BGRA32 buffer (for translucent DWM backdrops).
    bool drawWin32AlphaTextW(
        ubyte* bgraBits,
        int bufW,
        int bufH,
        int strideBytes,
        int x,
        int y,
        const(wchar)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        ubyte a = 255,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        if (bgraBits is null || bufW <= 0 || bufH <= 0 || strideBytes < bufW * 4 || (strideBytes & 3) != 0
            || !text.length || pixelHeight <= 0 || a == 0 || !ensureGdip())
            return false;
        if (gGdip.createBitmapFromScan0 is null || gGdip.getImageGraphicsContext is null
            || gGdip.disposeImage is null)
            return false;

        CachedFont cf = getOrCreateCachedFont(family, pixelHeight, bold);
        if (!cf.valid || cf.font is null)
            return false;

        void* bitmap = null;
        if (gGdip.createBitmapFromScan0(bufW, bufH, strideBytes, PixelFormat32bppPARGB, bgraBits, &bitmap) != 0
            || bitmap is null)
            return false;
        scope (exit)
            gGdip.disposeImage(bitmap);

        void* graphics = null;
        if (gGdip.getImageGraphicsContext(bitmap, &graphics) != 0 || graphics is null)
            return false;
        scope (exit)
            gGdip.deleteGraphics(graphics);

        // Use grayscale AA (never ClearType) so alpha stays accurate over transparent surfaces.
        gGdip.setTextRenderingHint(graphics, TextRenderingHintAntiAlias);
        if (clipW > 0 && clipH > 0 && gGdip.setClipRectI !is null)
            gGdip.setClipRectI(graphics, clipX, clipY, clipW, clipH, CombineModeReplace);

        const uint argb = (cast(uint) a << 24) | (cast(uint) r << 16) | (cast(uint) g << 8) | cast(uint) b;
        void* brush = null;
        if (gGdip.createSolidFill(argb, &brush) != 0 || brush is null)
            return false;
        scope (exit)
            gGdip.deleteBrush(brush);

        const float drawY = topAligned ? cast(float) y : (cast(float) y - cf.ascentPx);
        GpRectF rect = GpRectF(cast(float) x, drawY, 0.0f, 0.0f);
        return gGdip.drawString(
            graphics,
            text.ptr,
            cast(int) text.length,
            cf.font,
            &rect,
            gGdip.stringFormat,
            brush
        ) == 0;
    }

    /// Draw UTF-8 text via GDI+ with smooth anti-aliasing / ClearTypeGridFit.
    bool drawWin32SmoothText(
        HDC hdc,
        int x,
        int y,
        const(char)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        if (!text.length)
            return false;
        try
        {
            import std.utf : toUTF16;
            const wtext = toUTF16(text);
            return drawWin32SmoothTextW(
                hdc, x, y, wtext, pixelHeight, family, bold,
                r, g, b, clearType, topAligned, clipX, clipY, clipW, clipH
            );
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// Draw UTF-8 text using a Win32 `COLORREF` (`0x00BBGGRR`).
    bool drawWin32SmoothTextColorRef(
        HDC hdc,
        int x,
        int y,
        const(char)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        uint colorRef,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        const ubyte r = cast(ubyte) (colorRef & 0xFFu);
        const ubyte g = cast(ubyte) ((colorRef >> 8) & 0xFFu);
        const ubyte b = cast(ubyte) ((colorRef >> 16) & 0xFFu);
        return drawWin32SmoothText(
            hdc, x, y, text, pixelHeight, family, bold,
            r, g, b, clearType, topAligned, clipX, clipY, clipW, clipH
        );
    }

    unittest
    {
        import core.sys.windows.windows : BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS,
            CreateCompatibleDC, CreateDIBSection, DeleteDC, DeleteObject, SelectObject, GdiFlush;
        import std.file : exists;

        // If GoogleSans.ttf is present on this workstation (e.g. via Notorious/Vibrato),
        // register it to verify the variable font that breaks win32k GDI at px>=28.
        string family = "Segoe UI";
        const string[] candidates = [
            r"Z:\code\github.com\Desktop-Tooling\notorious\assets\fonts\GoogleSans.ttf",
            r"Z:\code\github.com\dev-centr\vibrato\app\assets\fonts\GoogleSans.ttf",
        ];
        foreach (p; candidates)
        {
            if (exists(p))
            {
                if (registerWin32SmoothFontFile(p))
                {
                    family = "Google Sans";
                    break;
                }
            }
        }

        foreach (px; [28, 48])
        {
            const int W = 320;
            const int H = 96;
            BITMAPINFO bmi;
            bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
            bmi.bmiHeader.biWidth = W;
            bmi.bmiHeader.biHeight = -H; // top-down
            bmi.bmiHeader.biPlanes = 1;
            bmi.bmiHeader.biBitCount = 32;
            bmi.bmiHeader.biCompression = BI_RGB;

            void* bits = null;
            HDC hdc = CreateCompatibleDC(null);
            assert(hdc !is null);
            scope (exit)
                DeleteDC(hdc);

            auto hbm = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &bits, null, 0);
            assert(hbm !is null && bits !is null);
            scope (exit)
                DeleteObject(hbm);

            auto oldBm = SelectObject(hdc, hbm);
            scope (exit)
                SelectObject(hdc, oldBm);

            auto pixels = (cast(uint*) bits)[0 .. W * H];
            pixels[] = 0xFFFFFFFFu; // opaque white

            assert(drawWin32SmoothText(hdc, 12, 10, "OagS", px, family, false, 0, 0, 0, true, true));
            GdiFlush();

            size_t partial = 0;
            size_t dark = 0;
            foreach (p; pixels)
            {
                const int pr = (p >> 16) & 0xFF;
                const int pg = (p >> 8) & 0xFF;
                const int pb = p & 0xFF;
                if (pr < 255 || pg < 255 || pb < 255)
                {
                    if (pr == 0 && pg == 0 && pb == 0)
                        dark++;
                    else
                        partial++;
                }
            }
            assert(dark > 0, "Expected glyph pixels to be drawn");
            assert(partial > 0, "Expected smooth anti-aliased/ClearType edge pixels at px>=28");
        }
    }
}
else
{
    /// Non-Windows stub.
    bool registerWin32SmoothFontFile(const(char)[] path) @trusted nothrow
    {
        return false;
    }

    /// Non-Windows stub.
    bool drawWin32SmoothTextW(
        void* hdc,
        int x,
        int y,
        const(wchar)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        return false;
    }

    /// Non-Windows stub.
    bool drawWin32AlphaTextW(
        ubyte* bgraBits,
        int bufW,
        int bufH,
        int strideBytes,
        int x,
        int y,
        const(wchar)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        ubyte a = 255,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        return false;
    }

    /// Non-Windows stub.
    bool drawWin32SmoothText(
        void* hdc,
        int x,
        int y,
        const(char)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        ubyte r,
        ubyte g,
        ubyte b,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        return false;
    }

    /// Non-Windows stub.
    bool drawWin32SmoothTextColorRef(
        void* hdc,
        int x,
        int y,
        const(char)[] text,
        int pixelHeight,
        const(char)[] family,
        bool bold,
        uint colorRef,
        bool clearType = true,
        bool topAligned = false,
        int clipX = 0,
        int clipY = 0,
        int clipW = 0,
        int clipH = 0,
    ) @trusted nothrow
    {
        return false;
    }
}
