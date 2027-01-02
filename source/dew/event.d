/// Input / focus / touch dispatch (engine-owned; OS only supplies raw pointers).
module dew.event;

import dew.node;
import dew.input;
import dew.units : HitTestMode, HitTestRole, Overflow;
import std.math : sqrt;

public import dew.input;

enum size_t maxActivePointers = 16;

/// One captured contact / mouse button tracked across Move / Up / Cancel.
struct ActivePointer
{
    uint id;
    NodeId target;
    float startX, startY;
    float lastX, lastY;
    bool dragging;
    bool primary;
    PointerKind kind;
    bool occupied;
}

/**
 * Routes pointer samples with capture, multi-touch move, and drag-vs-tap.
 *
 * Down hits the deepest interactive node and captures that `id`. Move/Up/Cancel
 * deliver to the capture target (even if the contact leaves its bounds).
 * Buttons with Tap fire `onClick` on Up when the contact stayed within slop and
 * never entered a drag. Drag capability (or any Move past slop) sets `dragging`.
 */
struct PointerRouter
{
    ActivePointer[maxActivePointers] slots;
    /// Keyboard focus target (Tab cycle); `NodeId` invalid = none.
    NodeId focused;
    /// True only when focus was moved via keyboard navigation (Tab / Shift+Tab), CSS `:focus-visible`.
    bool focusVisible;
    /// Logical focus key preserved across `NodeStore.clear()` rebuilds.
    string focusedKey;
    private NodeKind _fallbackKind;
    private bool _fallbackFocusable;
    private ulong _fallbackSig;
    KeyHandler onKey;
    /// De-facto back/forward navigation handler (mouse X1/X2, Alt+Left/Right, BrowserBack/Forward).
    NavHandler onNavigate;

    void clear() @safe @nogc nothrow
    {
        foreach (ref s; slots)
            s = ActivePointer.init;
        focused = NodeId.init;
        focusVisible = false;
        focusedKey = null;
        _fallbackKind = NodeKind.init;
        _fallbackFocusable = false;
        _fallbackSig = 0;
    }

    private static ulong nodeSigHash(ref const NodeStore store, NodeId id) @safe @nogc nothrow
    {
        if (!id.valid || id.index >= store.length)
            return 0;
        enum ulong prime = 0x100000001b3UL;
        ulong h = 0xcbf29ce484222325UL;
        void mixStr(const(char)[] s) @safe @nogc nothrow
        {
            foreach (c; s)
            {
                h ^= cast(ubyte) c;
                h *= prime;
            }
            h ^= 0xff;
            h *= prime;
        }
        const n = store.nodes[id.index];
        h ^= cast(ulong) n.kind;
        h *= prime;
        mixStr(n.text);
        mixStr(n.placeholder);
        for (NodeId c = n.firstChild; c.valid && c.index < store.length; c = store.nodes[c.index].nextSibling)
        {
            const cn = store.nodes[c.index];
            mixStr(cn.text);
            for (NodeId gc = cn.firstChild; gc.valid && gc.index < store.length; gc = store.nodes[gc.index].nextSibling)
                mixStr(store.nodes[gc.index].text);
        }
        return h;
    }

    /// Re-bind `focused` by `focusedKey` (or structural node signature) after a `NodeStore` rebuild.
    void restoreFocus(ref NodeStore store, NodeId root) @safe nothrow
    {
        if (!root.valid)
        {
            focused = NodeId.init;
            return;
        }
        if (focusedKey.length)
        {
            auto found = findByFocusKey(store, root, focusedKey);
            focused = found.valid ? found : NodeId.init;
            return;
        }
        if (focused.valid && focused.index < store.length)
        {
            const ref cur = store.nodes[focused.index];
            if (cur.kind == _fallbackKind && cur.focusable == _fallbackFocusable
                && nodeSigHash(store, focused) == _fallbackSig)
                return;
        }
        focused = NodeId.init;
    }

    void setFocus(ref NodeStore store, NodeId id, bool keyboard = false) @safe nothrow
    {
        focused = id;
        focusVisible = keyboard && id.valid;
        if (id.valid && id.index < store.length && store[id].focusKey.length)
        {
            focusedKey = store[id].focusKey.idup;
            _fallbackSig = 0;
        }
        else if (id.valid && id.index < store.length)
        {
            focusedKey = null;
            _fallbackKind = store[id].kind;
            _fallbackFocusable = store[id].focusable;
            _fallbackSig = nodeSigHash(store, id);
        }
        else
        {
            focusedKey = null;
            _fallbackSig = 0;
        }
    }

    /// Query active mouse cursor shape (captured drag target overrides hover).
    CursorShape hoveredCursor(ref NodeStore store, NodeId root, float x, float y) @safe
    {
        foreach (ref s; slots)
        {
            if (s.occupied && s.target.valid && s.target.index < store.length)
            {
                auto c = resolveNodeCursor(store[s.target]);
                if (c != CursorShape.Default)
                    return c;
            }
        }
        if (!root.valid)
            return CursorShape.Default;
        return cursorAtPoint(store, root, x, y);
    }

