/// Lower laid-out nodes into a display list.
module dew.paint_pass;

import dew.units : Overflow;
import dew.color : ColorSpace, GamutMapping;
import dew.node;
import dew.background : paintBackground;
import dew.display_list;
import dew.icon;
import dew.layout : wrapTextLines;

private struct PaintClipRect
{
    bool active;
    float x0, y0, x1, y1;

    PaintClipRect intersect(float nx, float ny, float nw, float nh) const @safe @nogc pure nothrow
    {
        const rx1 = nx + nw;
        const ry1 = ny + nh;
        if (!active)
            return PaintClipRect(true, nx, ny, rx1, ry1);
        const ix0 = nx > x0 ? nx : x0;
        const iy0 = ny > y0 ? ny : y0;
        const ix1 = rx1 < x1 ? rx1 : x1;
        const iy1 = ry1 < y1 ? ry1 : y1;
        return PaintClipRect(true, ix0, iy0, ix1, iy1);
    }

    bool outside(float nx, float ny, float nw, float nh) const @safe @nogc pure nothrow
    {
        if (!active)
            return false;
        return (ny + nh < y0) || (ny > y1) || (nx + nw < x0) || (nx > x1);
    }
}

/// Emit draw commands for the subtree at `root`.
void paintTree(ref NodeStore store, NodeId root, ref DisplayList list) @safe
{
    if (!root.valid)
        return;
    paintNode(store, root, list, PaintClipRect.init);
}

private bool isContainerKind(NodeKind k) @safe @nogc pure nothrow
{
    return k == NodeKind.VStack || k == NodeKind.HStack || k == NodeKind.Container
        || k == NodeKind.ScrollView || k == NodeKind.Canvas || k == NodeKind.Custom;
}

