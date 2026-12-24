/// Application host: rebuild → layout → paint → present.
module dew.app;

import dew.dsl;
import dew.arena;
import dew.node;
import dew.layout;
import dew.display_list;
import dew.paint_pass;
import dew.event;
import dew.scale;
import dew.render_policy;
import dew.backend.iface;

/// Owns the retained tree and drives a frame.
///
/// `width` / `height` are the **logical** layout viewport. Widget `.px` sizes
/// and pointer coordinates are logical. `contentScale` maps logical → physical
/// for the display list and backend framebuffer. Default scale is 1× (no-op).
struct App
{
    UiBuilder ui;
    NodeId root;
    DisplayList list;
    /// Logical layout viewport (DIPs).
    float width = 800;
    float height = 600;
    /// Whole-UI DPI content scale (GLFW content scale / Win32 DPI÷96). Default 1×.
    ScaleFactor contentScale; // default 1x1
    /// User-controlled zoom multiplier (Ctrl++ / Ctrl+- / Settings). Default 1×.
    float userZoom = 1.0f;
    /// Active monitor physical resolution (0 = unknown → 1080p baseline bounds).
    uint displayWidthPx = 0;
    uint displayHeightPx = 0;
    bool hasDisplayResolution = false;
    ZoomBounds zoomBounds;
    enum float defaultMinZoom = 0.6f;
    enum float defaultMaxZoom = 2.5f;
    enum float zoomStep = 0.1f;

    @property float minZoom() const @safe @nogc pure nothrow
    {
        return zoomBounds.minZoom > 0 ? zoomBounds.minZoom : defaultMinZoom;
    }

    @property float maxZoom() const @safe @nogc pure nothrow
    {
        return zoomBounds.maxZoom > 0 ? zoomBounds.maxZoom : defaultMaxZoom;
    }
    /// Optional live probe; when non-null, `frame()` refreshes `contentScale`.
    ContentScaleSource scaleSource;
    RenderBackend backend;
    string title = "dew";
    string versionLabel = import("VERSION");
    RenderPolicy renderPolicy;
    ColorRgba windowBackground = ColorRgba.rgb(0, 0, 0);
    /// Captures contacts across frames (multi-touch + drag).
    PointerRouter pointers;

    void setRoot(Widget w) @safe @nogc nothrow
    {
        root = w.id;
    }

    /// Attach a `@nogc` frame arena to this app's `UiBuilder` (`NodeStore` + interned text).
    void useArena(Arena* a) @safe @nogc nothrow
    {
        ui.useArena(a);
    }

    /// Combined scale (`contentScale * userZoom`) applied to the display list and logical viewport.
    @property ScaleFactor effectiveScale() const @safe @nogc pure nothrow
    {
        const z = userZoom > 0 ? userZoom : 1.0f;
        return ScaleFactor(contentScale.x * z, contentScale.y * z);
    }

    void setDisplayResolution(uint physW, uint physH) @safe @nogc nothrow
    {
        displayWidthPx = physW;
        displayHeightPx = physH;
        hasDisplayResolution = physW > 0 && physH > 0;
        recomputeZoomBounds();
        setUserZoom(userZoom);
    }

    private void recomputeZoomBounds() @safe @nogc nothrow
    {
        if (hasDisplayResolution)
            zoomBounds = computeZoomBoundsForDisplay(displayWidthPx, displayHeightPx, contentScale.average);
        else
            zoomBounds = ZoomBounds.init;
    }

    void setUserZoom(float z) @safe @nogc nothrow
    {
        const lo = minZoom;
        const hi = maxZoom;
        if (z < lo)
            z = lo;
        if (z > hi)
            z = hi;
        userZoom = z;
    }

    void zoomIn() @safe @nogc nothrow
    {
        setUserZoom(userZoom + zoomStep);
    }

    void zoomOut() @safe @nogc nothrow
    {
        setUserZoom(userZoom - zoomStep);
    }

    void resetZoom() @safe @nogc nothrow
    {
        userZoom = 1.0f;
    }

    void setNavHandler(NavHandler h) @safe @nogc nothrow
    {
        pointers.onNavigate = h;
    }

    /// Set content scale explicitly (also clears `scaleSource` unless keepSource).
    void setContentScale(ScaleFactor scale, bool keepSource = false) @safe @nogc nothrow
    {
        contentScale = scale;
        if (!keepSource)
            scaleSource = null;
        recomputeZoomBounds();
    }

    /// Logical viewport size.
    @property float logicalWidth() const @safe @nogc pure nothrow
    {
        return width;
    }

    @property float logicalHeight() const @safe @nogc pure nothrow
    {
        return height;
    }

    /// Physical framebuffer size derived from logical viewport × effective scale.
    @property float physicalWidth() const @safe @nogc pure nothrow
    {
        return effectiveScale.logicalToPhysicalX(width);
    }

