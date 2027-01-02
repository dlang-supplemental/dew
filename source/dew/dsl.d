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
import dew.background : Background;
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

    Widget spacing(float v) @safe @nogc nothrow
    {
        n.spacing = v;
        return this;
    }

    Widget padding(float v) @safe @nogc nothrow
    {
        n.padding = v;
        return this;
    }

    Widget paddingXY(float px, float py) @safe @nogc nothrow
    {
        n.paddingX = px;
        n.paddingY = py;
        return this;
    }

    Widget paddingX(float px) @safe @nogc nothrow
    {
        n.paddingX = px;
        return this;
    }

    Widget paddingY(float py) @safe @nogc nothrow
    {
        n.paddingY = py;
        return this;
    }

    Widget margin(float v) @safe @nogc nothrow
    {
        n.marginTop = v;
        n.marginBottom = v;
        n.marginLeft = v;
        n.marginRight = v;
        return this;
    }

    Widget marginXY(float mx, float my) @safe @nogc nothrow
    {
        n.marginLeft = mx;
        n.marginRight = mx;
        n.marginTop = my;
        n.marginBottom = my;
        return this;
    }

    Widget marginTop(float v) @safe @nogc nothrow
    {
        n.marginTop = v;
        return this;
    }

    Widget marginBottom(float v) @safe @nogc nothrow
    {
        n.marginBottom = v;
        return this;
    }

    Widget marginLeft(float v) @safe @nogc nothrow
    {
        n.marginLeft = v;
        return this;
    }

    Widget marginRight(float v) @safe @nogc nothrow
    {
        n.marginRight = v;
        return this;
    }

    Widget width(Length l) @safe @nogc nothrow
    {
        n.width = l;
        return this;
    }

    Widget width(float px) @safe @nogc nothrow
    {
        n.width = Length.px(px);
        return this;
    }

    Widget height(Length l) @safe @nogc nothrow
    {
        n.height = l;
        return this;
    }

    Widget height(float px) @safe @nogc nothrow
    {
        n.height = Length.px(px);
        return this;
    }

    /// Keep the laid-out width of the current label at max(regular, bold).
    /// A later bold toggle with the same text keeps that width. A new string is measured again.
    Widget reserveBoldWidth(bool on = true) @safe @nogc nothrow
    {
        n.reserveBoldWidth = on;
        return this;
    }

    Widget minWidth(Length l) @safe @nogc nothrow
    {
        n.minWidth = l;
        return this;
    }

    Widget minWidth(float px) @safe @nogc nothrow
    {
        n.minWidth = Length.px(px);
        return this;
    }

    Widget minHeight(Length l) @safe @nogc nothrow
    {
        n.minHeight = l;
        return this;
    }

    Widget minHeight(float px) @safe @nogc nothrow
    {
        n.minHeight = Length.px(px);
        return this;
    }

    Widget maxWidth(Length l) @safe @nogc nothrow
    {
        n.maxWidth = l;
        return this;
    }

    Widget maxWidth(float px) @safe @nogc nothrow
    {
        n.maxWidth = Length.px(px);
        return this;
    }

    Widget maxHeight(Length l) @safe @nogc nothrow
    {
        n.maxHeight = l;
        return this;
    }

    Widget maxHeight(float px) @safe @nogc nothrow
    {
        n.maxHeight = Length.px(px);
        return this;
    }

    Widget flexGrow(float g) @safe @nogc nothrow
    {
        n.flexGrow = g;
        return this;
    }

    Widget alignItems(AlignItems a) @safe @nogc nothrow
    {
        n.alignItems = a;
        return this;
    }

    Widget justifyContent(JustifyContent j) @safe @nogc nothrow
    {
        n.justifyContent = j;
        return this;
    }

    Widget flexWrap(FlexWrap w) @safe @nogc nothrow
    {
        n.flexWrap = w;
        return this;
    }

    Widget overflow(Overflow o) @safe @nogc nothrow
    {
        n.overflow = o;
        n.clipContent = (o == Overflow.clip || o == Overflow.hidden);
        return this;
    }

    Widget customCursor(const(char)[] name) @safe @nogc nothrow
    {
        n.customCursor = name;
        return this;
    }

    /// Apply a resolved responsive stylesheet block to this widget.
    Widget applyStyle()(const auto ref ResolvedStyle s) @safe @nogc nothrow
    {
        if (s.hasWidth) n.width = s.width;
        if (s.hasHeight) n.height = s.height;
        if (s.hasMinWidth) n.minWidth = s.minWidth;
        if (s.hasMinHeight) n.minHeight = s.minHeight;
        if (s.hasMaxWidth) n.maxWidth = s.maxWidth;
        if (s.hasMaxHeight) n.maxHeight = s.maxHeight;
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
            n.clipContent = (s.overflow == Overflow.clip || s.overflow == Overflow.hidden);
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

    Widget fontSize(float s) @safe @nogc nothrow
    {
        n.fontSize = s;
        return this;
    }

    Widget bold(bool b = true) @safe @nogc nothrow
    {
        n.bold = b;
        return this;
    }

    Widget fontFamily(const(char)[] family) @safe @nogc nothrow
    {
        n.fontFamily = family;
        return this;
    }

    Widget wrap(bool enable = true) @safe @nogc nothrow
    {
        n.wrap = enable;
        return this;
    }

    Widget scale(float s) @safe @nogc nothrow
    {
        n.transform.scaleX = s;
        n.transform.scaleY = s;
        return this;
    }

    Widget scale(float sx, float sy) @safe @nogc nothrow
    {
        n.transform.scaleX = sx;
        n.transform.scaleY = sy;
        return this;
    }

    Widget translate(float tx, float ty) @safe @nogc nothrow
    {
        n.transform.translateX = tx;
        n.transform.translateY = ty;
        return this;
    }

    Widget transform(Transform2D t) @safe @nogc nothrow
    {
        n.transform = t;
        return this;
    }

    Widget opacity(float o) @safe @nogc nothrow
    {
        n.opacity = o < 0.0f ? 0.0f : (o > 1.0f ? 1.0f : o);
        return this;
    }

    Widget colorSpace(ColorSpace cs) @safe @nogc nothrow
    {
        n.colorSpace = cs;
        return this;
    }

    Widget gamutMapping(GamutMapping gm) @safe @nogc nothrow
    {
        n.gamutMapping = gm;
        return this;
    }

    Widget imageColorSpace(ColorSpace cs) @safe @nogc nothrow
    {
        n.imageColorSpace = cs;
        return this;
    }

    Widget backgroundWide(ColorF c) @safe @nogc nothrow
    {
        n.hasWideBgColor = true;
        n.wideBgColor = c;
        n.fillBackground = true;
        n.bgColor = c.toRgba8Clamped();
        return this;
    }

    Widget hitTestRole(HitTestRole role) @safe @nogc nothrow
    {
        n.hitRole = role;
        return this;
    }

    /// Set pointer / wheel / cursor hit policy for this node.
    Widget hitTestMode(HitTestMode mode) @safe @nogc nothrow
    {
        n.hitTestMode = mode;
        return this;
    }

    /// Absorb hits in this node's box so they do not fall through to layers underneath.
    Widget blockHitTest(bool enable = true) @safe @nogc nothrow
    {
        n.hitTestMode = enable ? HitTestMode.block : HitTestMode.descend;
        return this;
    }

    /// Skip this subtree during hit testing.
    Widget ignoreHitTest(bool enable = true) @safe @nogc nothrow
    {
        n.hitTestMode = enable ? HitTestMode.ignore : HitTestMode.descend;
        return this;
    }

    /// Replace the default box test with a custom hit zone.
    Widget onHitTest(HitTestZoneHandler handler) @safe nothrow
    {
        n.onHitTest = handler;
        return this;
    }

    Widget windowDragRegion(bool enable = true) @safe @nogc nothrow
    {
        n.hitRole = enable ? HitTestRole.caption : HitTestRole.client;
        return this;
    }

    Widget anchorId(const(char)[] id) @safe @nogc nothrow
    {
        n.anchorId = id;
        return this;
    }

    Widget iconSize(float s) @safe @nogc nothrow
    {
        n.iconSize = s;
        return this;
    }

    Widget onClick(ClickHandler h) @safe @nogc nothrow
    {
        n.onClick = h;
        return this;
    }

    Widget onContextMenu(ContextMenuHandler h) @safe @nogc nothrow
    {
        n.onContextMenu = h;
        return this;
    }

    Widget onPointer(PointerHandler h) @safe @nogc nothrow
    {
        n.onPointer = h;
        return this;
    }

    Widget onKey(KeyHandler h) @safe @nogc nothrow
    {
        n.onKey = h;
        return this;
    }

    Widget onTextInput(TextInputHandler h) @safe @nogc nothrow
    {
        n.onTextInput = h;
        return this;
    }

    Widget onWheel(WheelHandler h) @safe @nogc nothrow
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

    Widget focusKey(const(char)[] key) @safe @nogc nothrow
    {
        n.focusKey = key;
        return this;
    }

    Widget imageAlpha(float a) @safe @nogc nothrow
    {
        n.imageAlpha = a;
        return this;
    }

    /// Attach a raster RGBA8 background image composited behind a container (e.g. card backdrop).
    Widget backgroundImage(const(ubyte)[] rgba, uint srcW, uint srcH, float alpha = 0.20f,
        ImageFit fit = ImageFit.stretch, float alignX = 0.5f, float alignY = 0.5f,
        float tileScale = 1.0f) @safe @nogc nothrow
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

    /// Attach a layered `Background` stack with per-layer and group-level `opacity`, `brightness`, and `exposure`.
    Widget background(Background bg) @safe nothrow
    {
        n.hasBackground = !bg.empty();
        n.background = bg;
        return this;
    }

    /// Override overscroll bounceback behavior for this `ScrollView`.
    Widget overscroll(OverscrollPolicy policy) @safe @nogc nothrow
    {
        n.overscrollPolicy = policy;
        return this;
    }

    /// Enable browser-style middle-click pan/autoscroll on a ScrollView.
    Widget middleClickScroll(bool enable = true) @safe @nogc nothrow
    {
        n.middleClickScroll = enable;
        return this;
    }

    /// Hide the painted scrollbar. Wheel and middle-click scrolling still work.
    Widget hideScrollbar(bool enable = true) @safe @nogc nothrow
    {
        n.hideScrollbar = enable;
        return this;
    }

    /// Overlay the last child on the bottom of a vertical stack.
    Widget overlayLastChild(bool enable = true) @safe @nogc nothrow
    {
        n.overlayLastChild = enable;
        return this;
    }

    /// Override foreground text color on `Text` / `TextField` nodes (e.g. sticky note contrast ink).
    Widget color(ColorRgba c) @safe @nogc nothrow
    {
        n.fgColor = c;
        n.fgColorSet = true;
        return this;
    }

    Widget caret(int byteOff, int selStart = -1, int selEnd = -1) @safe @nogc nothrow
    {
        n.caretByte = byteOff;
        n.selStartByte = selStart;
        n.selEndByte = selEnd;
        return this;
    }

    Widget textScroll(float sx, float sy) @safe @nogc nothrow
    {
        n.textScrollX = sx;
        n.textScrollY = sy;
        return this;
    }

    Widget touchCaps(uint caps) @safe @nogc nothrow
    {
        n.touchCaps = caps;
        return this;
    }

    /// Enable tap + enlarged touch target (common for buttons).
    Widget touchFriendly(bool enable = true) @safe @nogc nothrow
    {
        if (enable)
            n.touchCaps |= TouchCapability.Tap | TouchCapability.TouchTarget;
        else
            n.touchCaps = TouchCapability.None;
        return this;
    }

    /// Enable drag tracking (Move past slop marks the capture as dragging).
    Widget draggable(bool enable = true) @safe @nogc nothrow
    {
        if (enable)
            n.touchCaps |= TouchCapability.Drag | TouchCapability.Tap;
        else
            n.touchCaps &= ~TouchCapability.Drag;
        return this;
    }

    Widget focusable(bool enable = true) @safe @nogc nothrow
    {
        n.focusable = enable;
        return this;
    }

    Widget tabFocus(bool enable = true) @safe @nogc nothrow
    {
        n.tabFocus = enable;
        return this;
    }

    Widget consumesTab(bool enable = true) @safe @nogc nothrow
    {
        n.consumesTab = enable;
        return this;
    }

    Widget placeholder(const(char)[] p) @safe @nogc nothrow
    {
        n.placeholder = p;
        return this;
    }

    Widget checked(bool v) @safe @nogc nothrow
    {
        n.checked = v;
        return this;
    }

    Widget password(bool v = true) @safe @nogc nothrow
    {
        n.password = v;
        return this;
    }

    Widget scrollOffset(float sx, float sy) @safe @nogc nothrow
    {
        n.scrollX = sx;
        n.scrollY = sy;
        return this;
    }

    Widget clipContent(bool enable = true) @safe @nogc nothrow
    {
        n.clipContent = enable;
        n.overflow = enable ? Overflow.clip : Overflow.auto_;
        return this;
    }

    Widget multiline(bool enable = true) @safe @nogc nothrow
    {
        n.multiline = enable;
        return this;
    }

    Widget background(ColorRgba c) @safe @nogc nothrow
    {
        n.bgColor = c;
        n.fillBackground = true;
        return this;
    }

    Widget showGrid(bool enable = true) @safe @nogc nothrow
    {
        n.showGrid = enable;
        return this;
    }

    Widget child(Widget c) @safe @nogc nothrow
    {
        store.appendChild(id, c.id);
        return this;
    }

    Widget children(scope Widget[] kids...) @safe @nogc nothrow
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
    /// Optional frame arena for nodes + text slices (`@nogc`-friendly rebuilds).
    Arena* arena;

    /// Attach a `@nogc` frame arena so both nodes and interned strings live in the arena.
    void useArena(Arena* a) @safe @nogc nothrow
    {
        arena = a;
        store.attachArena(a);
    }

    /// Reset arena between rebuilds when set.
    void beginFrame() @safe nothrow
    {
        if (arena !is null)
        {
            arena.reset();
            store.attachArena(arena);
            return;
        }
        store.clear();
    }

    private const(char)[] intern(const(char)[] s) return @trusted @nogc nothrow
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

    Widget vstack(scope Widget[] kids...) return @safe nothrow
    {
        auto w = make(NodeKind.VStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget hstack(scope Widget[] kids...) return @safe nothrow
    {
        auto w = make(NodeKind.HStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    /// Automatic reflowing `div`-like row box that wraps children cleanly onto new lines.
    Widget flowBox(scope Widget[] kids...) return @safe nothrow
    {
        auto w = hstack(kids);
        w.flexWrap(FlexWrap.Wrap).width(Length.percent(100)).alignItems(AlignItems.Start);
        return w;
    }

    Widget container(scope Widget[] kids...) return @safe nothrow
    {
        auto w = make(NodeKind.Container);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget scrollView(scope Widget[] kids...) return @safe nothrow
    {
        auto w = make(NodeKind.ScrollView);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget canvas(scope Widget[] kids...) return @safe nothrow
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

    Widget textField(const(char)[] value = null) return @safe nothrow
    {
        auto w = make(NodeKind.TextField, value);
        w.focusable(true).clipContent(true).cursor(CursorShape.IBeam);
        return w;
    }

    Widget checkBox(const(char)[] label, bool isChecked = false) return @safe nothrow
    {
        auto w = make(NodeKind.CheckBox, label);
        w.checked(isChecked).focusable(true).touchFriendly().cursor(CursorShape.Pointer);
        return w;
    }

    Widget spacer(float grow = 1) return @safe nothrow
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

/**
 * Fully `@nogc` arena-backed Pure D typed DSL builder.
 *
 * All nodes and interned strings are allocated linearly inside `arena`.
 * Use with `with (arenaUi) { ... }` to seamlessly compose Pure D DSL and
 * `mixin(uiMarkup!...)` / `mixin(importX!...)` inside `@safe @nogc nothrow` code.
 */
struct ArenaUi
{
    NodeStore store;
    Arena* arena;

    this(Arena* a) @safe @nogc nothrow
    {
        arena = a;
        store.attachArena(a);
    }

    /// Reset the arena and detach stale node slice for a zero-GC frame rebuild.
    void beginFrame() @safe @nogc nothrow
    {
        if (arena !is null)
            arena.reset();
        store.attachArena(arena);
    }

    private const(char)[] intern(const(char)[] s) return @trusted @nogc nothrow
    {
        if (arena is null || !s.length)
            return s;
        return arena.dupString(s);
    }

    Widget make(NodeKind kind, const(char)[] text = null) return @safe @nogc nothrow
    {
        Node n;
        n.kind = kind;
        n.text = intern(text);
        if (kind == NodeKind.ScrollView)
            n.clipContent = true;
        auto id = store.allocArena(n);
        return Widget(id, &store);
    }

    Widget vstack(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.VStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget hstack(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.HStack);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget flowBox(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = hstack(kids);
        w.flexWrap(FlexWrap.Wrap).width(Length.percent(100)).alignItems(AlignItems.Start);
        return w;
    }

    Widget container(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.Container);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget scrollView(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.ScrollView);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget canvas(scope Widget[] kids...) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.Canvas);
        w.clipContent(true);
        foreach (c; kids)
            store.appendChild(w.id, c.id);
        return w;
    }

    Widget text(const(char)[] s) return @safe @nogc nothrow
    {
        return make(NodeKind.Text, s);
    }

    Widget button(const(char)[] label) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.Button, label);
        w.cursor(CursorShape.Pointer);
        return w;
    }

    Widget textField(const(char)[] value = null) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.TextField, value);
        w.focusable(true).clipContent(true).cursor(CursorShape.IBeam);
        return w;
    }

    Widget checkBox(const(char)[] label, bool isChecked = false) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.CheckBox, label);
        w.checked(isChecked).focusable(true).touchFriendly().cursor(CursorShape.Pointer);
        return w;
    }

    Widget meshView(const(ubyte)[] rgba, uint srcW, uint srcH) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.MeshView);
        (*w.store)[w.id].meshPixels = rgba;
        (*w.store)[w.id].meshSrcW = srcW;
        (*w.store)[w.id].meshSrcH = srcH;
        return w;
    }

    Widget spacer(float grow = 1) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.Spacer);
        w.flexGrow(grow);
        return w;
    }

    Widget icon(const(IconGlyph)* glyph, float size = 16) return @safe @nogc nothrow
    {
        auto w = make(NodeKind.Icon, glyph !is null ? glyph.name : null);
        (*w.store)[w.id].icon = glyph;
        (*w.store)[w.id].iconSize = size;
        return w;
    }

    // PascalCase aliases shadow module-level DSL functions inside `with (arenaUi)`.
    alias VStack = vstack;
    alias HStack = hstack;
    alias FlowBox = flowBox;
    alias Container = container;
    alias ScrollView = scrollView;
    alias Canvas = canvas;
    alias Text = text;
    alias Button = button;
    alias TextField = textField;
    alias CheckBox = checkBox;
    alias MeshView = meshView;
    alias Spacer = spacer;
    alias Icon = icon;
}

