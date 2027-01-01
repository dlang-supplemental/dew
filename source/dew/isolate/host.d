/// Thin Win32 window host. It owns the HWND, blits the last renderer frame,
/// and handles caption drag, minimize, maximize, and close without the renderer.
module dew.isolate.host;

import dew.isolate.frame;
import dew.isolate.launch;

version (Windows):

import core.sys.windows.windows;
import core.thread;
import core.time;
import std.process : Pid, spawnProcess, tryWait;
import std.utf : toUTF16z;

private IsolateSharedFrame gHostFrame;
private HWND gHostHwnd;
private bool gDragging;
private POINT gDragStart;
private RECT gDragRect;

int runIsolateHost(IsolateLaunch launch, string[] originalArgs)
{
    if (!gHostFrame.create(launch.ipcName, launch.width, launch.height))
        return 2;

    auto rendererArgs = originalArgs.dup;
    rendererArgs ~= "--dew-role=renderer";
    rendererArgs ~= "--dew-ipc=" ~ launch.ipcName;
    Pid child = spawnProcess(rendererArgs);

    auto hInst = GetModuleHandleW(null);
    auto cls = "DewIsolateHostWindow"w.ptr;
    WNDCLASSW wc;
    wc.lpfnWndProc = &hostWndProc;
    wc.hInstance = hInst;
    wc.hCursor = LoadCursorW(null, IDC_ARROW);
    wc.lpszClassName = cls;
    wc.hbrBackground = cast(HBRUSH) GetStockObject(BLACK_BRUSH);
    RegisterClassW(&wc);

    gHostHwnd = CreateWindowExW(WS_EX_APPWINDOW, cls, launch.title.toUTF16z,
        WS_POPUP | WS_VISIBLE | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_SYSMENU,
        CW_USEDEFAULT, CW_USEDEFAULT, cast(int) launch.width, cast(int) launch.height,
        null, null, hInst, null);
    if (gHostHwnd is null)
        return 3;

    MSG msg;
    while (GetMessageW(&msg, null, 0, 0) > 0)
    {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
        auto waited = tryWait(child);
        if (waited.terminated && gHostFrame.header !is null)
            gHostFrame.header.rendererAlive = 0;
    }
    gHostFrame.close();
    try
    {
        auto waited = tryWait(child);
        if (!waited.terminated)
        {
            import std.process : kill;
            kill(child);
        }
    }
    catch (Exception)
    {
    }
    return cast(int) msg.wParam;
}

private extern (Windows) LRESULT hostWndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) nothrow
{
    try
        return hostWndProcImpl(hwnd, msg, wp, lp);
    catch (Exception)
        return DefWindowProcW(hwnd, msg, wp, lp);
}