private void paintNode(ref NodeStore store, NodeId id, ref DisplayList list, PaintClipRect clipRect) @safe
{
    ref Node n = store[id];
    const hasOpacity = n.opacity < 0.999f;
    if (n.opacity <= 0.001f)
        return;
    const hasTransform = !n.transform.isIdentity();
    if (!hasTransform && clipRect.outside(n.x, n.y, n.w, n.h))
        return;
    const hasColorCtx = n.colorSpace != ColorSpace.inherit || n.gamutMapping != GamutMapping.inherit;
    if (hasColorCtx)
        list.pushColorContext(n.colorSpace, n.gamutMapping);
    if (hasOpacity)
        list.pushOpacity(n.opacity);
    if (hasTransform)
        list.pushTransform(n.transform, n.x, n.y, n.w, n.h);
    const bool wantsClip = (n.overflow == Overflow.clip || n.overflow == Overflow.hidden || n.clipContent)
        || n.kind == NodeKind.ScrollView;
    const bool clipChildren = wantsClip && isContainerKind(n.kind);
    const bool clipLeafText = (n.overflow == Overflow.clip || n.overflow == Overflow.hidden || n.clipContent)
        && n.w > 0 && n.h > 0;
    const childClip = clipChildren
        ? (hasTransform ? PaintClipRect.init : clipRect.intersect(n.x, n.y, n.w, n.h))
        : (hasTransform ? PaintClipRect.init : clipRect);

    final switch (n.kind)
    {
    case NodeKind.VStack:
    case NodeKind.HStack:
    case NodeKind.Container:
    case NodeKind.ScrollView:
    case NodeKind.Spacer:
    case NodeKind.Custom:
        if (n.hasBackground && !n.background.empty())
            paintBackground(list, n.x, n.y, n.w, n.h, 0, n.background);
        else if (n.hasWideBgColor)
            list.fillRectWide(n.x, n.y, n.w, n.h, n.wideBgColor);
        else if (n.fillBackground)
            list.fillRect(n.x, n.y, n.w, n.h, n.bgColor);
        break;
    case NodeKind.Icon:
        if (n.icon !is null)
        {
            IconPalette pal;
            emitIcon(list, n.icon, n.x + n.padX, n.y + n.padY,
                n.w - n.padX * 2, n.h - n.padY * 2, pal);
        }
        break;
    case NodeKind.Canvas:
        list.fillRect(n.x, n.y, n.w, n.h,
            n.fillBackground ? n.bgColor : ColorRgba.rgb(252, 250, 240));
        list.strokeRect(n.x, n.y, n.w, n.h, ColorRgba.rgb(180, 170, 140));
        if (n.showGrid)
        {
            enum float step = 24;
            for (float gx = n.x + step; gx < n.x + n.w; gx += step)
                list.fillRect(gx, n.y, 1, n.h, ColorRgba.rgba(200, 190, 160, 80));
            for (float gy = n.y + step; gy < n.y + n.h; gy += step)
                list.fillRect(n.x, gy, n.w, 1, ColorRgba.rgba(200, 190, 160, 80));
        }
        break;
    case NodeKind.MeshView:
        if (n.meshPixels.length && n.meshSrcW && n.meshSrcH)
            list.imageBlit(n.x, n.y, n.w, n.h, n.meshSrcW, n.meshSrcH, n.meshPixels, n.imageAlpha,
                n.imageFit, n.imageAlignX, n.imageAlignY, n.imageTileScale, 0.0f, n.imageColorSpace);
        else
            list.fillRect(n.x, n.y, n.w, n.h, ColorRgba.rgb(20, 26, 40));
        break;
    case NodeKind.Text:
        if (clipLeafText)
            list.clipPush(n.x, n.y, n.w, n.h + 2f);
        if (n.wrap && n.w > 0)
        {
            auto lines = wrapTextLines(n.text, n.w - n.padX * 2, n.fontSize, n.bold, n.fontFamily);
            const lineH = n.fontSize * (n.bold ? 1.4f : 1.3f);
            float ly = n.y + n.padY + n.fontSize;
            foreach (line; lines)
            {
                list.textRun(n.x + n.padX, ly, n.fontSize, n.bold, line,
                    ColorRgba.rgb(30, 30, 30), n.fontFamily);
                ly += lineH;
            }
        }
        else
        {
            list.textRun(n.x + n.padX, n.y + n.padY + n.fontSize,
                n.fontSize, n.bold, n.text, ColorRgba.rgb(30, 30, 30), n.fontFamily);
        }
        if (clipLeafText)
            list.clipPop();
        break;
    case NodeKind.Button:
        list.fillRoundedRect(n.x, n.y, n.w, n.h, 6, ColorRgba.rgb(45, 110, 200));
        list.strokeRect(n.x, n.y, n.w, n.h, ColorRgba.rgb(30, 80, 160));
        if (clipLeafText)
            list.clipPush(n.x, n.y, n.w, n.h);
        list.textRun(n.x + n.padX + 8, n.y + n.h * 0.5f + n.fontSize * 0.35f,
            n.fontSize, true, n.text, ColorRgba.rgb(255, 255, 255), n.fontFamily);
        if (clipLeafText)
            list.clipPop();
        break;
    case NodeKind.TextField:
        list.fillRect(n.x, n.y, n.w, n.h,
            n.fillBackground ? n.bgColor : ColorRgba.rgb(250, 250, 252));
        list.strokeRect(n.x, n.y, n.w, n.h, ColorRgba.rgb(120, 120, 130));
        if (clipLeafText)
            list.clipPush(n.x, n.y, n.w, n.h);
        auto shown = n.text.length ? n.text : n.placeholder;
        auto col = n.text.length ? ColorRgba.rgb(20, 20, 24) : ColorRgba.rgb(140, 140, 150);
        if (n.password && n.text.length)
        {
            list.fillRect(n.x + n.padX + 6, n.y + n.h * 0.45f,
                min(n.w - n.padX * 2 - 12, n.text.length * n.fontSize * 0.4f),
                n.fontSize * 0.2f, col);
        }
        else if (n.multiline)
        {
            float ly = n.y + n.padY + n.fontSize;
            size_t start = 0;
            foreach (i, ch; shown)
            {
                if (ch == '\n' || i + 1 == shown.length)
                {
                    const end = (ch == '\n') ? i : i + 1;
                    auto line = shown[start .. end];
                    if (line.length && line[$ - 1] == '\r')
                        line = line[0 .. $ - 1];
                    list.textRun(n.x + n.padX + 6, ly, n.fontSize, n.bold, line, col, n.fontFamily);
                    ly += n.fontSize * 1.35f;
                    start = i + 1;
                }
            }
            if (!shown.length)
                list.textRun(n.x + n.padX + 6, n.y + n.padY + n.fontSize,
                    n.fontSize, false, n.placeholder, ColorRgba.rgb(140, 140, 150), n.fontFamily);
        }
        else
        {
            list.textRun(n.x + n.padX + 6, n.y + n.h * 0.5f + n.fontSize * 0.35f,
                n.fontSize, n.bold, shown, col, n.fontFamily);
        }
        if (clipLeafText)
            list.clipPop();
        break;
    case NodeKind.CheckBox:
        const box = n.fontSize;
        const bx = n.x + n.padX;
        const by = n.y + (n.h - box) * 0.5f;
        list.strokeRect(bx, by, box, box, ColorRgba.rgb(60, 60, 70));
        if (n.checked)
        {
            list.pathBegin();
            list.pathMoveTo(bx + box * 0.2f, by + box * 0.55f);
            list.pathLineTo(bx + box * 0.42f, by + box * 0.75f);
            list.pathLineTo(bx + box * 0.82f, by + box * 0.28f);
            list.pathStroke(2, ColorRgba.rgb(45, 110, 200));
        }
        if (clipLeafText)
            list.clipPush(n.x, n.y, n.w, n.h + 2f);
        list.textRun(n.x + n.padX + box + 8, n.y + n.h * 0.5f + n.fontSize * 0.35f,
            n.fontSize, false, n.text, ColorRgba.rgb(30, 30, 30), n.fontFamily);
        if (clipLeafText)
            list.clipPop();
        break;
    }

    if (clipChildren)
        list.clipPush(n.x, n.y, n.w, n.h);
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        paintNode(store, c, list, childClip);
    if (clipChildren)
        list.clipPop();
    if (hasTransform)
        list.popTransform();
    if (hasOpacity)
        list.popOpacity();
    if (hasColorCtx)
        list.popColorContext();
}

private float min(float a, float b) @safe @nogc pure nothrow
{
    return a < b ? a : b;
}