// --- Free-function style used by CTFE lowering / hand-written UI ---

private UiBuilder* tlsBuilder;

/// Begin a build session (sets TLS builder used by free functions).
void beginUi(ref UiBuilder b) @trusted @nogc nothrow
{
    tlsBuilder = &b;
}

/// End build session.
void endUi() @trusted @nogc nothrow
{
    tlsBuilder = null;
}

private ref UiBuilder ui() @trusted @nogc nothrow
{
    assert(tlsBuilder !is null, "call beginUi before DSL free functions");
    return *tlsBuilder;
}

Widget VStack(scope Widget[] kids...) @safe nothrow
{
    return ui.vstack(kids);
}

Widget HStack(scope Widget[] kids...) @safe nothrow
{
    return ui.hstack(kids);
}

/// Automatic reflowing `div`-like row box (`FlexWrap.Wrap`, full width, top-aligned rows).
Widget FlowBox(scope Widget[] kids...) @safe nothrow
{
    return ui.flowBox(kids);
}

Widget Container(scope Widget[] kids...) @safe nothrow
{
    return ui.container(kids);
}

Widget ScrollView(scope Widget[] kids...) @safe nothrow
{
    return ui.scrollView(kids);
}

Widget Canvas(scope Widget[] kids...) @safe nothrow
{
    return ui.canvas(kids);
}