    /// Query custom Dew Cursor name under `(x, y)` (captured drag target overrides hover).
    const(char)[] hoveredCustomCursor(ref NodeStore store, NodeId root, float x, float y) @safe
    {
        foreach (ref s; slots)
        {
            if (s.occupied && s.target.valid && s.target.index < store.length)
            {
                if (store[s.target].customCursor.length)
                    return store[s.target].customCursor;
            }
        }
        if (!root.valid)
            return null;
        return customCursorAtPoint(store, root, x, y);
    }

    bool dispatch(ref NodeStore store, NodeId root, PointerEvent ev) @safe
    {
        if (!root.valid)
            return false;

        if (ev.button == PointerButton.Back || ev.button == PointerButton.Forward)
        {
            if (ev.phase == PointerPhase.Up && onNavigate !is null)
                return onNavigate(ev.button == PointerButton.Back ? NavDirection.back : NavDirection.forward);
            return ev.phase == PointerPhase.Down && onNavigate !is null;
        }

        final switch (ev.phase)
        {
        case PointerPhase.Down:
            return onDown(store, root, ev);
        case PointerPhase.Move:
            return onMove(store, ev);
        case PointerPhase.Up:
            return onUp(store, ev);
        case PointerPhase.Cancel:
            return onCancel(store, ev);
        }
    }

    /// Tab / Shift+Tab focus cycle; Enter/Space activates focused Button; Alt+Left/Right navigates.
    bool dispatchKey(ref NodeStore store, NodeId root, KeyEvent ev) @safe
    {
        if (onKey !is null)
            onKey(ev);
        if (!root.valid || (ev.phase != KeyPhase.Down && ev.phase != KeyPhase.Repeat))
            return false;

        if (ev.phase == KeyPhase.Down && onNavigate !is null)
        {
            if (ev.key == "BrowserBack" || (ev.alt && ev.key == "ArrowLeft"))
                if (onNavigate(NavDirection.back))
                    return true;
            if (ev.key == "BrowserForward" || (ev.alt && ev.key == "ArrowRight"))
                if (onNavigate(NavDirection.forward))
                    return true;
        }

        if (ev.key == "Tab" && ev.phase == KeyPhase.Down)
        {
            if (focused.valid && focused.index < store.length && store[focused].consumesTab)
            {
                if (store[focused].onKey !is null)
                    store[focused].onKey(ev);
                return true;
            }
            setFocus(store, nextFocusable(store, root, focused, !ev.shift), true);
            return focused.valid;
        }
        if (focused.valid && focused.index < store.length)
        {
            ref Node n = store[focused];
            if ((ev.key == "Enter" || ev.key == " ") && ev.phase == KeyPhase.Down
                && (n.kind == NodeKind.Button || n.kind == NodeKind.CheckBox) && n.onClick !is null)
            {
                n.onClick();
                return true;
            }
            if (n.onKey !is null)
            {
                n.onKey(ev);
                return true;
            }
        }
        return false;
    }

    /// Deliver translated text input (e.g. `WM_CHAR`) exclusively to focused node's `onTextInput`.
    bool dispatchTextInput(ref NodeStore store, NodeId root, TextInputEvent ev) @safe
    {
        if (!root.valid || !ev.text.length)
            return false;
        if (focused.valid && focused.index < store.length && store[focused].onTextInput !is null)
        {
            store[focused].onTextInput(ev);
            return true;
        }
        return false;
    }

    /// Route mouse wheel to deepest `onWheel` handler under `(ev.x, ev.y)`.
    bool dispatchWheel(ref NodeStore store, NodeId root, WheelEvent ev) @safe
    {
        if (!root.valid)
            return false;
        return deliverWheel(store, root, ev);
    }

    /// Route context menu (right-click or keyboard menu trigger) to deepest `onContextMenu` handler under `(x, y)`.
    bool dispatchContextMenu(ref NodeStore store, NodeId root, float x, float y) @safe
    {
        if (!root.valid)
            return false;
        return deliverContextMenu(store, root, x, y, x, y);
    }

private:
    bool onDown(ref NodeStore store, NodeId root, PointerEvent ev) @safe
    {
        // Non-primary contacts require MultiTouch on the hit target (or none).
        auto hit = hitInteractive(store, root, ev.x, ev.y, ev);
        if (!hit.valid)
        {
            setFocus(store, NodeId.init);
            return false;
        }

        ref Node n = store[hit];
        if (!ev.primary && (n.touchCaps & TouchCapability.MultiTouch) == 0
            && n.touchCaps != TouchCapability.None)
            return false;

        if (!capture(ev, hit))
            return false;

        if (n.focusable || n.kind == NodeKind.Button || n.kind == NodeKind.TextField
            || n.kind == NodeKind.CheckBox)
            setFocus(store, hit, false);

        deliverPointer(store, hit, ev);
        return true;
    }