    @property float physicalHeight() const @safe @nogc pure nothrow
    {
        return effectiveScale.logicalToPhysicalY(height);
    }

    /**
     * Sync from a window host: framebuffer size + content scale.
     *
     * Sets logical `width`/`height` to `framebuffer / effectiveScale` and resizes
     * the backend to the physical framebuffer.
     */
    void syncFromFramebuffer(float framebufferW, float framebufferH, ScaleFactor scale) @safe
    {
        if (scale.x <= 0)
            scale.x = 1;
        if (scale.y <= 0)
            scale.y = 1;
        contentScale = scale;
        recomputeZoomBounds();
        const eff = effectiveScale;
        width = eff.physicalToLogicalX(framebufferW);
        height = eff.physicalToLogicalY(framebufferH);
        if (backend !is null)
            backend.resize(cast(uint) framebufferW, cast(uint) framebufferH);
    }

    void frame() @safe
    {
        if (scaleSource !is null)
            contentScale = scaleSource.contentScale();
        layoutTree(ui.store, root, width, height);
        list.clear();
        list.renderPolicy = renderPolicy;
        list.clearColor = windowBackground;
        list.hasClearColor = true;
        paintTree(ui.store, root, list);
        list.applyContentScale(effectiveScale);
        if (backend !is null)
            backend.present(list, cast(uint) physicalWidth, cast(uint) physicalHeight);
    }

    bool pointer(PointerEvent ev) @safe
    {
        // Pointer samples are logical (same space as layout / GLFW cursor pos).
        return pointers.dispatch(ui.store, root, ev);
    }

    bool key(KeyEvent ev) @safe
    {
        return pointers.dispatchKey(ui.store, root, ev);
    }

    bool textInput(TextInputEvent ev) @safe
    {
        return pointers.dispatchTextInput(ui.store, root, ev);
    }

    bool wheel(WheelEvent ev) @safe
    {
        return pointers.dispatchWheel(ui.store, root, ev);
    }

    void restoreFocus() @safe nothrow
    {
        pointers.restoreFocus(ui.store, root);
    }

    @property NodeId focused() const @safe @nogc pure nothrow
    {
        return pointers.focused;
    }

    @property bool focusVisible() const @safe @nogc pure nothrow
    {
        return pointers.focusVisible;
    }

    void focus(NodeId id, bool keyboard = false) @safe nothrow
    {
        pointers.setFocus(ui.store, id, keyboard);
    }

    /// Resize the **logical** viewport; backend gets physical pixels.
    void resize(float w, float h) @safe
    {
        width = w;
        height = h;
        if (backend !is null)
            backend.resize(cast(uint) physicalWidth, cast(uint) physicalHeight);
    }
}

unittest
{
    // 100% vs 150% content scale: logical widget width 100 → physical 100 vs 150.
    import dew.units : Length;

    App app;
    beginUi(app.ui);
    scope (exit)
        endUi();

    Node box;
    box.kind = NodeKind.Button;
    box.text = "X";
    box.fontSize = 14;
    box.width = Length.px(100);
    box.height = Length.px(40);
    auto id = app.ui.store.alloc(box);
    app.setRoot(Widget(id));
    app.resize(200, 100);

    float buttonPhysicalW(ScaleFactor s)
    {
        app.setContentScale(s);
        app.frame();
        foreach (ref cmd; app.list.cmds)
        {
            if (cmd.op == DrawOp.FillRoundedRect)
                return cmd.w;
        }
        return float.nan;
    }

    const w100 = buttonPhysicalW(ScaleFactor.uniform(1.0f));
    const w150 = buttonPhysicalW(ScaleFactor.uniform(1.5f));
    assert(w100 > 99 && w100 < 101);
    assert(w150 > 149 && w150 < 151);
    // Layout geometry stays logical (node bounds not mutated by paint scale).
    assert(app.ui.store[id].w > 99 && app.ui.store[id].w < 101);

    app.syncFromFramebuffer(1200, 900, ScaleFactor.uniform(1.5f));
    assert(app.width > 799 && app.width < 801);
    assert(app.height > 599 && app.height < 601);
    assert(app.physicalWidth > 1199 && app.physicalWidth < 1201);

    // Resolution-aware zoom bounds extend for 4K / 8K and clamp userZoom.
    app.setContentScale(ScaleFactor.uniform(1.0f));
    app.setDisplayResolution(1920, 1080);
    assert(app.minZoom == 0.6f && app.maxZoom == 2.5f);
    app.setUserZoom(4.0f);
    assert(app.userZoom == 2.5f);
    app.setDisplayResolution(3840, 2160);
    assert(app.maxZoom > 4.0f);
    app.setUserZoom(4.0f);
    assert(app.userZoom == 4.0f);
    app.setDisplayResolution(1280, 720);
    assert(app.maxZoom < 2.5f);
    assert(app.userZoom == app.maxZoom);
}