Widget Text(const(char)[] s) @safe nothrow
{
    return ui.text(s);
}

Widget Button(const(char)[] label) @safe nothrow
{
    return ui.button(label);
}

Widget TextField(const(char)[] value = null) @safe nothrow
{
    return ui.textField(value);
}

Widget CheckBox(const(char)[] label, bool isChecked = false) @safe nothrow
{
    return ui.checkBox(label, isChecked);
}

Widget MeshView(const(ubyte)[] rgba, uint srcW, uint srcH) @safe nothrow
{
    return ui.meshView(rgba, srcW, srcH);
}

Widget Spacer(float grow = 1) @safe nothrow
{
    return ui.spacer(grow);
}

Widget Icon(const(IconGlyph)* glyph, float size = 16) @safe nothrow
{
    return ui.icon(glyph, size);
}

/// Marker used in markup lowering: `Spacing(12)` becomes `.spacing(12)` on parent.
struct Spacing
{
    float value;
}

Widget applySpacing(Widget w, Spacing s) @safe @nogc nothrow
{
    return w.spacing(s.value);
}

unittest
{
    @trusted @nogc nothrow void buildFrame()
    {
        Arena arena;
        auto aui = ArenaUi(&arena);
        foreach (iter; 0 .. 3)
        {
            aui.beginFrame();
            with (aui)
            {
                auto root = VStack(
                    Text("Header").fontSize(18).bold(),
                    HStack(
                        TextField("val").placeholder("Search"),
                        CheckBox("Active", true),
                        Button("OK").touchFriendly()
                    ).spacing(8),
                    FlowBox(
                        Container().width(100).height(40),
                        Spacer()
                    )
                ).spacing(12).padding(16);
                assert(root.id.valid);
                assert(aui.store.length == 9);
                assert(aui.store[root.id].kind == NodeKind.VStack);
                assert(aui.store[root.id].spacing == 12);
                auto first = aui.store[root.id].firstChild;
                assert(aui.store[first].kind == NodeKind.Text);
                assert(aui.store[first].text == "Header");
            }
            assert(arena.bytesUsed() > 0);
        }
    }

    buildFrame();
}