    bool onMove(ref NodeStore store, PointerEvent ev) @safe
    {
        auto idx = findSlot(ev.id);
        if (idx < 0)
            return false;
        ref ActivePointer ap = slots[idx];
        ap.lastX = ev.x;
        ap.lastY = ev.y;

        ref Node n = store[ap.target];
        const dx = ev.x - ap.startX;
        const dy = ev.y - ap.startY;
        const dist = sqrt(dx * dx + dy * dy);
        if (!ap.dragging && dist >= defaultTouchSlop)
        {
            const wantsDrag = (n.touchCaps & TouchCapability.Drag) != 0
                || n.onPointer !is null;
            if (wantsDrag)
                ap.dragging = true;
        }

        deliverPointer(store, ap.target, ev);
        return true;
    }

    bool onUp(ref NodeStore store, PointerEvent ev) @safe
    {
        auto idx = findSlot(ev.id);
        if (idx < 0)
            return false;
        ref ActivePointer ap = slots[idx];
        const target = ap.target;
        const wasDragging = ap.dragging;
        const startX = ap.startX;
        const startY = ap.startY;
        releaseSlot(idx);

        deliverPointer(store, target, ev);

        ref Node n = store[target];
        const dx = ev.x - startX;
        const dy = ev.y - startY;
        const withinSlop = sqrt(dx * dx + dy * dy) < defaultTouchSlop;
        const wantsTap = (n.touchCaps == TouchCapability.None)
            || (n.touchCaps & TouchCapability.Tap) != 0;
        const bool insideTarget = ev.kind == PointerKind.Mouse
            && ev.x >= n.x && ev.x <= n.x + n.w && ev.y >= n.y && ev.y <= n.y + n.h;

        const isPrimaryClick = ev.kind != PointerKind.Mouse
            || ev.button == PointerButton.Left
            || ev.button == PointerButton.Contact;
        if (isPrimaryClick && !wasDragging && wantsTap && (withinSlop || insideTarget))
        {
            if (n.onClick !is null)
            {
                n.onClick();
                return true;
            }
        }
        return true;
    }

    bool onCancel(ref NodeStore store, PointerEvent ev) @safe
    {
        auto idx = findSlot(ev.id);
        if (idx < 0)
            return false;
        const target = slots[idx].target;
        releaseSlot(idx);
        deliverPointer(store, target, ev);
        return true;
    }

    bool capture(PointerEvent ev, NodeId target) @safe @nogc nothrow
    {
        auto existing = findSlot(ev.id);
        if (existing >= 0)
        {
            slots[existing].target = target;
            slots[existing].startX = ev.x;
            slots[existing].startY = ev.y;
            slots[existing].lastX = ev.x;
            slots[existing].lastY = ev.y;
            slots[existing].dragging = false;
            slots[existing].primary = ev.primary;
            slots[existing].kind = ev.kind;
            return true;
        }
        foreach (ref s; slots)
        {
            if (!s.occupied)
            {
                s.occupied = true;
                s.id = ev.id;
                s.target = target;
                s.startX = ev.x;
                s.startY = ev.y;
                s.lastX = ev.x;
                s.lastY = ev.y;
                s.dragging = false;
                s.primary = ev.primary;
                s.kind = ev.kind;
                return true;
            }
        }
        return false;
    }

    int findSlot(uint id) @safe @nogc pure nothrow
    {
        foreach (i, ref s; slots)
            if (s.occupied && s.id == id)
                return cast(int) i;
        return -1;
    }

    void releaseSlot(int idx) @safe @nogc nothrow
    {
        if (idx >= 0 && idx < cast(int) slots.length)
            slots[idx] = ActivePointer.init;
    }
}

private void deliverPointer(ref NodeStore store, NodeId id, PointerEvent ev) @safe
{
    if (!id.valid)
        return;
    ref Node n = store[id];
    if (n.onPointer !is null)
        n.onPointer(ev);
}

private NodeId findByFocusKey(ref NodeStore store, NodeId id, const(char)[] key) @safe nothrow
{
    if (!id.valid)
        return NodeId.init;
    if (store[id].focusKey == key)
        return id;
    for (auto c = store[id].firstChild; c.valid; c = store[c].nextSibling)
    {
        auto hit = findByFocusKey(store, c, key);
        if (hit.valid)
            return hit;
    }
    return NodeId.init;
}

private CursorShape resolveNodeCursor(const ref Node n) @safe @nogc pure nothrow
{
    if (n.cursorSet)
        return n.cursor;
    if (n.kind == NodeKind.TextField)
        return CursorShape.IBeam;
    if (n.kind == NodeKind.Button || n.kind == NodeKind.CheckBox || n.onClick !is null)
        return CursorShape.Pointer;
    return CursorShape.Default;
}

/// True when this node absorbs hits instead of letting them continue to layers underneath.
bool nodeBlocksHitDescent(ref NodeStore store, NodeId id) @safe @nogc nothrow
{
    if (!id.valid || id.index >= store.length)
        return false;
    const mode = store.nodes[id.index].hitTestMode;
    if (mode == HitTestMode.block)
        return true;
    if (mode != HitTestMode.descend)
        return false;
    const parent = store.nodes[id.index].parent;
    if (!parent.valid || parent.index >= store.length)
        return false;
    return store.nodes[parent.index].overlayLastChild && store.nodes[parent.index].lastChild == id;
}

