/// Automated layout audit, scene-tree dump, and live visual inspector overlay.
module dew.inspect;

import dew.node;
import dew.display_list;
import dew.layout : measureText, wrapTextLines;
import dew.units : Length, Overflow;
import std.algorithm : max, min;
import std.conv : to;
import std.format : format;

enum LayoutIssueKind : ubyte
{
    textOverflowRight,
    textOverflowBottom,
    childOverflowParent,
    zeroSizedVisible,
    tightHorizontalPadding,
}

struct LayoutIssue
{
    LayoutIssueKind kind;
    NodeId node;
    NodeKind nodeKind;
    string text;
    float x = 0, y = 0, w = 0, h = 0;
    float overflowPx = 0;
    string detail;
}

struct AuditOptions
{
    float tolerancePx = 1.0f;
    float minButtonPadPx = 4.0f;
    float minBadgePadPx = 4.0f;
    bool checkParentOverflow = true;
}

/// Inspect laid-out `NodeStore` and `DisplayList` for text clipping, tight padding, and parent overflow.
LayoutIssue[] auditLayout(ref NodeStore store, NodeId root, const ref DisplayList list,
    AuditOptions opts = AuditOptions.init) @safe
{
    LayoutIssue[] issues;
    if (!root.valid || root.index >= store.length)
        return issues;

    auditNode(store, root, false, opts, issues);
    auditTextRunsAgainstEnclosingBoxes(store, list, opts, issues);
    return issues;
}

private void auditNode(ref NodeStore store, NodeId id, bool clippedAncestor,
    const ref AuditOptions opts, ref LayoutIssue[] issues) @safe
{
    ref Node n = store[id];
    const string lbl = n.text.length ? n.text.idup : "";

    if (n.kind == NodeKind.Button && n.text.length)
    {
        if (n.w <= 0 || n.h <= 0)
        {
            issues ~= LayoutIssue(LayoutIssueKind.zeroSizedVisible, id, n.kind, lbl, n.x, n.y, n.w, n.h, 0,
                "Button has zero dimension");
        }
        else
        {
            const tw = measureText(n.text, n.fontSize, n.bold, n.fontFamily);
            const avail = n.w - n.padX * 2;
            if (tw > n.w + opts.tolerancePx)
            {
                issues ~= LayoutIssue(LayoutIssueKind.textOverflowRight, id, n.kind, lbl, n.x, n.y, n.w, n.h,
                    tw - n.w, format("Button text %.1fpx exceeds button width %.1fpx", tw, n.w));
            }
            else if (tw + opts.minButtonPadPx * 2 > n.w + opts.tolerancePx && avail < tw)
            {
                issues ~= LayoutIssue(LayoutIssueKind.tightHorizontalPadding, id, n.kind, lbl, n.x, n.y, n.w, n.h,
                    (tw + opts.minButtonPadPx * 2) - n.w,
                    format("Button text %.1fpx has tight padding inside %.1fpx", tw, n.w));
            }
        }
    }
    else if (n.kind == NodeKind.Text && n.text.length)
    {
        if (n.w <= 0 || n.h <= 0)
        {
            issues ~= LayoutIssue(LayoutIssueKind.zeroSizedVisible, id, n.kind, lbl, n.x, n.y, n.w, n.h, 0,
                "Text has zero dimension");
        }
        else if (!n.wrap)
        {
            const tw = measureText(n.text, n.fontSize, n.bold, n.fontFamily);
            if (tw > n.w - n.padX * 2 + opts.tolerancePx)
            {
                issues ~= LayoutIssue(LayoutIssueKind.textOverflowRight, id, n.kind, lbl, n.x, n.y, n.w, n.h,
                    tw - (n.w - n.padX * 2),
                    format("Text %.1fpx exceeds box inner width %.1fpx", tw, n.w - n.padX * 2));
            }
        }
        else
        {
            auto lines = wrapTextLines(n.text, n.w - n.padX * 2, n.fontSize, n.bold, n.fontFamily);
            const lineH = n.fontSize * (n.bold ? 1.4f : 1.3f);
            const needH = lines.length * lineH + n.padY * 2;
            if (needH > n.h + opts.tolerancePx)
            {
                issues ~= LayoutIssue(LayoutIssueKind.textOverflowBottom, id, n.kind, lbl, n.x, n.y, n.w, n.h,
                    needH - n.h, format("Wrapped text %.1fpx exceeds height %.1fpx", needH, n.h));
            }
        }
    }
    else if (n.kind == NodeKind.Icon && (n.w <= 0 || n.h <= 0))
    {
        issues ~= LayoutIssue(LayoutIssueKind.zeroSizedVisible, id, n.kind, lbl, n.x, n.y, n.w, n.h, 0,
            "Icon has zero dimension");
    }

    const isScroll = n.kind == NodeKind.ScrollView;
    const isVisibleOptOut = n.overflow == Overflow.visible;
    const childClipped = clippedAncestor || (!isVisibleOptOut && n.clipContent) || isScroll;

    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
    {
        ref Node cn = store[c];
        if (opts.checkParentOverflow && !isVisibleOptOut && n.w > 0 && cn.w > 0)
        {
            if (cn.x + cn.w > n.x + n.w + opts.tolerancePx)
            {
                issues ~= LayoutIssue(LayoutIssueKind.childOverflowParent, c, cn.kind,
                    cn.text.length ? cn.text.idup : "", cn.x, cn.y, cn.w, cn.h,
                    (cn.x + cn.w) - (n.x + n.w),
                    format("Child right %.1f exceeds parent right %.1f", cn.x + cn.w, n.x + n.w));
            }
        }
        if (opts.checkParentOverflow && !isVisibleOptOut && !isScroll && n.h > 0 && cn.h > 0)
        {
            if (cn.y + cn.h > n.y + n.h + opts.tolerancePx)
            {
                issues ~= LayoutIssue(LayoutIssueKind.childOverflowParent, c, cn.kind,
                    cn.text.length ? cn.text.idup : "", cn.x, cn.y, cn.w, cn.h,
                    (cn.y + cn.h) - (n.y + n.h),
                    format("Child bottom %.1f exceeds parent bottom %.1f", cn.y + cn.h, n.y + n.h));
            }
        }
        auditNode(store, c, childClipped, opts, issues);
    }
}

