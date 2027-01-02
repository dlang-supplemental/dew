/// Retained scene-graph node POD types.
module dew.node;

import dew.arena : Arena;
import dew.units;
import dew.input;

public import dew.input : ClickHandler, ContextMenuHandler, PointerHandler, KeyHandler, TextInputHandler, WheelHandler,
    HitTestZoneHandler, TouchCapability, PointerEvent, TextInputEvent, WheelEvent, CursorShape;
public import dew.units : HitTestMode;
public import dew.display_list : ColorRgba;
public import dew.color : ColorF, ColorSpace, GamutMapping;
public import dew.icon : IconGlyph;
public import dew.resample : ImageFit;
public import dew.background : Background, BackgroundLayer, BackgroundLayerKind;

/// Per-`ScrollView` overscroll bounceback policy (inherits engine default unless overridden).
enum OverscrollPolicy : ubyte
{
    inheritDefault,
    none,
    appleRubberBand,
    androidStretch,
}

enum NodeKind : ubyte
{
    VStack,
    HStack,
    Container,
    ScrollView,
    Text,
    Button,
    TextField,
    CheckBox,
    Spacer,
    /// Composited 3D/mesh embed (RGBA blit from a `Wgpu3dViewport` or custom buffer).
    MeshView,
    /// Freeform surface for ink / diagram hosts (fills `bgColor`, optional grid).
    Canvas,
    /// Themed multi-slot vector icon (`icon` + `iconSize`).
    Icon,
    Custom,
}

/// Opaque handle into a `NodeStore`.
struct NodeId
{
    uint index = uint.max;

    bool valid() const @safe @nogc pure nothrow
    {
        return index != uint.max;
    }
}

/// Flat node record — no virtuals, contiguous storage.
struct Node
{
    NodeKind kind;
    NodeId parent;
    NodeId firstChild;
    NodeId lastChild;
    NodeId nextSibling;

    Length width = Length.auto_();
    Length height = Length.auto_();
    Length minWidth = Length.auto_();
    Length minHeight = Length.auto_();
    /// Upper bound on laid-out width. `auto` means no cap.
    Length maxWidth = Length.auto_();
    /// Upper bound on laid-out height. `auto` means no cap.
    Length maxHeight = Length.auto_();
    float spacing = 0;
    float padding = 0;
    /// Optional per-axis padding; negative means inherit `padding`.
    float paddingX = -1;
    float paddingY = -1;
    /// Outer CSS-style margins (collapsed via `max(A, B)` between adjacent siblings).
    float marginTop = 0;
    float marginBottom = 0;
    float marginLeft = 0;
    float marginRight = 0;
    float flexGrow = 0;
    float fontSize = 14;
    bool bold;
    /// Measure this text at the heavier of regular and bold, so a later weight
    /// change with the same string cannot reflow neighbors. Wrapping text ignores this.
    bool reserveBoldWidth;
    /// Optional explicit font face (empty/null = host default UI font).
    const(char)[] fontFamily;
    /// Word-wrap `NodeKind.Text` within its laid-out width.
    bool wrap;
    AlignItems alignItems = AlignItems.Start;
    JustifyContent justifyContent = JustifyContent.Start;
    FlexWrap flexWrap = FlexWrap.NoWrap;
    Overflow overflow = Overflow.auto_;
    Transform2D transform;
    /// Subtree opacity multiplier (`0.0` transparent .. `1.0` opaque).
    float opacity = 1.0f;
    /// Per-element/subtree color space override (`inherit` uses parent or app policy).
    ColorSpace colorSpace = ColorSpace.inherit;
    /// Per-element/subtree gamut mapping override (`inherit` uses parent or app policy).
    GamutMapping gamutMapping = GamutMapping.inherit;
    /// Optional explicit color space tag for `meshPixels` (`ImageBlit`).
    ColorSpace imageColorSpace = ColorSpace.inherit;
    /// Optional wide-gamut background fill color.
    bool hasWideBgColor;
    ColorF wideBgColor;
    HitTestRole hitRole = HitTestRole.client;
    /// Pointer / wheel / cursor hit policy. Overlays should use `HitTestMode.block`.
    HitTestMode hitTestMode = HitTestMode.descend;
    /// Optional custom hit zone. Null uses the laid-out axis-aligned box.
    HitTestZoneHandler onHitTest;
    /// Optional anchor identifier for deep-linking & UI inspection.
    const(char)[] anchorId;

    const(IconGlyph)* icon;
    float iconSize = 16;

    float padX() const @safe @nogc pure nothrow
    {
        return paddingX >= 0 ? paddingX : padding;
    }

    float padY() const @safe @nogc pure nothrow
    {
        return paddingY >= 0 ? paddingY : padding;
    }

    /// Interned / owned text slice (may point into arena).
    const(char)[] text;
    /// Placeholder for TextField when `text` is empty.
    const(char)[] placeholder;
    ClickHandler onClick;
    ContextMenuHandler onContextMenu;
    PointerHandler onPointer;
    KeyHandler onKey;
    TextInputHandler onTextInput;
    WheelHandler onWheel;
    /// Touch / pointer capability mask (see `TouchCapability`).
    uint touchCaps;
    /// Hover mouse cursor shape (set `cursorSet = true` to override kind default).
    CursorShape cursor = CursorShape.Default;
    bool cursorSet;
    /// Optional custom Dew Cursor name (looked up in host `CursorRegistry`; falls back to `cursor`).
    const(char)[] customCursor;
    /// Stable key to preserve focus across `NodeStore.clear()` rebuilds.
    const(char)[] focusKey;

