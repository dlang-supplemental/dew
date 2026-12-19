/**
 * Pure D typed DSL — canonical UI construction API.
 *
 * Markup CTFE and foreign adapters lower into these builders.
 */
module dew.dsl;

import dew.node;
import dew.units;
import dew.input;
import dew.arena;
import dew.display_list : ColorRgba;
import dew.icon : IconGlyph;
import dew.resample : ImageFit;
import dew.style : ResolvedStyle;

/// Builder wrapping a `NodeId` with method chaining.
struct Widget
{
    NodeId id;
    NodeStore* store;

    private ref Node n() @safe @nogc nothrow
    {
        return (*store)[id];
    }

    Widget spacing(float v) @safe @nogc
    {
        n.spacing = v;
        return this;
    }

    Widget padding(float v) @safe @nogc
    {
        n.padding = v;
        return this;
    }

    Widget paddingXY(float px, float py) @safe @nogc
    {
        n.paddingX = px;
        n.paddingY = py;
        return this;
    }

    Widget paddingX(float px) @safe @nogc
    {
        n.paddingX = px;
        return this;
    }

    Widget paddingY(float py) @safe @nogc
    {
        n.paddingY = py;
        return this;
    }

    Widget width(Length l) @safe @nogc
    {
        n.width = l;
        return this;
    }

    Widget width(float px) @safe @nogc
    {
        n.width = Length.px(px);
        return this;
    }

    Widget height(Length l) @safe @nogc
    {
        n.height = l;
        return this;
    }

    Widget height(float px) @safe @nogc
    {
        n.height = Length.px(px);
        return this;
    }

    Widget minWidth(Length l) @safe @nogc
    {
        n.minWidth = l;
        return this;
    }

    Widget minWidth(float px) @safe @nogc
    {
        n.minWidth = Length.px(px);
        return this;
    }

    Widget minHeight(Length l) @safe @nogc
    {
        n.minHeight = l;
        return this;
    }

    Widget minHeight(float px) @safe @nogc
    {
        n.minHeight = Length.px(px);
        return this;
    }

    Widget flexGrow(float g) @safe @nogc
    {
        n.flexGrow = g;
        return this;
    }

    Widget alignItems(AlignItems a) @safe @nogc
    {
        n.alignItems = a;
        return this;
    }

    Widget justifyContent(JustifyContent j) @safe @nogc
    {
        n.justifyContent = j;
        return this;
    }

    Widget flexWrap(FlexWrap w) @safe @nogc
    {
        n.flexWrap = w;
        return this;
    }

    Widget overflow(Overflow o) @safe @nogc nothrow
    {
        n.overflow = o;
        n.clipContent = (o == Overflow.clip);
        return this;
    }

    Widget customCursor(const(char)[] name) @safe @nogc nothrow
    {
        n.customCursor = name;
        return this;
    }

    /// Apply a resolved responsive stylesheet block to this widget.
    Widget applyStyle(const ref ResolvedStyle s) @safe @nogc nothrow
    {
        if (s.hasWidth) n.width = s.width;
        if (s.hasHeight) n.height = s.height;
        if (s.hasMinWidth) n.minWidth = s.minWidth;
        if (s.hasMinHeight) n.minHeight = s.minHeight;
        if (s.hasPadding) n.padding = s.padding;
        if (s.hasPaddingX) n.paddingX = s.paddingX;
        if (s.hasPaddingY) n.paddingY = s.paddingY;
        if (s.hasSpacing) n.spacing = s.spacing;
        if (s.hasFlexGrow) n.flexGrow = s.flexGrow;
        if (s.hasAlignItems) n.alignItems = s.alignItems;
        if (s.hasJustifyContent) n.justifyContent = s.justifyContent;
        if (s.hasFlexWrap) n.flexWrap = s.flexWrap;
        if (s.hasOverflow)
        {
            n.overflow = s.overflow;
            n.clipContent = (s.overflow == Overflow.clip);
        }
        if (s.hasFontSize) n.fontSize = s.fontSize;
        if (s.hasBold) n.bold = s.bold;
        if (s.hasWrap) n.wrap = s.wrap;
        if (s.hasBackground)
        {
            n.bgColor = s.background;
            n.fillBackground = true;
        }
        if (s.hasColor)
        {
            n.fgColor = s.color;
            n.fgColorSet = true;
        }
        if (s.hasCursor)
        {
            n.cursor = s.cursor;
            n.cursorSet = true;
        }
        if (s.hasCustomCursor)
            n.customCursor = s.customCursor;
        return this;
    }