/// True when `(x, y)` is inside this node's box or custom hit zone.
bool pointInHitZone(ref Node n, float x, float y, float slop = 0) @safe
{
    if (n.onHitTest !is null)
        return n.onHitTest(x, y);
    return x >= n.x - slop && x < n.x + n.w + slop && y >= n.y - slop && y < n.y + n.h + slop;
}

/// True when the node itself wants pointer / click / focus input.
bool nodeWantsPointer(ref const Node n) @safe @nogc nothrow
{
    return n.onPointer !is null
        || n.onClick !is null
        || n.kind == NodeKind.Button
        || n.kind == NodeKind.TextField
        || n.kind == NodeKind.CheckBox
        || n.kind == NodeKind.Canvas
        || n.focusable;
}

private CursorShape cursorAtPoint(ref NodeStore store, NodeId id, float x, float y) @safe
{
    if (!id.valid || id.index >= store.length)
        return CursorShape.Default;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return CursorShape.Default;
    float lx = x, ly = y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    const inside = pointInHitZone(n, lx, ly);
    if (!inside && (n.clipContent || n.overflow == Overflow.clip || n.overflow == Overflow.hidden
            || n.kind == NodeKind.ScrollView))
        return CursorShape.Default;
    NodeId lastCursorChild;
    size_t cursorKids;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        lastCursorChild = c;
        cursorKids++;
    }
    auto walk = lastCursorChild;
    foreach (_; 0 .. cursorKids)
    {
        ref Node child = store[walk];
        float clx = lx, cly = ly;
        child.transform.inversePoint(clx, cly, child.x, child.y, child.w, child.h);
        const childInside = child.hitTestMode != HitTestMode.ignore && pointInHitZone(child, clx, cly);
        const cc = cursorAtPoint(store, walk, lx, ly);
        if (cc != CursorShape.Default)
            return cc;
        if (childInside && nodeBlocksHitDescent(store, walk))
            return resolveNodeCursor(child);
        NodeId prev;
        for (auto c = n.firstChild; c.valid && c != walk; c = store[c].nextSibling)
            prev = c;
        walk = prev;
    }
    return inside ? resolveNodeCursor(n) : CursorShape.Default;
}

private const(char)[] customCursorAtPoint(ref NodeStore store, NodeId id, float x, float y) @safe
{
    if (!id.valid || id.index >= store.length)
        return null;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return null;
    float lx = x, ly = y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    const inside = pointInHitZone(n, lx, ly);
    if (!inside && (n.clipContent || n.overflow == Overflow.clip || n.overflow == Overflow.hidden
            || n.kind == NodeKind.ScrollView))
        return null;
    NodeId lastChild;
    size_t kidCount;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        lastChild = c;
        kidCount++;
    }
    auto walk = lastChild;
    foreach (_; 0 .. kidCount)
    {
        ref Node child = store[walk];
        float clx = lx, cly = ly;
        child.transform.inversePoint(clx, cly, child.x, child.y, child.w, child.h);
        const childInside = child.hitTestMode != HitTestMode.ignore && pointInHitZone(child, clx, cly);
        const cc = customCursorAtPoint(store, walk, lx, ly);
        if (cc.length)
            return cc;
        if (childInside && nodeBlocksHitDescent(store, walk))
            return child.customCursor;
        NodeId prev;
        for (auto c = n.firstChild; c.valid && c != walk; c = store[c].nextSibling)
            prev = c;
        walk = prev;
    }
    return inside ? n.customCursor : null;
}

private bool deliverWheel(ref NodeStore store, NodeId id, WheelEvent ev) @safe
{
    if (!id.valid || id.index >= store.length)
        return false;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return false;
    float lx = ev.x, ly = ev.y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    if (!pointInHitZone(n, lx, ly))
        return false;
    auto childEv = ev;
    childEv.x = lx;
    childEv.y = ly;
    NodeId lastChild;
    size_t kidCount;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        lastChild = c;
        kidCount++;
    }
    auto walk = lastChild;
    foreach (_; 0 .. kidCount)
    {
        if (deliverWheel(store, walk, childEv))
            return true;
        ref Node child = store[walk];
        float clx = lx, cly = ly;
        child.transform.inversePoint(clx, cly, child.x, child.y, child.w, child.h);
        if (child.hitTestMode != HitTestMode.ignore && pointInHitZone(child, clx, cly)
            && nodeBlocksHitDescent(store, walk))
            return true;
        NodeId prev;
        for (auto c = n.firstChild; c.valid && c != walk; c = store[c].nextSibling)
            prev = c;
        walk = prev;
    }
    if (n.onWheel !is null && n.onWheel(childEv))
        return true;
    return nodeBlocksHitDescent(store, id);
}