private void auditTextRunsAgainstEnclosingBoxes(ref NodeStore store, const ref DisplayList list,
    const ref AuditOptions opts, ref LayoutIssue[] issues) @safe
{
    // Also detect any emitted TextRun inside a Button that spills past that Button's right edge
    // (catches unscaled/bold mismatch even when node metrics appeared ok).
    foreach (i, ref n; store.nodes)
    {
        if (n.kind != NodeKind.Button || !n.text.length || n.w <= 0)
            continue;
        foreach (ref cmd; list.cmds)
        {
            if (cmd.op != DrawOp.TextRun || cmd.text != n.text)
                continue;
            // Match approximate position inside this button
            if (cmd.x >= n.x - 2 && cmd.x <= n.x + n.w + 2 && cmd.y >= n.y && cmd.y <= n.y + n.h + 4)
            {
                const tw = measureText(cmd.text, cmd.fontSize, cmd.bold, cmd.fontFamily);
                if (cmd.x + tw > n.x + n.w - 1.0f + opts.tolerancePx)
                {
                    // Avoid duplicate if node already flagged
                    bool dup;
                    foreach (ref ex; issues)
                        if (ex.node.index == i && ex.kind == LayoutIssueKind.textOverflowRight)
                        {
                            dup = true;
                            break;
                        }
                    if (!dup)
                        issues ~= LayoutIssue(LayoutIssueKind.textOverflowRight, NodeId(cast(uint) i),
                            n.kind, n.text.idup, n.x, n.y, n.w, n.h,
                            (cmd.x + tw) - (n.x + n.w),
                            format("Button TextRun right %.1f exceeds button right %.1f (bold=%s)",
                                cmd.x + tw, n.x + n.w, cmd.bold));
                }
                break;
            }
        }
    }
}