private LRESULT hostWndProcImpl(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp)
{
    switch (msg)
    {
    case WM_TIMER:
    case WM_PAINT:
        blitLastFrame(hwnd);
        if (msg == WM_PAINT)
        {
            PAINTSTRUCT ps;
            BeginPaint(hwnd, &ps);
            EndPaint(hwnd, &ps);
        }
        return 0;
    case WM_NCHITTEST:
        return hitTest(hwnd, lp);
    case WM_LBUTTONDOWN:
    case WM_LBUTTONUP:
    case WM_MOUSEMOVE:
    case WM_MOUSEWHEEL:
    case WM_KEYDOWN:
    case WM_KEYUP:
        forwardInput(msg, wp, lp);
        return 0;
    case WM_CLOSE:
        gHostFrame.pushInput(IsolateInput(IsolateInputKind.close));
        DestroyWindow(hwnd);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    case WM_CREATE:
        SetTimer(hwnd, 1, 16, null);
        return 0;
    default:
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
}

private LRESULT hitTest(HWND hwnd, LPARAM lp)
{
    POINT pt = POINT(cast(short) (lp & 0xFFFF), cast(short) ((lp >> 16) & 0xFFFF));
    ScreenToClient(hwnd, &pt);
    if (gHostFrame.header is null)
        return HTCAPTION;
    auto c = gHostFrame.header.chrome;
    if (contains(c.closeX, c.closeY, c.closeW, c.closeH, pt))
        return HTCLOSE;
    if (contains(c.maxX, c.maxY, c.maxW, c.maxH, pt))
        return HTMAXBUTTON;
    if (contains(c.minX, c.minY, c.minW, c.minH, pt))
        return HTMINBUTTON;
    if (c.captionW > 1 && contains(c.captionX, c.captionY, c.captionW, c.captionH, pt))
        return HTCAPTION;
    if (pt.y >= 0 && pt.y < 36)
        return HTCAPTION;
    return HTCLIENT;
}

private bool contains(float x, float y, float w, float h, POINT pt) @nogc nothrow
{
    return w > 0 && h > 0 && pt.x >= x && pt.y >= y && pt.x < x + w && pt.y < y + h;
}

private void forwardInput(UINT msg, WPARAM wp, LPARAM lp)
{
    IsolateInput ev;
    ev.x = cast(short) (lp & 0xFFFF);
    ev.y = cast(short) ((lp >> 16) & 0xFFFF);
    ev.buttons = cast(uint) wp;
    switch (msg)
    {
    case WM_MOUSEMOVE: ev.kind = IsolateInputKind.mouseMove; break;
    case WM_LBUTTONDOWN: ev.kind = IsolateInputKind.mouseDown; break;
    case WM_LBUTTONUP: ev.kind = IsolateInputKind.mouseUp; break;
    case WM_MOUSEWHEEL:
        ev.kind = IsolateInputKind.mouseWheel;
        ev.wheel = cast(short) ((wp >> 16) & 0xFFFF);
        break;
    case WM_KEYDOWN: ev.kind = IsolateInputKind.keyDown; ev.key = cast(uint) wp; break;
    case WM_KEYUP: ev.kind = IsolateInputKind.keyUp; ev.key = cast(uint) wp; break;
    default: return;
    }
    if (msg == WM_LBUTTONDOWN && gHostFrame.header !is null)
    {
        auto c = gHostFrame.header.chrome;
        POINT pt = POINT(ev.x, ev.y);
        if (contains(c.closeX, c.closeY, c.closeW, c.closeH, pt))
        {
            PostMessageW(gHostHwnd, WM_CLOSE, 0, 0);
            return;
        }
        if (contains(c.minX, c.minY, c.minW, c.minH, pt))
        {
            ShowWindow(gHostHwnd, SW_MINIMIZE);
            return;
        }
        if (contains(c.maxX, c.maxY, c.maxW, c.maxH, pt))
        {
            ShowWindow(gHostHwnd, IsZoomed(gHostHwnd) ? SW_RESTORE : SW_MAXIMIZE);
            return;
        }
    }
    gHostFrame.pushInput(ev);
}

private void blitLastFrame(HWND hwnd)
{
    ubyte[] rgba;
    uint w, h;
    if (!gHostFrame.copyLatest(rgba, w, h) || w == 0 || h == 0)
        return;
    auto dc = GetDC(hwnd);
    if (dc is null)
        return;
    scope (exit)
        ReleaseDC(hwnd, dc);

    BITMAPINFO bmi;
    bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
    bmi.bmiHeader.biWidth = cast(LONG) w;
    bmi.bmiHeader.biHeight = -cast(LONG) h;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    // Frame bytes are RGBA. StretchDIBits wants BGRA.
    auto bgra = rgba.dup;
    for (size_t i = 0; i + 3 < bgra.length; i += 4)
    {
        const r = bgra[i];
        bgra[i] = bgra[i + 2];
        bgra[i + 2] = r;
    }
    StretchDIBits(dc, 0, 0, cast(int) w, cast(int) h, 0, 0, cast(int) w, cast(int) h,
        bgra.ptr, &bmi, DIB_RGB_COLORS, SRCCOPY);
}