    /// Participates in Tab focus order when true (Buttons/fields are always focusable).
    bool focusable;
    /// Controls whether Tab / Shift+Tab can visit this node (default true).
    bool tabFocus = true;
    /// When true, focused node consumes Tab via `onKey` instead of cycling focus (e.g. code editors).
    bool consumesTab = false;
    /// CheckBox checked state / TextField password flag reuse.
    bool checked;
    bool password;

    /// ScrollView content offset (positive = content shifted up/left).
    float scrollX = 0;
    float scrollY = 0;
    /// Visual overscroll displacement (px) for rubber-band / stretch bounceback (0 at rest).
    float overscrollY = 0;
    OverscrollPolicy overscrollPolicy = OverscrollPolicy.inheritDefault;
    /// Clip children to the node's box when painting (only scroll views or explicit `clip`/`hidden` clip by default).
    bool clipContent = false;

    /// Optional layered background stack with per-layer & group-level brightness/exposure/opacity.
    bool hasBackground;
    Background background;

    /// MeshView / background image: RGBA8 buffer composited via ImageBlit.
    const(ubyte)[] meshPixels;
    uint meshSrcW;
    uint meshSrcH;
    float imageAlpha = 1.0f;
    ImageFit imageFit = ImageFit.stretch;
    float imageAlignX = 0.5f;
    float imageAlignY = 0.5f;
    float imageTileScale = 1.0f;
    /// Enable middle-click autoscroll mode on ScrollView containers.
    bool middleClickScroll = false;
    /// Hide the painted scrollbar while wheel and middle-click scrolling still work.
    bool hideScrollbar = false;
    /// Place the last child over the bottom of a vertical stack instead of below the other children.
    bool overlayLastChild = false;

    /// Optional solid fill / foreground text color override (Canvas / sticky note surfaces).
    bool fillBackground;
    ColorRgba bgColor = ColorRgba(255, 255, 255, 255);
    bool fgColorSet;
    ColorRgba fgColor = ColorRgba(18, 18, 22, 255);
    /// TextField: wrap/`\n` aware editing surface.
    bool multiline;
    /// TextField: caret / selection / scroll state (bytes in UTF-8 `text`).
    int caretByte = -1;
    int selStartByte = -1;
    int selEndByte = -1;
    float textScrollX = 0;
    float textScrollY = 0;
    /// Canvas: draw a light rule grid under children.
    bool showGrid;

    /// Layout output (computed).
    float x, y, w, h;
    bool dirty = true;
    /// Cached subtree layout state for O(1) short-circuiting when `(w, h, scroll)` are unchanged.
    float _cachedX = float.nan, _cachedY = float.nan;
    float _cachedW = float.nan, _cachedH = float.nan;
    float _cachedScrollX = float.nan, _cachedScrollY = float.nan;
    bool _layoutValid = false;
}

/// Growable node array with sibling-list helpers.
/// Optionally backed by a `@nogc` `Arena` for zero-GC frame rebuilds.
struct NodeStore
{
    Node[] nodes;
    Arena* arena;
    private size_t _arenaCap;

    void attachArena(Arena* a) @safe @nogc nothrow
    {
        arena = a;
        nodes = null;
        _arenaCap = 0;
    }

    void clearArena() @safe @nogc nothrow
    {
        nodes = null;
        _arenaCap = 0;
    }

    NodeId allocArena(Node n) @trusted @nogc nothrow
    {
        import core.stdc.string : memcpy;

        assert(arena !is null, "NodeStore.allocArena requires an attached Arena");
        if (nodes.length >= _arenaCap)
        {
            const size_t newCap = _arenaCap ? _arenaCap * 2 : 32;
            auto buf = cast(Node*) arena.alloc(newCap * Node.sizeof, Node.alignof);
            if (nodes.length > 0)
                memcpy(buf, nodes.ptr, nodes.length * Node.sizeof);
            _arenaCap = newCap;
            nodes = buf[0 .. nodes.length];
        }
        const size_t idx = nodes.length;
        nodes.ptr[idx] = n;
        nodes = nodes.ptr[0 .. idx + 1];
        return NodeId(cast(uint) idx);
    }

    NodeId alloc(Node n) @safe nothrow
    {
        if (arena !is null)
            return allocArena(n);
        nodes ~= n;
        return NodeId(cast(uint)(nodes.length - 1));
    }

    ref Node opIndex(NodeId id) @safe @nogc pure nothrow
    {
        assert(id.valid);
        return nodes[id.index];
    }

    void appendChild(NodeId parent, NodeId child) @safe @nogc nothrow
    {
        assert(parent.valid && child.valid);
        nodes[child.index].parent = parent;
        if (!nodes[parent.index].firstChild.valid)
        {
            nodes[parent.index].firstChild = child;
            nodes[parent.index].lastChild = child;
            return;
        }
        auto tail = nodes[parent.index].lastChild;
        if (tail.valid)
        {
            nodes[tail.index].nextSibling = child;
            nodes[parent.index].lastChild = child;
            return;
        }
        auto cur = nodes[parent.index].firstChild;
        while (nodes[cur.index].nextSibling.valid)
            cur = nodes[cur.index].nextSibling;
        nodes[cur.index].nextSibling = child;
        nodes[parent.index].lastChild = child;
    }

    size_t length() const @safe @nogc pure nothrow
    {
        return nodes.length;
    }

    void clear() @trusted nothrow
    {
        if (arena !is null)
        {
            clearArena();
            return;
        }
        nodes.length = 0;
        nodes.assumeSafeAppend();
    }
}