/// Human-readable scene tree dump with laid-out coordinates and sizes.
string dumpTree(ref NodeStore store, NodeId root) @safe
{
    import std.array : appender;

    auto buf = appender!string();
    void walk(NodeId id, int depth)
    {
        if (!id.valid || id.index >= store.length)
            return;
        ref Node n = store[id];
        foreach (_; 0 .. depth)
            buf ~= "  ";
        buf ~= format("#%u %s (%.1f, %.1f, %.1fx%.1f) pad=(%.0f,%.0f) fs=%.0f%s",
            id.index, to!string(n.kind), n.x, n.y, n.w, n.h, n.padX, n.padY, n.fontSize,
            n.bold ? " bold" : "");
        if (n.anchorId.length)
            buf ~= " @" ~ n.anchorId;
        if (n.text.length)
            buf ~= " \"" ~ n.text ~ "\"";
        buf ~= "\n";
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            walk(c, depth + 1);
    }
    walk(root, 0);
    return buf.data;
}

/// JSON scene tree dump for external DevTools / AI agent inspection.
string dumpTreeJson(ref NodeStore store, NodeId root) @safe
{
    import std.array : appender;

    auto buf = appender!string();
    void esc(const(char)[] s)
    {
        buf ~= '"';
        foreach (char c; s)
        {
            if (c == '"')
                buf ~= `\"`;
            else if (c == '\\')
                buf ~= `\\`;
            else if (c == '\n')
                buf ~= `\n`;
            else if (c == '\r')
                buf ~= `\r`;
            else
                buf ~= c;
        }
        buf ~= '"';
    }
    void walk(NodeId id)
    {
        if (!id.valid || id.index >= store.length)
        {
            buf ~= "null";
            return;
        }
        ref Node n = store[id];
        buf ~= format(`{"id":%u,"kind":`, id.index);
        esc(to!string(n.kind));
        buf ~= format(`,"x":%.2f,"y":%.2f,"w":%.2f,"h":%.2f,"padX":%.2f,"padY":%.2f,"fontSize":%.2f,"bold":%s`,
            n.x, n.y, n.w, n.h, n.padX, n.padY, n.fontSize, n.bold ? "true" : "false");
        if (n.anchorId.length)
        {
            buf ~= `,"anchorId":`;
            esc(n.anchorId);
        }
        if (n.text.length)
        {
            buf ~= `,"text":`;
            esc(n.text);
        }
        buf ~= `,"children":[`;
        bool first = true;
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        {
            if (!first)
                buf ~= ',';
            first = false;
            walk(c);
        }
        buf ~= "]}";
    }
    walk(root);
    return buf.data;
}

/// Draw box-model outlines, hovered node info, and red markers around `issues`.
void paintInspectorOverlay(ref NodeStore store, NodeId root, ref DisplayList list,
    NodeId hovered, const(LayoutIssue)[] issues) @safe nothrow
{
    if (!root.valid)
        return;

    void walkOutlines(NodeId id) @safe nothrow
    {
        if (!id.valid || id.index >= store.length)
            return;
        ref Node n = store[id];
        if (n.w > 0 && n.h > 0)
        {
            const col = (n.kind == NodeKind.Button || n.kind == NodeKind.TextField || n.kind == NodeKind.CheckBox)
                ? ColorRgba.rgba(59, 130, 246, 90)
                : ColorRgba.rgba(148, 163, 184, 45);
            list.strokeRect(n.x, n.y, n.w, n.h, col, 1);
        }
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            walkOutlines(c);
    }
    walkOutlines(root);

    foreach (ref iss; issues)
    {
        if (iss.w > 0 && iss.h > 0)
        {
            list.fillRect(iss.x, iss.y, iss.w, iss.h, ColorRgba.rgba(239, 68, 68, 40));
            list.strokeRect(iss.x, iss.y, iss.w, iss.h, ColorRgba.rgb(220, 38, 38), 2);
        }
    }

    if (hovered.valid && hovered.index < store.length)
    {
        ref Node hn = store[hovered];
        list.fillRect(hn.x, hn.y, hn.w, hn.h, ColorRgba.rgba(34, 211, 238, 35));
        list.strokeRect(hn.x, hn.y, hn.w, hn.h, ColorRgba.rgb(6, 182, 212), 2);
        // Compact HUD banner at top-left
        list.fillRoundedRect(8, 8, 420, 26, 6, ColorRgba.rgba(15, 23, 42, 225));
        try
        {
            const summary = format("INSPECT #%u %s  %.0fx%.0f @ (%.0f,%.0f)  issues:%s",
                hovered.index, to!string(hn.kind), hn.w, hn.h, hn.x, hn.y, issues.length);
            list.textRun(16, 25, 11, true, summary, ColorRgba.rgb(248, 250, 252));
        }
        catch (Exception)
        {
        }
    }
    else
    {
        list.fillRoundedRect(8, 8, 280, 26, 6, ColorRgba.rgba(15, 23, 42, 225));
        try
        {
            const summary = format("INSPECTOR ON (F12) · issues: %s", issues.length);
            list.textRun(16, 25, 11, true, summary,
                issues.length ? ColorRgba.rgb(252, 165, 165) : ColorRgba.rgb(134, 239, 172));
        }
        catch (Exception)
        {
        }
    }
}