private bool deliverContextMenu(ref NodeStore store, NodeId id, float x, float y,
    float rootX, float rootY) @safe
{
    if (!id.valid || id.index >= store.length)
        return false;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return false;
    float lx = x, ly = y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    if (!pointInHitZone(n, lx, ly))
        return false;

    NodeId[128] stackKids;
    NodeId[] heapKids;
    size_t count;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        if (count < stackKids.length)
            stackKids[count++] = c;
        else
        {
            if (!heapKids.length)
                heapKids = stackKids[].dup;
            heapKids ~= c;
            count++;
        }
    }
    auto kids = heapKids.length ? heapKids : stackKids[0 .. count];
    foreach_reverse (c; kids)
    {
        if (deliverContextMenu(store, c, lx, ly, rootX, rootY))
            return true;
        ref Node child = store[c];
        float clx = lx, cly = ly;
        child.transform.inversePoint(clx, cly, child.x, child.y, child.w, child.h);
        if (child.hitTestMode != HitTestMode.ignore && pointInHitZone(child, clx, cly)
            && nodeBlocksHitDescent(store, c))
            return true;
    }
    if (n.onContextMenu !is null)
    {
        n.onContextMenu(rootX, rootY);
        return true;
    }
    return nodeBlocksHitDescent(store, id);
}

/// Depth-first hit of the deepest node that wants pointer / click input.
/// Blocking overlays absorb the hit even when they are not otherwise interactive.
NodeId hitInteractive(ref NodeStore store, NodeId id, float x, float y, PointerEvent ev) @safe
{
    if (!id.valid || id.index >= store.length)
        return NodeId.init;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return NodeId.init;
    float lx = x, ly = y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    const bool clippedOut = ((n.overflow == Overflow.clip || n.overflow == Overflow.hidden || n.clipContent)
            || n.kind == NodeKind.ScrollView)
        && !pointInHitZone(n, lx, ly);
    if (!clippedOut)
    {
        NodeId[128] stackKids;
        NodeId[] heapKids;
        size_t kidCount;
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        {
            if (kidCount < stackKids.length)
                stackKids[kidCount++] = c;
            else
            {
                if (!heapKids.length)
                    heapKids = stackKids[].dup;
                heapKids ~= c;
                kidCount++;
            }
        }
        auto kids = heapKids.length ? heapKids : stackKids[0 .. kidCount];
        foreach_reverse (c; kids)
        {
            auto hit = hitInteractive(store, c, lx, ly, ev);
            if (hit.valid)
                return hit;
            ref Node child = store[c];
            float clx = lx, cly = ly;
            child.transform.inversePoint(clx, cly, child.x, child.y, child.w, child.h);
            if (child.hitTestMode != HitTestMode.ignore && pointInHitZone(child, clx, cly)
                && nodeBlocksHitDescent(store, c))
                return c;
        }
    }

    float slop = 0;
    const touchLike = ev.kind == PointerKind.Touch || ev.kind == PointerKind.Pen;
    if (touchLike && (n.touchCaps & TouchCapability.TouchTarget) != 0)
        slop = defaultTouchSlop;

    if (!pointInHitZone(n, lx, ly, slop))
        return NodeId.init;

    if (nodeWantsPointer(n) || nodeBlocksHitDescent(store, id))
        return id;
    return NodeId.init;
}

/// Hit-test window chrome role under `(x, y)` for rimless window hosts (`WM_NCHITTEST`).
/// Interactive controls at any depth always resolve to `HitTestRole.client`.
HitTestRole hitTestWindowRole(ref NodeStore store, NodeId id, float x, float y) @safe
{
    bool hitInteractiveNode;
    return hitTestWindowRoleImpl(store, id, x, y, hitInteractiveNode);
}

private HitTestRole hitTestWindowRoleImpl(ref NodeStore store, NodeId id, float x, float y,
    out bool hitInteractiveNode) @safe
{
    hitInteractiveNode = false;
    if (!id.valid)
        return HitTestRole.client;
    ref Node n = store[id];
    if (n.hitTestMode == HitTestMode.ignore)
        return HitTestRole.client;
    float lx = x, ly = y;
    n.transform.inversePoint(lx, ly, n.x, n.y, n.w, n.h);
    if (!pointInHitZone(n, lx, ly))
        return HitTestRole.client;

    HitTestRole explicitRole = HitTestRole.client;
    NodeId lastChild;
    size_t kidCount;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        lastChild = c;
        kidCount++;
    }
    auto walk = lastChild;
    foreach (_; 0 .. kidCount)
    {
        ref Node cn = store[walk];
        float clx = lx, cly = ly;
        cn.transform.inversePoint(clx, cly, cn.x, cn.y, cn.w, cn.h);
        if (cn.hitTestMode != HitTestMode.ignore && pointInHitZone(cn, clx, cly))
        {
            bool childInteractive;
            const childRole = hitTestWindowRoleImpl(store, walk, lx, ly, childInteractive);
            if (childRole != HitTestRole.client)
                explicitRole = childRole;
            if (childInteractive)
                hitInteractiveNode = true;
            if (nodeBlocksHitDescent(store, walk))
            {
                hitInteractiveNode = true;
                break;
            }
        }
        NodeId prev;
        for (auto c = n.firstChild; c.valid && c != walk; c = store[c].nextSibling)
            prev = c;
        walk = prev;
    }
    if (explicitRole != HitTestRole.client)
        return explicitRole;

    if (nodeWantsPointer(n) || nodeBlocksHitDescent(store, id))
        hitInteractiveNode = true;

    if (hitInteractiveNode)
        return HitTestRole.client;
    return n.hitRole;
}