    Widget fontSize(float s) @safe @nogc
    {
        n.fontSize = s;
        return this;
    }

    Widget bold(bool b = true) @safe @nogc
    {
        n.bold = b;
        return this;
    }

    Widget fontFamily(const(char)[] family) @safe @nogc
    {
        n.fontFamily = family;
        return this;
    }

    Widget wrap(bool enable = true) @safe @nogc
    {
        n.wrap = enable;
        return this;
    }

    Widget scale(float s) @safe @nogc
    {
        n.transform.scaleX = s;
        n.transform.scaleY = s;
        return this;
    }

    Widget scale(float sx, float sy) @safe @nogc
    {
        n.transform.scaleX = sx;
        n.transform.scaleY = sy;
        return this;
    }

    Widget translate(float tx, float ty) @safe @nogc
    {
        n.transform.translateX = tx;
        n.transform.translateY = ty;
        return this;
    }

    Widget transform(Transform2D t) @safe @nogc
    {
        n.transform = t;
        return this;
    }

    Widget hitTestRole(HitTestRole role) @safe @nogc
    {
        n.hitRole = role;
        return this;
    }

    Widget windowDragRegion(bool enable = true) @safe @nogc
    {
        n.hitRole = enable ? HitTestRole.caption : HitTestRole.client;
        return this;
    }

    Widget anchorId(const(char)[] id) @safe @nogc
    {
        n.anchorId = id;
        return this;
    }

    Widget iconSize(float s) @safe @nogc
    {
        n.iconSize = s;
        return this;
    }

    Widget onClick(ClickHandler h) @safe @nogc
    {
        n.onClick = h;
        return this;
    }

    Widget onContextMenu(ContextMenuHandler h) @safe @nogc
    {
        n.onContextMenu = h;
        return this;
    }

    Widget onPointer(PointerHandler h) @safe @nogc
    {
        n.onPointer = h;
        return this;
    }

    Widget onKey(KeyHandler h) @safe @nogc
    {
        n.onKey = h;
        return this;
    }

    Widget onTextInput(TextInputHandler h) @safe @nogc
    {
        n.onTextInput = h;
        return this;
    }

    Widget onWheel(WheelHandler h) @safe @nogc
    {
        n.onWheel = h;
        return this;
    }

    Widget cursor(CursorShape c) @safe @nogc nothrow
    {
        n.cursor = c;
        n.cursorSet = true;
        return this;
    }

    Widget focusKey(const(char)[] key) @safe @nogc
    {
        n.focusKey = key;
        return this;
    }

    Widget imageAlpha(float a) @safe @nogc
    {
        n.imageAlpha = a;
        return this;
    }

    /// Attach a raster RGBA8 background image composited behind a container (e.g. card backdrop).
    Widget backgroundImage(const(ubyte)[] rgba, uint srcW, uint srcH, float alpha = 0.20f,
        ImageFit fit = ImageFit.stretch, float alignX = 0.5f, float alignY = 0.5f,
        float tileScale = 1.0f) @safe
    {
        n.meshPixels = rgba;
        n.meshSrcW = srcW;
        n.meshSrcH = srcH;
        n.imageAlpha = alpha;
        n.imageFit = fit;
        n.imageAlignX = alignX;
        n.imageAlignY = alignY;
        n.imageTileScale = tileScale;
        return this;
    }

    /// Enable browser-style middle-click pan/autoscroll on a ScrollView.
    Widget middleClickScroll(bool enable = true) @safe @nogc nothrow
    {
        n.middleClickScroll = enable;
        return this;
    }