unittest
{
    import dew.dsl;
    import dew.layout : layoutTree;
    import dew.paint_pass : paintTree;

    UiBuilder b;
    beginUi(b);
    scope (exit)
        endUi();

    // Undersized button whose label overflows 40px width
    auto badRoot = VStack(
        Button("Very Long Overflowing Label").width(40).height(28)
    ).width(200).height(100);
    layoutTree(b.store, badRoot.id, 200, 100);
    DisplayList dl;
    paintTree(b.store, badRoot.id, dl);
    auto issues = auditLayout(b.store, badRoot.id, dl);
    assert(issues.length >= 1);

    // Properly auto-sized button passes with 0 issues
    b.beginFrame();
    dl.clear();
    auto goodRoot = VStack(
        Button("Apply Changes").paddingXY(10, 5)
    ).padding(12).width(300).height(100);
    layoutTree(b.store, goodRoot.id, 300, 100);
    paintTree(b.store, goodRoot.id, dl);
    auto cleanIssues = auditLayout(b.store, goodRoot.id, dl);
    assert(cleanIssues.length == 0);

    // Default containers use Overflow.auto_ (no ClipPush so focus rings/borders aren't severed);
    // explicit Overflow.clip / Overflow.hidden opts in to clipping.
    b.beginFrame();
    dl.clear();
    auto autoBox = VStack(Button("Inside").width(80).height(28)).width(200).height(100);
    layoutTree(b.store, autoBox.id, 200, 100);
    paintTree(b.store, autoBox.id, dl);
    foreach (ref cmd; dl.cmds)
        assert(cmd.op != DrawOp.ClipPush);

    b.beginFrame();
    dl.clear();
    auto clippedBox = VStack(Button("Inside").width(80).height(28)).width(200).height(100).overflow(Overflow.clip);
    layoutTree(b.store, clippedBox.id, 200, 100);
    paintTree(b.store, clippedBox.id, dl);
    size_t clipPushes = 0;
    size_t clipPops = 0;
    foreach (ref cmd; dl.cmds)
    {
        if (cmd.op == DrawOp.ClipPush) clipPushes++;
        if (cmd.op == DrawOp.ClipPop) clipPops++;
    }
    assert(clipPushes >= 1 && clipPushes == clipPops);

    b.beginFrame();
    dl.clear();
    auto visBox = VStack(Button("Inside").width(80).height(28).overflow(Overflow.visible))
        .width(200).height(100).overflow(Overflow.visible);
    layoutTree(b.store, visBox.id, 200, 100);
    paintTree(b.store, visBox.id, dl);
    foreach (ref cmd; dl.cmds)
        assert(cmd.op != DrawOp.ClipPush);

    // auditLayout catches horizontal childOverflowParent inside a clipped Card inside a ScrollView
    b.beginFrame();
    dl.clear();
    auto scrollCard = ScrollView(
        VStack(
            Button("Wide").width(260).height(28)
        ).width(160).height(60)
    ).width(200).height(120);
    layoutTree(b.store, scrollCard.id, 200, 120);
    paintTree(b.store, scrollCard.id, dl);
    auto scIssues = auditLayout(b.store, scrollCard.id, dl);
    bool foundOverflow = false;
    foreach (ref iss; scIssues)
        if (iss.kind == LayoutIssueKind.childOverflowParent)
            foundOverflow = true;
    assert(foundOverflow);
}