/// Legacy entry: uses a temporary router (no capture across calls). Prefer `App.pointer`.
bool dispatchPointer(ref NodeStore store, NodeId root, PointerEvent ev) @safe
{
    PointerRouter router;
    return router.dispatch(store, root, ev);
}

NodeId nextFocusable(ref NodeStore store, NodeId root, NodeId current, bool forward) @safe
{
    NodeId[128] order;
    size_t count;
    collectFocusable(store, root, order, count);
    if (!count)
        return NodeId.init;

    if (!current.valid)
        return forward ? order[0] : order[count - 1];

    sizediff_t idx = -1;
    foreach (i; 0 .. count)
        if (order[i].index == current.index)
        {
            idx = cast(sizediff_t) i;
            break;
        }
    if (idx < 0)
        return forward ? order[0] : order[count - 1];

    if (forward)
        return order[(idx + 1) % count];
    return order[(idx - 1 + count) % count];
}

private void collectFocusable(ref NodeStore store, NodeId id, ref NodeId[128] outBuf, ref size_t count) @safe
{
    if (!id.valid || count >= outBuf.length)
        return;
    ref Node n = store[id];
    if (n.tabFocus && (n.focusable || n.kind == NodeKind.Button || n.kind == NodeKind.TextField
            || n.kind == NodeKind.CheckBox))
        outBuf[count++] = id;
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        collectFocusable(store, c, outBuf, count);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;

    UiBuilder b;
    beginUi(b);
    scope (exit)
        endUi();

    int clicks;
    int moves;
    auto root = VStack(
        Button("Go").touchFriendly().onClick(() { clicks++; }),
        Button("Drag").touchCaps(TouchCapability.Drag | TouchCapability.Tap)
            .onPointer((PointerEvent ev) {
                if (ev.phase == PointerPhase.Move)
                    moves++;
            })
    ).spacing(8).padding(4).width(200).height(120);

    layoutTree(b.store, root.id, 200, 120);
    PointerRouter router;

    // Tap → click on Up
    float bx, by, bw, bh;
    bool found;
    foreach (ref n; b.store.nodes)
        if (n.kind == NodeKind.Button && n.text == "Go")
        {
            bx = n.x;
            by = n.y;
            bw = n.w;
            bh = n.h;
            found = true;
            break;
        }
    assert(found);
    assert(router.dispatch(b.store, root.id, touchDown(bx + bw / 2, by + bh / 2)));
    assert(clicks == 0); // click deferred to Up
    assert(router.dispatch(b.store, root.id, touchUp(bx + bw / 2, by + bh / 2)));
    assert(clicks == 1);

    // Drag: move past slop, no click
    found = false;
    foreach (ref n; b.store.nodes)
        if (n.kind == NodeKind.Button && n.text == "Drag")
        {
            bx = n.x;
            by = n.y;
            bw = n.w;
            bh = n.h;
            found = true;
            break;
        }
    assert(found);
    const cx = bx + bw / 2;
    const cy = by + bh / 2;
    assert(router.dispatch(b.store, root.id, touchDown(cx, cy, 2)));
    assert(router.dispatch(b.store, root.id, touchMove(cx + 20, cy + 20, 2)));
    assert(moves >= 1);
    assert(router.dispatch(b.store, root.id, touchUp(cx + 20, cy + 20, 2)));
    // Drag button has no onClick — clicks unchanged
    assert(clicks == 1);

    // Nested wrapper HStack inside a windowDragRegion titlebar must yield HitTestRole.client on clickable pill
    auto bar = HStack(
        Spacer().windowDragRegion(true).width(40).height(30).flexGrow(0),
        HStack(
            HStack(Text("Classic")).width(60).height(24).onClick(() { clicks++; })
        ).padding(2).height(28)
    ).width(200).height(36).windowDragRegion(true);
    layoutTree(b.store, bar.id, 200, 36);
    assert(hitTestWindowRole(b.store, bar.id, 15, 15) == HitTestRole.caption);
    assert(hitTestWindowRole(b.store, bar.id, 55, 15) == HitTestRole.client);

    // Mouse press and small move within button still triggers click on Up
    auto wideBtn = Button("Wide").width(120).height(30).onClick(() { clicks++; });
    layoutTree(b.store, wideBtn.id, 120, 30);
    assert(router.dispatch(b.store, wideBtn.id, mouseDown(10, 15)));
    assert(router.dispatch(b.store, wideBtn.id, mouseMove(24, 15, true)));
    assert(router.dispatch(b.store, wideBtn.id, mouseUp(24, 15)));
    assert(clicks == 2);

    // Focus key preservation across node-index reorder & clearing unkeyed stale focus
    PointerRouter fkRouter;
    UiBuilder fb;
    beginUi(fb);
    scope (exit)
        beginUi(b);
    auto navA = Button("A").focusKey("nav:a").width(80).height(24);
    auto navB = Button("B").focusKey("nav:b").width(80).height(24);
    auto root1 = VStack(navA, navB).width(200).height(100);
    layoutTree(fb.store, root1.id, 200, 100);
    assert(fkRouter.dispatch(fb.store, root1.id, mouseDown(10, 30))); // hits navB
    assert(fkRouter.focused == navB.id && fkRouter.focusedKey == "nav:b");

    // Rebuild with extra leading nodes shifting indices
    fb.store.clear();
    beginUi(fb);
    auto extra = Text("Page header").width(180).height(40);
    auto navA2 = Button("A").focusKey("nav:a").width(80).height(24);
    auto navB2 = Button("B").focusKey("nav:b").width(80).height(24);
    auto root2 = VStack(extra, navA2, navB2).width(200).height(120);
    layoutTree(fb.store, root2.id, 200, 120);
    fkRouter.restoreFocus(fb.store, root2.id);
    assert(fkRouter.focused == navB2.id);

    // Unkeyed focus must clear when rebuild puts a different control at the same index
    fb.store.clear();
    beginUi(fb);
    auto uA = Button("UA").width(80).height(24);
    auto uB = Button("UB").width(80).height(24);
    auto root3 = VStack(uA, uB).width(200).height(100);
    layoutTree(fb.store, root3.id, 200, 100);
    assert(fkRouter.dispatch(fb.store, root3.id, mouseDown(10, 10))); // hits uA (no focusKey)
    assert(fkRouter.focused.valid && !fkRouter.focusedKey.length);
    // Identical rebuild keeps unkeyed focus
    fkRouter.restoreFocus(fb.store, root3.id);
    assert(fkRouter.focused == uA.id);
    // Shifted/different control at same index clears stale focus cleanly
    fb.store.clear();
    beginUi(fb);
    auto uOther = Button("Tool status").width(80).height(24);
    auto uFiller = Button("UA").width(80).height(24);
    auto root4 = VStack(uOther, uFiller).width(200).height(100);
    layoutTree(fb.store, root4.id, 200, 100);
    fkRouter.restoreFocus(fb.store, root4.id);
    assert(!fkRouter.focused.valid);

    // Right-click must NEVER trigger onClick, and dispatchContextMenu hits deepest child then bubbles
    int leftClicks;
    int parentMenus;
    int childMenus;
    float menuX = -1, menuY = -1;
    UiBuilder cm;
    beginUi(cm);
    scope (exit)
        beginUi(b);
    auto cmChild = Button("Target").width(80).height(30)
        .onClick(() { leftClicks++; })
        .onContextMenu((float x, float y) { childMenus++; menuX = x; menuY = y; });
    auto cmSibling = Button("Plain").width(80).height(30).onClick(() { leftClicks++; });
    auto cmRoot = VStack(cmChild, cmSibling).spacing(6).width(200).height(120)
        .onContextMenu((float x, float y) { parentMenus++; menuX = x; menuY = y; });
    layoutTree(cm.store, cmRoot.id, 200, 120);
    PointerRouter cmRouter;
    assert(cmRouter.dispatch(cm.store, cmRoot.id, mouseDown(20, 10, PointerButton.Right)));
    assert(cmRouter.dispatch(cm.store, cmRoot.id, mouseUp(20, 10, PointerButton.Right)));
    assert(leftClicks == 0);
    assert(cmRouter.dispatchContextMenu(cm.store, cmRoot.id, 20, 10));
    assert(childMenus == 1 && parentMenus == 0 && menuX == 20 && menuY == 10);
    // Sibling has no onContextMenu, so it bubbles to cmRoot
    assert(cmRouter.dispatchContextMenu(cm.store, cmRoot.id, 20, 45));
    assert(parentMenus == 1 && menuX == 20 && menuY == 45);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;
    import dew.units : AlignItems, Length;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    // Overflowed buttons inside a clipped ScrollView must not steal hits from pinned siblings below.
    auto topNav = Button("Home").width(180).height(40);
    auto hiddenNav1 = Button("Hidden1").width(180).height(60);
    auto hiddenNav2 = Button("Hidden2").width(180).height(60);
    auto hiddenNav3 = Button("Hidden3").width(180).height(60);
    auto navList = VStack(topNav, hiddenNav1, hiddenNav2, hiddenNav3)
        .spacing(4)
        .width(Length.percent(100));
    auto sv = ScrollView(navList)
        .clipContent(true)
        .height(100)
        .width(Length.percent(100));
    auto pinnedSettings = Button("Settings").width(180).height(28);
    auto sidebar = VStack(sv, pinnedSettings)
        .spacing(4)
        .width(200)
        .height(200)
        .alignItems(AlignItems.Stretch);

    layoutTree(ui.store, sidebar.id, 200, 200);

    // Click inside ScrollView hits the visible child.
    auto hitInside = hitInteractive(ui.store, sidebar.id, 50, 20, mouseDown(50, 20));
    assert(hitInside == topNav.id);

    // Click on pinned Settings below the ScrollView hits Settings, not an overflowed hidden child.
    const sy = ui.store[pinnedSettings.id].y + ui.store[pinnedSettings.id].h * 0.5f;
    const sx = ui.store[pinnedSettings.id].x + ui.store[pinnedSettings.id].w * 0.5f;
    auto hitPinned = hitInteractive(ui.store, sidebar.id, sx, sy, mouseDown(sx, sy));
    assert(hitPinned == pinnedSettings.id);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    int editorTabs = 0;
    auto b1 = Button("One").width(80).height(28);
    auto skipped = Button("Skip").width(80).height(28).tabFocus(false);
    auto editor = TextField("").width(120).height(28).consumesTab(true)
        .onKey((KeyEvent ev) { if (ev.key == "Tab") editorTabs++; });
    auto b2 = Button("Two").width(80).height(28);
    auto root = VStack(b1, skipped, editor, b2).width(200).height(160);
    layoutTree(ui.store, root.id, 200, 160);

    PointerRouter router;
    // Mouse click sets focused WITHOUT focusVisible
    assert(router.dispatch(ui.store, root.id, mouseDown(10, 10)));
    assert(router.focused == b1.id);
    assert(!router.focusVisible);
    // Tab skips tabFocus(false) node and enables focusVisible
    assert(router.dispatchKey(ui.store, root.id, keyDown("Tab")));
    assert(router.focused == editor.id);
    assert(router.focusVisible);
    // Focused consumesTab(true) node consumes Tab without shifting focus
    assert(router.dispatchKey(ui.store, root.id, keyDown("Tab")));
    assert(router.focused == editor.id);
    assert(editorTabs == 1);
    // Clicking again clears focusVisible
    assert(router.dispatch(ui.store, root.id, mouseDown(10, 10)));
    assert(router.focused == b1.id);
    assert(!router.focusVisible);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;
    import dew.units : AlignItems;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    int underClicks;
    auto under = Button("Under").width(120).height(80).onClick(() { underClicks++; });
    auto overlay = Container().width(120).height(40).blockHitTest();
    auto root = VStack(under, overlay).overlayLastChild(true).width(120).height(80)
        .alignItems(AlignItems.Stretch);
    layoutTree(ui.store, root.id, 120, 80);

    const ox = ui.store[overlay.id].x + 8;
    const oy = ui.store[overlay.id].y + 8;
    auto hitPad = hitInteractive(ui.store, root.id, ox, oy, mouseDown(ox, oy));
    assert(hitPad == overlay.id);

    PointerRouter router;
    assert(router.dispatch(ui.store, root.id, mouseDown(ox, oy)));
    assert(router.dispatch(ui.store, root.id, mouseUp(ox, oy)));
    assert(underClicks == 0);

    const ux = ui.store[under.id].x + 8;
    const uy = ui.store[under.id].y + 8;
    auto hitUnder = hitInteractive(ui.store, root.id, ux, uy, mouseDown(ux, uy));
    assert(hitUnder == under.id);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;
    import dew.units : AlignItems;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto under = Button("Under").width(120).height(80);
    auto overlay = Container().width(120).height(40);
    auto root = VStack(under, overlay).overlayLastChild(true).width(120).height(80)
        .alignItems(AlignItems.Stretch);
    layoutTree(ui.store, root.id, 120, 80);

    const ox = ui.store[overlay.id].x + 10;
    const oy = ui.store[overlay.id].y + 10;
    auto hit = hitInteractive(ui.store, root.id, ox, oy, mouseDown(ox, oy));
    assert(hit == overlay.id);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto under = Button("Under").width(80).height(80);
    auto overlay = Container().width(80).height(80).blockHitTest()
        .onHitTest((float x, float y) {
            const dx = x - 40f;
            const dy = y - 40f;
            return dx * dx + dy * dy <= 20f * 20f;
        });
    auto root = Container(under, overlay).width(80).height(80);
    layoutTree(ui.store, root.id, 80, 80);

    auto hitCenter = hitInteractive(ui.store, root.id, 40, 40, mouseDown(40, 40));
    assert(hitCenter == overlay.id);
    auto hitCorner = hitInteractive(ui.store, root.id, 4, 4, mouseDown(4, 4));
    assert(hitCorner == under.id);
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;
    import dew.units : AlignItems;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto under = Button("Under").width(80).height(80);
    auto overlay = Container().width(80).height(40).ignoreHitTest();
    auto root = VStack(under, overlay).overlayLastChild(true).width(80).height(80)
        .alignItems(AlignItems.Stretch);
    layoutTree(ui.store, root.id, 80, 80);

    const ox = ui.store[overlay.id].x + 8;
    const oy = ui.store[overlay.id].y + 8;
    auto hit = hitInteractive(ui.store, root.id, ox, oy, mouseDown(ox, oy));
    assert(hit == under.id);
}