    /// Override foreground text color on `Text` / `TextField` nodes (e.g. sticky note contrast ink).
    Widget color(ColorRgba c) @safe @nogc
    {
        n.fgColor = c;
        n.fgColorSet = true;
        return this;
    }

    Widget caret(int byteOff, int selStart = -1, int selEnd = -1) @safe @nogc
    {
        n.caretByte = byteOff;
        n.selStartByte = selStart;
        n.selEndByte = selEnd;
        return this;
    }

    Widget textScroll(float sx, float sy) @safe @nogc
    {
        n.textScrollX = sx;
        n.textScrollY = sy;
        return this;
    }

    Widget touchCaps(uint caps) @safe @nogc
    {
        n.touchCaps = caps;
        return this;
    }

    /// Enable tap + enlarged touch target (common for buttons).
    Widget touchFriendly(bool enable = true) @safe @nogc
    {
        if (enable)
            n.touchCaps |= TouchCapability.Tap | TouchCapability.TouchTarget;
        else
            n.touchCaps = TouchCapability.None;
        return this;
    }

    /// Enable drag tracking (Move past slop marks the capture as dragging).
    Widget draggable(bool enable = true) @safe @nogc
    {
        if (enable)
            n.touchCaps |= TouchCapability.Drag | TouchCapability.Tap;
        else
            n.touchCaps &= ~TouchCapability.Drag;
        return this;
    }

    Widget focusable(bool enable = true) @safe @nogc
    {
        n.focusable = enable;
        return this;
    }

    Widget placeholder(const(char)[] p) @safe @nogc
    {
        n.placeholder = p;
        return this;
    }

    Widget checked(bool v) @safe @nogc
    {
        n.checked = v;
        return this;
    }

    Widget password(bool v = true) @safe @nogc
    {
        n.password = v;
        return this;
    }

    Widget scrollOffset(float sx, float sy) @safe @nogc
    {
        n.scrollX = sx;
        n.scrollY = sy;
        return this;
    }

    Widget clipContent(bool enable = true) @safe @nogc
    {
        n.clipContent = enable;
        return this;
    }

    Widget multiline(bool enable = true) @safe @nogc
    {
        n.multiline = enable;
        return this;
    }

    Widget background(ColorRgba c) @safe @nogc
    {
        n.bgColor = c;
        n.fillBackground = true;
        return this;
    }

    Widget showGrid(bool enable = true) @safe @nogc
    {
        n.showGrid = enable;
        return this;
    }

    Widget child(Widget c) @safe
    {
        store.appendChild(id, c.id);
        return this;
    }

    Widget children(Widget[] kids) @safe
    {
        foreach (c; kids)
            store.appendChild(id, c.id);
        return this;
    }
}

/// Context that owns the node store while building a tree.
struct UiBuilder
{
    NodeStore store;
    /// Optional frame arena for text slices (`@nogc`-friendly rebuilds).
    Arena* arena;

    /// Reset arena between rebuilds when set.
    void beginFrame() @safe nothrow
    {
        if (arena !is null)
            arena.reset();
        store.clear();
    }

    private const(char)[] intern(const(char)[] s) return @trusted nothrow
    {
        if (arena is null || !s.length)
            return s;
        return arena.dupString(s);
    }

    Widget make(NodeKind kind, const(char)[] text = null) return @safe nothrow
    {
        Node n;
        n.kind = kind;
        n.text = intern(text);
        if (kind == NodeKind.ScrollView)
            n.clipContent = true;
        auto id = store.alloc(n);
        return Widget(id, &store);
    }

    Widget meshView(const(ubyte)[] rgba, uint srcW, uint srcH) return @safe nothrow
    {
        auto w = make(NodeKind.MeshView);
        (*w.store)[w.id].meshPixels = rgba;
        (*w.store)[w.id].meshSrcW = srcW;
        (*w.store)[w.id].meshSrcH = srcH;
        return w;
    }

