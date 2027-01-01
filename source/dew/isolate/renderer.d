/// Renderer-side attach, frame publish, and host-input drain.
module dew.isolate.renderer;

import dew.isolate.frame;
import dew.isolate.launch;

version (Windows)
{
    import core.sys.windows.windows;

    private IsolateSharedFrame gRendererFrame;
    private bool gRendererOpen;

    bool attachRendererPublisher() @trusted
    {
        if (!isolateRendererActive())
            return false;
        if (gRendererOpen)
            return true;
        gRendererOpen = gRendererFrame.open(activeIsolateLaunch().ipcName);
        return gRendererOpen;
    }

    bool publishRendererFrame(const(ubyte)[] rgba, uint width, uint height, IsolateChrome chrome = IsolateChrome.init) @trusted
    {
        if (!attachRendererPublisher())
            return false;
        return gRendererFrame.publish(rgba, width, height, chrome);
    }

    bool pollRendererInput(out IsolateInput ev) @trusted
    {
        if (!attachRendererPublisher())
            return false;
        return gRendererFrame.popInput(ev);
    }

    void hideRendererWindow(HWND hwnd) @trusted
    {
        if (hwnd is null || !isolateRendererActive())
            return;
        ShowWindow(hwnd, SW_HIDE);
    }

    void closeRendererPublisher() @trusted
    {
        if (gRendererOpen)
            gRendererFrame.close();
        gRendererOpen = false;
    }
}
else
{
    bool attachRendererPublisher() @safe { return false; }
    bool publishRendererFrame(const(ubyte)[] rgba, uint width, uint height, IsolateChrome chrome = IsolateChrome.init) @safe
    {
        cast(void) rgba;
        cast(void) width;
        cast(void) height;
        cast(void) chrome;
        return false;
    }
    bool pollRendererInput(out IsolateInput ev) @safe
    {
        ev = IsolateInput.init;
        return false;
    }
    void hideRendererWindow(void* hwnd) @safe
    {
        cast(void) hwnd;
    }
    void closeRendererPublisher() @safe {}
}