    Widget vstack(Widget[] kids...) return @safe
    {
        auto w = make(NodeKind.VStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget hstack(Widget[] kids...) return @safe
    {
        auto w = make(NodeKind.HStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    /// Automatic reflowing `div`-like row box that wraps children cleanly onto new lines.
    Widget flowBox(Widget[] kids...) return @safe
    {
        auto w = hstack(kids);
        w.flexWrap(FlexWrap.Wrap).width(Length.percent(100)).alignItems(AlignItems.Start);
        return w;
    }

    Widget container(Widget[] kids...) return @safe
    {
        auto w = make(NodeKind.Container);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget scrollView(Widget[] kids...) return @safe
    {
        auto w = make(NodeKind.ScrollView);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget canvas(Widget[] kids...) return @safe
    {
        auto w = make(NodeKind.Canvas);
        w.clipContent(true);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget text(const(char)[] s) return @safe nothrow
    {
        return make(NodeKind.Text, s);
    }

    Widget button(const(char)[] label) return @safe nothrow
    {
        auto w = make(NodeKind.Button, label);
        w.cursor(CursorShape.Pointer);
        return w;
    }

    Widget textField(const(char)[] value = null) return @safe
    {
        auto w = make(NodeKind.TextField, value);
        w.focusable(true).clipContent(true).cursor(CursorShape.IBeam);
        return w;
    }

    Widget checkBox(const(char)[] label, bool isChecked = false) return @safe
    {
        auto w = make(NodeKind.CheckBox, label);
        w.checked(isChecked).focusable(true).touchFriendly().cursor(CursorShape.Pointer);
        return w;
    }

    Widget spacer(float grow = 1) return @safe
    {
        auto w = make(NodeKind.Spacer);
        w.flexGrow(grow);
        return w;
    }

    Widget icon(const(IconGlyph)* glyph, float size = 16) return @safe nothrow
    {
        auto w = make(NodeKind.Icon, glyph !is null ? glyph.name : null);
        (*w.store)[w.id].icon = glyph;
        (*w.store)[w.id].iconSize = size;
        return w;
    }
}

// --- Free-function style used by CTFE lowering / hand-written UI ---

private UiBuilder* tlsBuilder;

/// Begin a build session (sets TLS builder used by free functions).
void beginUi(ref UiBuilder b) @trusted
{
    tlsBuilder = &b;
}

/// End build session.
void endUi() @trusted
{
    tlsBuilder = null;
}

private ref UiBuilder ui() @trusted
{
    assert(tlsBuilder !is null, "call beginUi before DSL free functions");
    return *tlsBuilder;
}

Widget VStack(Widget[] kids...) @safe
{
    return ui.vstack(kids);
}

Widget HStack(Widget[] kids...) @safe
{
    return ui.hstack(kids);
}

/// Automatic reflowing `div`-like row box (`FlexWrap.Wrap`, full width, top-aligned rows).
Widget FlowBox(Widget[] kids...) @safe
{
    return ui.flowBox(kids);
}

Widget Container(Widget[] kids...) @safe
{
    return ui.container(kids);
}

Widget ScrollView(Widget[] kids...) @safe
{
    return ui.scrollView(kids);
}

Widget Canvas(Widget[] kids...) @safe
{
    return ui.canvas(kids);
}

Widget Text(const(char)[] s) @safe
{
    return ui.text(s);
}

Widget Button(const(char)[] label) @safe
{
    return ui.button(label);
}

Widget TextField(const(char)[] value = null) @safe
{
    return ui.textField(value);
}

Widget CheckBox(const(char)[] label, bool isChecked = false) @safe
{
    return ui.checkBox(label, isChecked);
}

Widget MeshView(const(ubyte)[] rgba, uint srcW, uint srcH) @safe
{
    return ui.meshView(rgba, srcW, srcH);
}

Widget Spacer(float grow = 1) @safe
{
    return ui.spacer(grow);
}

Widget Icon(const(IconGlyph)* glyph, float size = 16) @safe
{
    return ui.icon(glyph, size);
}

/// Marker used in markup lowering: `Spacing(12)` becomes `.spacing(12)` on parent.
struct Spacing
{
    float value;
}

Widget applySpacing(Widget w, Spacing s) @safe @nogc
{
    return w.spacing(s.value);
}
