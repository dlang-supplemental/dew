/// Single-pass flexbox / box-constraint layout over contiguous nodes.
module dew.layout;

import dew.cache : tlsTextWrapCache, TextWrapCache;
import dew.node;
import dew.units;
import std.algorithm : max, min;
import std.math : isNaN;

/// Optional host-provided text measure. Returns advance width in px.
alias TextMeasureFn = float function(const(char)[] text, float fontSize, bool bold) @safe @nogc nothrow;
/// Optional font-family-aware host text measure.
alias TextMeasureFontFn = float function(const(char)[] text, float fontSize, bool bold, const(char)[] fontFamily) @safe @nogc nothrow;

/// Default heuristic measure (monospace-ish). Replace via `setTextMeasure`.
TextMeasureFn textMeasure = &defaultTextMeasure;
TextMeasureFontFn textMeasureWithFont;

void setTextMeasure(TextMeasureFn fn) @safe @nogc nothrow
{
    textMeasure = fn is null ? &defaultTextMeasure : fn;
}

void setTextMeasureWithFont(TextMeasureFontFn fn) @safe @nogc nothrow
{
    textMeasureWithFont = fn;
}

float measureText(const(char)[] text, float fontSize, bool bold, const(char)[] fontFamily = null) @safe @nogc nothrow
{
    if (textMeasureWithFont !is null)
        return textMeasureWithFont(text, fontSize, bold, fontFamily);
    return textMeasure(text, fontSize, bold);
}

float defaultTextMeasure(const(char)[] text, float fontSize, bool bold) @safe @nogc pure nothrow
{
    const factor = bold ? 0.62f : 0.55f;
    return text.length * fontSize * factor;
}

/// Shift laid-out node and all descendants by `(dx, dy)` in place without re-running flexbox.
void shiftSubtree(ref NodeStore store, NodeId id, float dx, float dy) @safe @nogc nothrow
{
    if (!id.valid || id.index >= store.length)
        return;
    ref Node n = store[id];
    n.x += dx;
    n.y += dy;
    if (n._layoutValid)
    {
        n._cachedX += dx;
        n._cachedY += dy;
    }
    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        shiftSubtree(store, c, dx, dy);
}

/// Word-wrap `text` into lines fitting `maxWidth` px using the active text measure
/// (slice-based zero-split wrapping with single-line fast path & width-interval cache).
string[] wrapTextLines(const(char)[] text, float maxWidth, float fontSize, bool bold,
    const(char)[] fontFamily = null) @safe
{
    import std.string : strip;
    import std.utf : stride;

    if (!text.length)
        return [""];
    const limit = maxWidth > 20f ? maxWidth : 20f;
    const ikey = TextWrapCache.makeIntervalKey(text, fontSize, bold, fontFamily);
    if (auto ic = tlsTextWrapCache().getForWidth(ikey, limit))
        return ic.lines;
    const cacheKey = TextWrapCache.makeKey(text, fontSize, bold, fontFamily, limit);
    if (auto cached = tlsTextWrapCache().get(cacheKey))
        return cached.lines;

    // Single-line fast path: zero splitLines / split allocations.
    bool hasNewline = false;
    foreach (ch; text)
    {
        if (ch == '\n' || ch == '\r')
        {
            hasNewline = true;
            break;
        }
    }
    if (!hasNewline)
    {
        const fullW = measureText(text, fontSize, bold, fontFamily);
        if (fullW <= limit)
        {
            string[] single = [text.idup];
            tlsTextWrapCache().put(cacheKey, single, fullW, fullW, float.infinity);
            tlsTextWrapCache().putInterval(ikey, single, fullW, fullW, float.infinity);
            return single;
        }
    }

    string[] lines;
    float longestLineW = 0;
    float smallestOverflowW = float.infinity;

    void emitOverlong(const(char)[] token, ref const(char)[] cur, ref float curW)
    {
        size_t pos = 0;
        size_t chunkStart = 0;
        float chunkW = 0;
        while (pos < token.length)
        {
            const step = stride(token, pos);
            const nextPos = pos + step <= token.length ? pos + step : token.length;
            const cand = token[chunkStart .. nextPos];
            const candW = measureText(cand, fontSize, bold, fontFamily);
            if (pos > chunkStart && candW > limit)
            {
                if (chunkW > longestLineW)
                    longestLineW = chunkW;
                if (candW < smallestOverflowW)
                    smallestOverflowW = candW;
                lines ~= token[chunkStart .. pos].idup;
                chunkStart = pos;
                chunkW = measureText(token[chunkStart .. nextPos], fontSize, bold, fontFamily);
            }
            else
            {
                chunkW = candW;
            }
            pos = nextPos;
        }
        cur = token[chunkStart .. $];
        curW = chunkW;
    }

    size_t lineStart = 0;
    for (size_t i = 0; i <= text.length; )
    {
        if (i == text.length || text[i] == '\n' || text[i] == '\r')
        {
            auto para = text[lineStart .. i];
            if (para.strip.length == 0)
            {
                lines ~= "";
            }
            else
            {
                const(char)[] cur;
                size_t curStart = 0;
                float curW = 0;
                size_t p = 0;
                bool firstWord = true;
                while (p <= para.length)
                {
                    size_t wEnd = p;
                    while (wEnd < para.length && para[wEnd] != ' ')
                        wEnd++;
                    auto word = para[p .. wEnd];
                    if (firstWord)
                    {
                        firstWord = false;
                        const wW = word.length ? measureText(word, fontSize, bold, fontFamily) : 0;
                        if (word.length && wW > limit)
                        {
                            emitOverlong(word, cur, curW);
                            curStart = wEnd - cur.length;
                        }
                        else
                        {
                            cur = word;
                            curStart = p;
                            curW = wW;
                        }
                    }
                    else
                    {
                        const(char)[] cand = cur.length ? para[curStart .. wEnd] : word;
                        const candW = cur.length
                            ? measureText(cand, fontSize, bold, fontFamily)
                            : (word.length ? measureText(word, fontSize, bold, fontFamily) : 0);
                        if (cur.length && candW > limit)
                        {
                            if (curW > longestLineW)
                                longestLineW = curW;
                            if (candW < smallestOverflowW)
                                smallestOverflowW = candW;
                            lines ~= cur.idup;
                            const wW = word.length ? measureText(word, fontSize, bold, fontFamily) : 0;
                            if (word.length && wW > limit)
                            {
                                emitOverlong(word, cur, curW);
                                curStart = wEnd - cur.length;
                            }
                            else
                            {
                                cur = word;
                                curStart = p;
                                curW = wW;
                            }
                        }
                        else
                        {
                            if (!cur.length)
                                curStart = p;
                            cur = cand;
                            curW = candW;
                        }
                    }
                    if (wEnd == para.length)
                        break;
                    p = wEnd + 1;
                }
                if (curW > longestLineW)
                    longestLineW = curW;
                lines ~= cur.idup;
            }
            if (i < text.length && text[i] == '\r' && i + 1 < text.length && text[i + 1] == '\n')
                i += 2;
            else
                i++;
            lineStart = i;
        }
        else
        {
            i++;
        }
    }
    if (!lines.length)
        lines ~= "";
    if (smallestOverflowW < longestLineW)
        smallestOverflowW = longestLineW;
    tlsTextWrapCache().put(cacheKey, lines, longestLineW, longestLineW, smallestOverflowW);
    if (smallestOverflowW > longestLineW)
        tlsTextWrapCache().putInterval(ikey, lines, longestLineW, longestLineW, smallestOverflowW);
    return lines;
}

/// Layout `root` into the given viewport.
void layoutTree(ref NodeStore store, NodeId root, float viewportW, float viewportH) @safe
{
    if (!root.valid)
        return;
    layoutNode(store, root, 0, 0, viewportW, viewportH);
}

private void layoutNode(ref NodeStore store, NodeId id, float x, float y,
    float availW, float availH, bool forceW = false, bool forceH = false) @safe
{
    import std.math : fabs;

    ref Node n = store[id];
    float w = forceW ? availW : n.width.resolve(availW);
    float h = forceH ? availH : n.height.resolve(availH);

    if (isNaN(w))
        w = availW;
    if (!forceW)
    {
        const mw = n.minWidth.resolve(availW);
        if (!isNaN(mw))
            w = max(w, mw);
    }
    // Stretch assigns width with forceW; max-width still wins so a 100% child can stop growing.
    w = clampMaxSize(w, n.maxWidth, availW);
    if (isNaN(h))
        h = measureIntrinsicHeight(store, id, w);
    if (!forceH)
    {
        const mh = n.minHeight.resolve(availH);
        if (!isNaN(mh))
            h = max(h, mh);
    }
    h = clampMaxSize(h, n.maxHeight, availH);

    // O(1) subtree short-circuit: when resolved size & scroll offsets are unchanged,
    // shift children if only origin moved and skip full subtree relayout.
    if (!n.dirty && n._layoutValid
        && fabs(w - n._cachedW) < 0.01f
        && fabs(h - n._cachedH) < 0.01f
        && fabs(n.scrollX - n._cachedScrollX) < 0.01f
        && fabs(n.scrollY - n._cachedScrollY) < 0.01f)
    {
        const float dx = x - n._cachedX;
        const float dy = y - n._cachedY;
        n.x = x;
        n.y = y;
        n.w = w;
        n.h = h;
        if (fabs(dx) >= 0.01f || fabs(dy) >= 0.01f)
        {
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
                shiftSubtree(store, c, dx, dy);
        }
        n._cachedX = x;
        n._cachedY = y;
        return;
    }

    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.dirty = false;

    if (n.kind == NodeKind.VStack || n.kind == NodeKind.HStack
        || n.kind == NodeKind.Container || n.kind == NodeKind.ScrollView
        || n.kind == NodeKind.Canvas)
        layoutChildren(store, id, forceH);

    n._cachedX = n.x;
    n._cachedY = n.y;
    n._cachedW = n.w;
    n._cachedH = n.h;
    n._cachedScrollX = n.scrollX;
    n._cachedScrollY = n.scrollY;
    n._layoutValid = true;
}

private float collapsedGap(float prevEndMargin, float nextStartMargin, float stackSpacing) @safe @nogc pure nothrow
{
    return max(stackSpacing, max(prevEndMargin, nextStartMargin));
}

/// Apply min/max length caps. `auto` min/max leave `size` unchanged.
private float clampBoxSize(float size, Length minL, Length maxL, float avail) @safe @nogc nothrow
{
    const mn = minL.resolve(avail);
    if (!isNaN(mn))
        size = max(size, mn);
    const mx = maxL.resolve(avail);
    if (!isNaN(mx))
        size = min(size, mx);
    return size;
}

private float clampMaxSize(float size, Length maxL, float avail) @safe @nogc nothrow
{
    const mx = maxL.resolve(avail);
    if (!isNaN(mx))
        size = min(size, mx);
    return size;
}

private float measureIntrinsicHeight(ref NodeStore store, NodeId id, float width) @safe
{
    ref Node n = store[id];
    final switch (n.kind)
    {
    case NodeKind.Text:
        if (n.wrap && width > 0)
        {
            auto lines = wrapTextLines(n.text, width - n.padX * 2, n.fontSize, n.bold, n.fontFamily);
            const lineH = n.fontSize * (n.bold ? 1.4f : 1.3f);
            return lines.length * lineH + n.padY * 2;
        }
        return n.fontSize * (n.bold ? 1.4f : 1.25f) + n.padY * 2;
    case NodeKind.Button:
    case NodeKind.CheckBox:
        return n.fontSize * (n.bold ? 1.4f : 1.25f) + n.padY * 2;
    case NodeKind.TextField:
        if (n.multiline)
        {
            size_t lines = 1;
            foreach (ch; n.text)
                if (ch == '\n')
                    lines++;
            if (!n.text.length)
                lines = 3;
            return lines * n.fontSize * 1.35f + n.padY * 2;
        }
        return n.fontSize * (n.bold ? 1.4f : 1.25f) + n.padY * 2;
    case NodeKind.Icon:
        return n.iconSize + n.padY * 2;
    case NodeKind.Spacer:
        return 0;
    case NodeKind.MeshView:
        return 120;
    case NodeKind.Canvas:
        return 240;
    case NodeKind.Custom:
        return n.fontSize + n.padY * 2;
    case NodeKind.VStack:
    case NodeKind.Container:
        {
            const innerW = max(0.0f, width - n.padX * 2);
            float sumH = 0;
            size_t count = 0;
            float prevEndMargin = 0;
            NodeId lastChild;
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
                lastChild = c;
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            {
                if (n.overlayLastChild && c == lastChild && count > 0)
                    break;
                ref Node ch = store[c];
                if (count == 0)
                    sumH += ch.marginTop;
                else
                    sumH += collapsedGap(prevEndMargin, ch.marginTop, n.spacing);
                float h = ch.height.resolve(0);
                if (isNaN(h))
                {
                    float cw = ch.width.resolve(innerW);
                    if (isNaN(cw))
                        cw = max(0.0f, innerW - ch.marginLeft - ch.marginRight);
                    cw = clampBoxSize(cw, ch.minWidth, ch.maxWidth, innerW);
                    h = measureIntrinsicHeight(store, c, cw);
                }
                const mh = ch.minHeight.resolve(0);
                if (!isNaN(mh))
                    h = max(h, mh);
                sumH += h;
                prevEndMargin = ch.marginBottom;
                count++;
            }
            if (count > 0)
                sumH += prevEndMargin;
            return sumH + n.padY * 2;
        }
    case NodeKind.HStack:
        {
            const innerW = max(0.0f, width - n.padX * 2);
            if (n.flexWrap == FlexWrap.Wrap && innerW > 0)
            {
                float x = 0, y = 0, rowH = 0, totalH = 0;
                float prevRight = 0;
                float prevRowBottom = 0;
                bool firstRow = true;
                bool firstInRow = true;
                float curRowTop = 0;
                float curRowBottom = 0;
                for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
                {
                    ref Node ch = store[c];
                    float cw = ch.width.resolve(innerW);
                    if (isNaN(cw))
                        cw = measureMainAuto(store, c, Axis.Horizontal);
                    if (cw > innerW && ((ch.kind == NodeKind.Text && ch.wrap)
                        || ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container
                        || ch.kind == NodeKind.HStack))
                        cw = max(0.0f, innerW - ch.marginLeft - ch.marginRight);
                    cw = clampBoxSize(cw, ch.minWidth, ch.maxWidth, innerW);
                    float chh = ch.height.resolve(0);
                    if (isNaN(chh))
                        chh = measureIntrinsicHeight(store, c, cw);
                    const mh = ch.minHeight.resolve(0);
                    if (!isNaN(mh))
                        chh = max(chh, mh);
                    const float leadGap = firstInRow ? ch.marginLeft : collapsedGap(prevRight, ch.marginLeft, n.spacing);
                    if (!firstInRow && x + leadGap + cw + ch.marginRight > innerW)
                    {
                        y += (firstRow ? curRowTop : collapsedGap(prevRowBottom, curRowTop, n.spacing)) + rowH;
                        prevRowBottom = curRowBottom;
                        totalH = y + prevRowBottom;
                        firstRow = false;
                        x = ch.marginLeft + cw;
                        rowH = chh;
                        curRowTop = ch.marginTop;
                        curRowBottom = ch.marginBottom;
                        firstInRow = false;
                    }
                    else
                    {
                        x += leadGap + cw;
                        rowH = max(rowH, chh);
                        curRowTop = max(curRowTop, ch.marginTop);
                        curRowBottom = max(curRowBottom, ch.marginBottom);
                        firstInRow = false;
                    }
                    prevRight = ch.marginRight;
                    const float rowStartOffset = firstRow ? curRowTop : collapsedGap(prevRowBottom, curRowTop, n.spacing);
                    totalH = max(totalH, y + rowStartOffset + rowH + curRowBottom);
                }
                return totalH + n.padY * 2;
            }
            float maxH = 0;
            for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
            {
                ref Node ch = store[c];
                float chh = ch.height.resolve(0);
                if (isNaN(chh))
                {
                    float cw = ch.width.resolve(innerW);
                    if (isNaN(cw))
                    {
                        if (ch.flexGrow > 0)
                            cw = innerW;
                        else
                            cw = measureMainAuto(store, c, Axis.Horizontal);
                    }
                    cw = clampBoxSize(cw, ch.minWidth, ch.maxWidth, innerW);
                    chh = measureIntrinsicHeight(store, c, cw);
                }
                const mh = ch.minHeight.resolve(0);
                if (!isNaN(mh))
                    chh = max(chh, mh);
                maxH = max(maxH, chh + ch.marginTop + ch.marginBottom);
            }
            return maxH + n.padY * 2;
        }
    case NodeKind.ScrollView:
        return n.padY * 2;
    }
}

private void layoutChildren(ref NodeStore store, NodeId parent, bool forceH = false) @safe
{
    ref Node p = store[parent];
    const axis = p.kind == NodeKind.HStack ? Axis.Horizontal : Axis.Vertical;
    const innerX = p.x + p.padX;
    const innerY = p.y + p.padY;
    const innerW = max(0.0f, p.w - p.padX * 2);
    const innerH = max(0.0f, p.h - p.padY * 2);

    // Collect children (stack fast-path up to 128, heap fallback beyond)
    NodeId[128] stackBuf;
    NodeId[] heapBuf;
    size_t count;
    for (auto c = p.firstChild; c.valid; c = store[c].nextSibling)
    {
        if (count < stackBuf.length)
            stackBuf[count++] = c;
        else
        {
            if (heapBuf.length == 0)
                heapBuf = stackBuf[].dup;
            heapBuf ~= c;
            count++;
        }
    }
    if (!count)
        return;
    NodeId[] kids = heapBuf.length ? heapBuf : stackBuf[0 .. count];

    if (p.flexWrap == FlexWrap.Wrap && axis == Axis.Horizontal)
    {
        layoutWrappedRow(store, parent, kids, innerX, innerY, innerW, innerH, forceH);
        return;
    }

    const bool overlayLast = axis == Axis.Vertical && p.overlayLastChild && count >= 2;
    const size_t flowCount = overlayLast ? count - 1 : count;

    float totalFixed = 0;
    float totalGrow = 0;
    float[128] stackBase;
    float[] heapBase;
    if (count > stackBase.length)
        heapBase.length = count;
    float[] base = heapBase.length ? heapBase : stackBase[0 .. count];

    foreach (i; 0 .. flowCount)
    {
        ref Node ch = store[kids[i]];
        const float minMain = axis == Axis.Horizontal
            ? ch.minWidth.resolve(innerW)
            : ch.minHeight.resolve(innerH);
        float main = axis == Axis.Horizontal
            ? ch.width.resolve(innerW)
            : ch.height.resolve(innerH);
        if (isNaN(main))
        {
            if (axis == Axis.Horizontal && ch.flexGrow > 0)
                main = isNaN(minMain) ? 0 : minMain;
            else if (axis == Axis.Vertical && ch.flexGrow > 0 && ch.kind != NodeKind.ScrollView)
                main = isNaN(minMain) ? 0 : minMain;
            else if (axis == Axis.Vertical && ((ch.kind == NodeKind.Text && ch.wrap)
                || ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container
                || ch.kind == NodeKind.HStack))
            {
                float crossW = ch.width.resolve(innerW);
                if (isNaN(crossW))
                    crossW = innerW;
                crossW = clampBoxSize(crossW, ch.minWidth, ch.maxWidth, innerW);
                main = measureIntrinsicHeight(store, kids[i], crossW);
            }
            else
                main = measureMainAuto(store, kids[i], axis);
        }
        if (!isNaN(minMain))
            main = max(main, minMain);
        const float maxMain = axis == Axis.Horizontal
            ? ch.maxWidth.resolve(innerW)
            : ch.maxHeight.resolve(innerH);
        if (!isNaN(maxMain))
            main = min(main, maxMain);
        base[i] = main;
        totalFixed += main;
        totalGrow += ch.flexGrow;
    }

    float gaps = 0;
    foreach (i; 0 .. flowCount)
    {
        ref Node ch = store[kids[i]];
        const float startM = axis == Axis.Horizontal ? ch.marginLeft : ch.marginTop;
        if (i == 0)
            gaps += startM;
        else
        {
            ref Node prev = store[kids[i - 1]];
            const float prevEndM = axis == Axis.Horizontal ? prev.marginRight : prev.marginBottom;
            gaps += collapsedGap(prevEndM, startM, p.spacing);
        }
        if (i + 1 == flowCount)
            gaps += axis == Axis.Horizontal ? ch.marginRight : ch.marginBottom;
    }
    const mainSize = axis == Axis.Horizontal ? innerW : innerH;
    float free = mainSize - totalFixed - gaps;
    if (free < 0)
        free = 0;

    // Grow vs justify: flexGrow consumes free space first; else justify distributes it.
    float cursor = justifyStartOffset(p.justifyContent, free, count, totalGrow > 0);
    if (count > 0)
    {
        ref Node firstCh = store[kids[0]];
        cursor += axis == Axis.Horizontal ? firstCh.marginLeft : firstCh.marginTop;
    }
    float gapExtra = 0;
    if (totalGrow <= 0 && count > 1)
    {
        if (p.justifyContent == JustifyContent.SpaceBetween)
            gapExtra = free / (count - 1);
        else if (p.justifyContent == JustifyContent.SpaceAround)
            gapExtra = free / count;
    }

    float contentMain = flowCount > 0
        ? (axis == Axis.Horizontal ? store[kids[0]].marginLeft : store[kids[0]].marginTop)
        : 0;
    foreach (i; 0 .. flowCount)
    {
        ref Node ch = store[kids[i]];
        float main = base[i];
        if (totalGrow > 0 && ch.flexGrow > 0)
            main += free * (ch.flexGrow / totalGrow);
        const float grownMax = axis == Axis.Horizontal
            ? ch.maxWidth.resolve(innerW)
            : ch.maxHeight.resolve(innerH);
        if (!isNaN(grownMax))
            main = min(main, grownMax);

        const float crossStartM = axis == Axis.Horizontal ? ch.marginTop : ch.marginLeft;
        const float crossEndM = axis == Axis.Horizontal ? ch.marginBottom : ch.marginRight;
        float crossAvail = max(0.0f, (axis == Axis.Horizontal ? innerH : innerW) - crossStartM - crossEndM);
        float cross = axis == Axis.Horizontal
            ? ch.height.resolve(crossAvail)
            : ch.width.resolve(crossAvail);
        if (isNaN(cross))
        {
            if (ch.kind == NodeKind.Icon)
                cross = ch.iconSize + (axis == Axis.Horizontal ? ch.padY : ch.padX) * 2;
            else if (axis == Axis.Horizontal && ch.kind == NodeKind.Text && ch.wrap)
                cross = measureIntrinsicHeight(store, kids[i], main);
            else if (ch.kind == NodeKind.Text || ch.kind == NodeKind.Button
                || ch.kind == NodeKind.TextField || ch.kind == NodeKind.CheckBox)
                cross = axis == Axis.Horizontal
                    ? ch.fontSize * (ch.bold ? 1.4f : 1.25f) + ch.padY * 2
                    : measureMainAuto(store, kids[i], Axis.Horizontal);
            else if (axis == Axis.Horizontal && p.alignItems != AlignItems.Stretch
                && (ch.kind == NodeKind.HStack || ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container))
                cross = measureIntrinsicHeight(store, kids[i], main);
            else
                cross = crossAvail;
        }
        const float minCross = axis == Axis.Horizontal
            ? ch.minHeight.resolve(crossAvail)
            : ch.minWidth.resolve(crossAvail);
        if (!isNaN(minCross))
            cross = max(cross, minCross);
        const float maxCross = axis == Axis.Horizontal
            ? ch.maxHeight.resolve(crossAvail)
            : ch.maxWidth.resolve(crossAvail);
        if (!isNaN(maxCross))
            cross = min(cross, maxCross);

        float cx, cy, cw, chh;
        const scrollOffX = p.kind == NodeKind.ScrollView ? -p.scrollX : 0;
        const scrollOffY = p.kind == NodeKind.ScrollView ? -p.scrollY : 0;
        if (axis == Axis.Horizontal)
        {
            cx = innerX + cursor + scrollOffX;
            cw = main;
            chh = (p.alignItems == AlignItems.Stretch && isNaN(ch.height.resolve(crossAvail)))
                ? crossAvail : cross;
            if (!isNaN(minCross))
                chh = max(chh, minCross);
            if (!isNaN(maxCross))
                chh = min(chh, maxCross);
            cy = alignCross(innerY + crossStartM, crossAvail, chh, p.alignItems) + scrollOffY;
        }
        else
        {
            cy = innerY + cursor + scrollOffY;
            cw = (p.alignItems == AlignItems.Stretch && isNaN(ch.width.resolve(crossAvail)))
                ? crossAvail : cross;
            if (!isNaN(minCross))
                cw = max(cw, minCross);
            if (!isNaN(maxCross))
                cw = min(cw, maxCross);
            cx = alignCross(innerX + crossStartM, crossAvail, cw, p.alignItems) + scrollOffX;
            chh = main;
            // When a VStack has forced height and a single auto-height stretched child (e.g. equal-height card wrapper),
            // let that child stretch to the VStack's inner height (minus its own vertical margins).
            if (forceH && count == 1 && p.kind != NodeKind.ScrollView && p.alignItems == AlignItems.Stretch
                && ch.height.kind == Length.Kind.Auto
                && (ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container || ch.kind == NodeKind.HStack))
                chh = max(0.0f, innerH - ch.marginTop - ch.marginBottom);
        }

        const bool stretchSingleChild = axis == Axis.Vertical && forceH && count == 1
            && p.kind != NodeKind.ScrollView && p.alignItems == AlignItems.Stretch && ch.height.kind == Length.Kind.Auto;
        const forceChildH = (axis == Axis.Horizontal)
            ? (ch.height.kind != Length.Kind.Auto
                || (p.alignItems == AlignItems.Stretch && (p.height.kind != Length.Kind.Auto || forceH))
                || (ch.kind != NodeKind.VStack && ch.kind != NodeKind.Container && ch.kind != NodeKind.HStack))
            : (ch.height.kind != Length.Kind.Auto || ch.flexGrow > 0 || stretchSingleChild
                || (ch.kind != NodeKind.VStack && ch.kind != NodeKind.Container && ch.kind != NodeKind.HStack));
        layoutNode(store, kids[i], cx, cy, cw, chh, true, forceChildH);

        // Re-align child vertically inside fixed-height HStack when its actual laid-out height differs from the estimate.
        if (axis == Axis.Horizontal && (p.height.kind != Length.Kind.Auto || forceH)
            && (p.alignItems == AlignItems.Center || p.alignItems == AlignItems.End))
        {
            const desiredY = alignCross(innerY + crossStartM, crossAvail, store[kids[i]].h, p.alignItems) + scrollOffY;
            const dy = desiredY - store[kids[i]].y;
            if (dy > 0.25f || dy < -0.25f)
                shiftSubtree(store, kids[i], 0, dy);
        }

        // If a child VStack/Container expanded vertically during layout (e.g. wrapped text), use actual laid-out main size!
        const actualMain = axis == Axis.Horizontal ? store[kids[i]].w : store[kids[i]].h;
        float pairGap = 0;
        if (i + 1 < flowCount)
        {
            const float endM = axis == Axis.Horizontal ? store[kids[i]].marginRight : store[kids[i]].marginBottom;
            const float nextStartM = axis == Axis.Horizontal ? store[kids[i + 1]].marginLeft : store[kids[i + 1]].marginTop;
            pairGap = collapsedGap(endM, nextStartM, p.spacing);
        }
        else
        {
            pairGap = axis == Axis.Horizontal ? store[kids[i]].marginRight : store[kids[i]].marginBottom;
        }
        cursor += actualMain + pairGap + gapExtra;
        contentMain += actualMain + pairGap;
    }

    if (overlayLast)
    {
        const last = kids[count - 1];
        ref Node ch = store[last];
        float lastH = ch.height.resolve(innerH);
        if (isNaN(lastH))
        {
            float crossW = ch.width.resolve(innerW);
            if (isNaN(crossW))
                crossW = innerW;
            crossW = clampBoxSize(crossW, ch.minWidth, ch.maxWidth, innerW);
            lastH = measureIntrinsicHeight(store, last, crossW);
        }
        const mh = ch.minHeight.resolve(innerH);
        if (!isNaN(mh))
            lastH = max(lastH, mh);
        lastH = clampMaxSize(lastH, ch.maxHeight, innerH);
        float cross = ch.width.resolve(innerW);
        if (isNaN(cross))
            cross = p.alignItems == AlignItems.Stretch
                ? max(0.0f, innerW - ch.marginLeft - ch.marginRight)
                : measureMainAuto(store, last, Axis.Horizontal);
        cross = clampBoxSize(cross, ch.minWidth, ch.maxWidth, innerW);
        const cx = alignCross(innerX + ch.marginLeft, max(0.0f, innerW - ch.marginLeft - ch.marginRight),
            cross, p.alignItems);
        const cy = innerY + innerH - lastH - ch.marginBottom;
        layoutNode(store, last, cx, cy, cross, lastH, true, true);
    }

    // Grow and re-align children for auto-height HStack (covers wrapped text, nested stacks, Stretch/Center/End).
    if (axis == Axis.Horizontal && !forceH && p.height.kind == Length.Kind.Auto)
    {
        float maxChildH = 0;
        foreach (kid; kids)
            maxChildH = max(maxChildH, store[kid].h);
        p.h = maxChildH + p.padY * 2;
        const targetH = maxChildH;
        const scrollOffY = p.kind == NodeKind.ScrollView ? -p.scrollY : 0;
        foreach (kid; kids)
        {
            ref Node ch = store[kid];
            if (p.alignItems == AlignItems.Stretch)
            {
                if (ch.height.kind == Length.Kind.Auto && ch.h + 0.25f < targetH)
                    layoutNode(store, kid, ch.x, p.y + p.padY + scrollOffY, ch.w, targetH, true, true);
            }
            else
            {
                const desiredY = alignCross(p.y + p.padY, targetH, ch.h, p.alignItems) + scrollOffY;
                const dy = desiredY - ch.y;
                if (dy > 0.25f || dy < -0.25f)
                    shiftSubtree(store, kid, 0, dy);
            }
        }
    }
    else if (axis == Axis.Horizontal && p.alignItems == AlignItems.Stretch && p.height.kind == Length.Kind.Auto)
    {
        const targetH = innerH;
        foreach (kid; kids)
        {
            ref Node ch = store[kid];
            if (ch.height.kind == Length.Kind.Auto && ch.h + 0.25f < targetH)
                layoutNode(store, kid, ch.x, p.y + p.padY - (p.kind == NodeKind.ScrollView ? p.scrollY : 0),
                    ch.w, targetH, true, true);
        }
    }

    // Grow parent height for VStack/Container if it was auto (and not stretched/flex-constrained)
    if (axis == Axis.Vertical && !forceH && p.height.kind == Length.Kind.Auto)
    {
        p.h = contentMain + p.padY * 2;
    }
}

private void layoutWrappedRow(ref NodeStore store, NodeId parent, NodeId[] kids,
    float innerX, float innerY, float innerW, float innerH, bool forceH = false) @safe
{
    ref Node p = store[parent];
    float x = 0;
    float y = 0;
    float rowH = 0;
    float contentH = 0;
    float prevRight = 0;
    float prevRowBottom = 0;
    float curRowTop = 0;
    float curRowBottom = 0;
    bool firstRow = true;
    bool firstInRow = true;
    size_t rowStart = 0;

    void finalizeRow(size_t endIdx)
    {
        if (rowH <= 0)
            return;
        const float rowTopOffset = firstRow ? curRowTop : collapsedGap(prevRowBottom, curRowTop, p.spacing);
        const float rowBaseY = innerY + y + rowTopOffset - p.scrollY;
        foreach (j; rowStart .. endIdx)
        {
            ref Node rch = store[kids[j]];
            if (p.alignItems == AlignItems.Stretch)
            {
                if (rch.height.kind == Length.Kind.Auto && rch.h + 0.25f < rowH)
                    layoutNode(store, kids[j], rch.x, rowBaseY + rch.marginTop, rch.w, rowH, true, true);
            }
            else if (p.alignItems == AlignItems.Center || p.alignItems == AlignItems.End)
            {
                const desiredY = alignCross(rowBaseY, rowH, rch.h, p.alignItems);
                const dy = desiredY - rch.y;
                if (dy > 0.25f || dy < -0.25f)
                    shiftSubtree(store, kids[j], 0, dy);
            }
        }
    }

    foreach (idx, kid; kids)
    {
        ref Node ch = store[kid];
        float main = ch.width.resolve(innerW);
        if (isNaN(main))
            main = measureMainAuto(store, kid, Axis.Horizontal);
        if (main > innerW && innerW > 0 && ((ch.kind == NodeKind.Text && ch.wrap)
            || ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container
            || ch.kind == NodeKind.HStack))
            main = max(0.0f, innerW - ch.marginLeft - ch.marginRight);
        main = clampBoxSize(main, ch.minWidth, ch.maxWidth, innerW);
        float cross = ch.height.resolve(innerH);
        if (isNaN(cross))
            cross = ch.kind == NodeKind.Icon
                ? ch.iconSize + ch.padY * 2
                : (ch.kind == NodeKind.Text && ch.wrap
                    ? measureIntrinsicHeight(store, kid, main)
                    : ch.fontSize * ((ch.bold || (ch.reserveBoldWidth && !ch.wrap)) ? 1.4f : 1.25f) + ch.padY * 2);

        const float leadGap = firstInRow ? ch.marginLeft : collapsedGap(prevRight, ch.marginLeft, p.spacing);
        if (!firstInRow && x + leadGap + main + ch.marginRight > innerW)
        {
            finalizeRow(idx);
            const float rowTopOffset = firstRow ? curRowTop : collapsedGap(prevRowBottom, curRowTop, p.spacing);
            y += rowTopOffset + rowH;
            prevRowBottom = curRowBottom;
            firstRow = false;
            x = ch.marginLeft;
            rowH = 0;
            curRowTop = ch.marginTop;
            curRowBottom = ch.marginBottom;
            rowStart = idx;
            firstInRow = false;
        }
        else
        {
            x += leadGap;
            curRowTop = max(curRowTop, ch.marginTop);
            curRowBottom = max(curRowBottom, ch.marginBottom);
            firstInRow = false;
        }
        const float activeRowTopOffset = firstRow ? curRowTop : collapsedGap(prevRowBottom, curRowTop, p.spacing);
        const cx = innerX + x - p.scrollX;
        const cy = innerY + y + activeRowTopOffset - p.scrollY;
        const forceWrapH = ch.height.kind != Length.Kind.Auto
            || (ch.kind != NodeKind.VStack && ch.kind != NodeKind.Container
                && ch.kind != NodeKind.HStack && !(ch.kind == NodeKind.Text && ch.wrap));
        layoutNode(store, kid, cx, cy, main, cross, true, forceWrapH);
        x += store[kid].w;
        prevRight = ch.marginRight;
        rowH = max(rowH, store[kid].h);
        contentH = max(contentH, y + activeRowTopOffset + rowH + curRowBottom);
    }
    finalizeRow(kids.length);
    if (!forceH && p.height.kind == Length.Kind.Auto)
        p.h = contentH + p.padY * 2;
}

private float measureMainAuto(ref NodeStore store, NodeId id, Axis axis) @safe nothrow
{
    ref Node ch = store[id];
    float res = 0;
    if (ch.kind == NodeKind.Text || ch.kind == NodeKind.Button
        || ch.kind == NodeKind.TextField || ch.kind == NodeKind.CheckBox)
    {
        if (axis == Axis.Horizontal)
        {
            auto label = ch.text.length ? ch.text : ch.placeholder;
            if (ch.kind == NodeKind.CheckBox)
                res = measureText(label, ch.fontSize, ch.bold, ch.fontFamily) + ch.padX * 2 + ch.fontSize + 8;
            else
            {
                // Buttons reserve the heavier of regular and bold so a later weight
                // change (selected paint, accent vs bordered) cannot reflow neighbors.
                // Same idea as Fluent Tab.reserveSelectedTabSpace: measure the
                // current label in both weights; a new label is measured again.
                const reserve = ch.kind == NodeKind.Button
                    || (ch.reserveBoldWidth && !ch.wrap);
                const tw = reserve
                    ? max(measureText(label, ch.fontSize, false, ch.fontFamily),
                        measureText(label, ch.fontSize, true, ch.fontFamily))
                    : measureText(label, ch.fontSize, ch.bold, ch.fontFamily);
                res = tw + ch.padX * 2
                    + (ch.kind == NodeKind.Button || ch.kind == NodeKind.TextField ? 16 : 0);
            }
        }
        else if (ch.kind == NodeKind.TextField && ch.multiline)
        {
            size_t lines = 1;
            foreach (c; ch.text)
                if (c == '\n')
                    lines++;
            if (!ch.text.length)
                lines = 3;
            res = lines * ch.fontSize * 1.35f + ch.padY * 2;
        }
        else
            res = ch.fontSize * ((ch.bold || (ch.reserveBoldWidth && !ch.wrap)) ? 1.4f : 1.25f) + ch.padY * 2;
    }
    else if (ch.kind == NodeKind.Icon)
        res = ch.iconSize + (axis == Axis.Horizontal ? ch.padX : ch.padY) * 2;
    else if (ch.kind == NodeKind.Spacer)
        res = 0;
    else if (ch.kind == NodeKind.MeshView)
        res = axis == Axis.Horizontal ? 160 : 120;
    else if (ch.kind == NodeKind.Canvas)
        res = axis == Axis.Horizontal ? 320 : 240;
    else if (ch.kind == NodeKind.ScrollView)
        res = 0;
    else if (ch.kind == NodeKind.HStack || ch.kind == NodeKind.VStack || ch.kind == NodeKind.Container)
    {
        const childAxis = ch.kind == NodeKind.HStack ? Axis.Horizontal : Axis.Vertical;
        const pad = axis == Axis.Horizontal ? ch.padX : ch.padY;
        float sum = 0;
        float maxVal = 0;
        size_t count;
        float prevEndM = 0;
        for (auto c = ch.firstChild; c.valid; c = store[c].nextSibling)
        {
            ref Node cn = store[c];
            float v = axis == Axis.Horizontal
                ? cn.width.resolve(0)
                : cn.height.resolve(0);
            if (isNaN(v))
                v = measureMainAuto(store, c, axis);
            const float startM = axis == Axis.Horizontal ? cn.marginLeft : cn.marginTop;
            const float endM = axis == Axis.Horizontal ? cn.marginRight : cn.marginBottom;
            if (count == 0)
                sum += startM;
            else
                sum += collapsedGap(prevEndM, startM, ch.spacing);
            sum += v;
            prevEndM = endM;
            maxVal = max(maxVal, v + startM + endM);
            count++;
        }
        if (count > 0)
            sum += prevEndM;
        if (axis == childAxis)
            res = sum + pad * 2;
        else
            res = maxVal + pad * 2;
    }
    const float minAuto = axis == Axis.Horizontal ? ch.minWidth.resolve(0) : ch.minHeight.resolve(0);
    if (!isNaN(minAuto))
        res = max(res, minAuto);
    const float maxAuto = axis == Axis.Horizontal ? ch.maxWidth.resolve(0) : ch.maxHeight.resolve(0);
    if (!isNaN(maxAuto))
        res = min(res, maxAuto);
    return res;
}

private float justifyStartOffset(JustifyContent j, float free, size_t count, bool growing) @safe @nogc pure nothrow
{
    if (growing || free <= 0 || count == 0)
        return 0;
    final switch (j)
    {
    case JustifyContent.Start:
    case JustifyContent.SpaceBetween:
        return 0;
    case JustifyContent.Center:
        return free * 0.5f;
    case JustifyContent.End:
        return free;
    case JustifyContent.SpaceAround:
        return count ? free / (count * 2) : 0;
    }
}

private float alignCross(float origin, float avail, float size, AlignItems a) @safe @nogc pure nothrow
{
    final switch (a)
    {
    case AlignItems.Start:
    case AlignItems.Stretch:
        return origin;
    case AlignItems.Center:
        return origin + (avail - size) * 0.5f;
    case AlignItems.End:
        return origin + avail - size;
    }
}

unittest
{
    NodeStore store;
    Node rootN;
    rootN.kind = NodeKind.VStack;
    rootN.padding = 10;
    rootN.spacing = 4;
    auto root = store.alloc(rootN);
    Node t;
    t.kind = NodeKind.Text;
    t.text = "Hi";
    t.fontSize = 20;
    store.appendChild(root, store.alloc(t));
    Node b;
    b.kind = NodeKind.Button;
    b.text = "Go";
    b.fontSize = 14;
    auto bid = store.alloc(b);
    store.appendChild(root, bid);

    layoutTree(store, root, 200, 200);
    assert(store[bid].h > 10 && store[bid].h < 40);
    assert(store[bid].y > store[root].y);
}

unittest
{
    // JustifyContent.Center on HStack
    NodeStore store;
    Node row;
    row.kind = NodeKind.HStack;
    row.width = Length.px(200);
    row.height = Length.px(40);
    row.justifyContent = JustifyContent.Center;
    row.spacing = 0;
    auto root = store.alloc(row);
    Node a;
    a.kind = NodeKind.Button;
    a.text = "A";
    a.fontSize = 14;
    a.width = Length.px(40);
    a.height = Length.px(20);
    auto aid = store.alloc(a);
    store.appendChild(root, aid);
    layoutTree(store, root, 200, 40);
    // Centered 40px button in 200 → x ≈ 80
    assert(store[aid].x > 70 && store[aid].x < 90);
}

unittest
{
    // Multi-pass resize must not overwrite percent/auto constraints in NodeStore.
    NodeStore store;
    Node rootN;
    rootN.kind = NodeKind.VStack;
    rootN.width = Length.percent(100);
    rootN.height = Length.percent(100);
    rootN.padding = 12;
    rootN.spacing = 8;
    auto root = store.alloc(rootN);

    Node cardN;
    cardN.kind = NodeKind.VStack;
    cardN.width = Length.percent(100);
    cardN.padding = 8;
    auto card = store.alloc(cardN);

    Node txtN;
    txtN.kind = NodeKind.Text;
    txtN.text = "Alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu.";
    txtN.fontSize = 14;
    txtN.wrap = true;
    txtN.width = Length.percent(100);
    auto txt = store.alloc(txtN);

    store.appendChild(card, txt);
    store.appendChild(root, card);

    layoutTree(store, root, 900, 600);
    const wideCardW = store[card].w;
    const wideCardH = store[card].h;

    layoutTree(store, root, 260, 600);
    const narrowCardW = store[card].w;
    const narrowCardH = store[card].h;
    assert(narrowCardW < wideCardW);
    assert(narrowCardH > wideCardH);

    layoutTree(store, root, 900, 600);
    assert(store[card].w == wideCardW);
    assert(store[card].h == wideCardH);
}

unittest
{
    // A stretched VStack inside a fixed-height HStack must not expand past HStack bounds.
    NodeStore store;
    Node rowN;
    rowN.kind = NodeKind.HStack;
    rowN.width = Length.px(500);
    rowN.height = Length.px(100);
    rowN.alignItems = AlignItems.Stretch;
    auto row = store.alloc(rowN);

    Node colN;
    colN.kind = NodeKind.VStack;
    colN.width = Length.px(200);
    colN.spacing = 4;
    auto col = store.alloc(colN);

    foreach (_; 0 .. 10)
    {
        Node b;
        b.kind = NodeKind.Button;
        b.text = "Row";
        b.height = Length.px(24);
        store.appendChild(col, store.alloc(b));
    }
    store.appendChild(row, col);

    layoutTree(store, row, 500, 100);
    assert(store[col].h == 100);
}

unittest
{
    // minWidth / minHeight are enforced even with flexGrow(1) in a cramped container
    NodeStore store;
    Node rowN;
    rowN.kind = NodeKind.HStack;
    rowN.width = Length.px(200);
    rowN.height = Length.px(40);
    rowN.spacing = 6;
    auto row = store.alloc(rowN);

    Node b1, b2, b3;
    b1.kind = NodeKind.Button; b1.flexGrow = 1; b1.minWidth = Length.px(105); b1.height = Length.px(28);
    b2.kind = NodeKind.Button; b2.flexGrow = 1; b2.minWidth = Length.px(80); b2.height = Length.px(28);
    b3.kind = NodeKind.Button; b3.flexGrow = 1; b3.minWidth = Length.px(80); b3.height = Length.px(28);
    auto id1 = store.alloc(b1);
    auto id2 = store.alloc(b2);
    auto id3 = store.alloc(b3);
    store.appendChild(row, id1);
    store.appendChild(row, id2);
    store.appendChild(row, id3);

    layoutTree(store, row, 200, 40);
    assert(store[id1].w >= 105f);
    assert(store[id2].w >= 80f);
    assert(store[id3].w >= 80f);
}

unittest
{
    // Button boxes keep the bold measure even when the live bold flag flips.
    NodeStore store;
    Node rowN;
    rowN.kind = NodeKind.HStack;
    auto row = store.alloc(rowN);

    Node regularN, boldN;
    regularN.kind = NodeKind.Button;
    regularN.text = "Secondary";
    regularN.fontSize = 13;
    regularN.bold = false;
    boldN = regularN;
    boldN.bold = true;
    auto idR = store.alloc(regularN);
    auto idB = store.alloc(boldN);
    store.appendChild(row, idR);
    store.appendChild(row, idB);
    layoutTree(store, row, 800, 40);
    assert(store[idR].w == store[idB].w);
}

unittest
{
    import dew.dsl;
    import dew.inspect : auditLayout, LayoutIssueKind;
    import dew.display_list : DisplayList;
    import dew.paint_pass : paintTree;

    UiBuilder ui;
    beginUi(ui);
    scope (exit) endUi();

    // 1. VStack(headerWithWrappedText, ScrollView.flexGrow(1)) at 760x520 must NEVER overflow bottom
    auto header = VStack(
        Text("Appearance").fontSize(20).bold(),
        Text("Color theme, UI zoom scaling, scrollbar behavior, and layout inspector overlay controls.").fontSize(12).wrap(true).width(Length.percent(100))
    ).spacing(6).padding(24).width(Length.percent(100)).alignItems(AlignItems.Stretch);
    auto sv = ScrollView(Text("Body").fontSize(13)).flexGrow(1).width(Length.percent(100));
    auto root = VStack(header, sv).width(Length.percent(100)).height(Length.percent(100)).alignItems(AlignItems.Stretch);
    layoutTree(ui.store, root.id, 495, 520);
    assert(ui.store[sv.id].y + ui.store[sv.id].h <= 520.5f);

    // 2. Wrapped Text inside HStack expands HStack height & pushes sibling below
    ui.beginFrame();
    auto longTxt = Text("AaBbCc 0123 — Crisp subpixel typography & icon stroke preview line").fontSize(13).wrap(true).flexGrow(1);
    auto hrow = HStack(Text("IC").width(40), longTxt).spacing(8).padding(8).width(Length.percent(100)).alignItems(AlignItems.Center);
    auto after = Text("Sibling below").fontSize(13);
    auto card = VStack(hrow, after).spacing(8).padding(8).width(220);
    layoutTree(ui.store, card.id, 220, 400);
    assert(ui.store[after.id].y >= ui.store[hrow.id].y + ui.store[hrow.id].h - 0.1f);
    assert(ui.store[hrow.id].h > 30f);

    // 3. FlowBox wraps buttons onto multiple rows inside VStack and pushes sibling down with 0 overflow
    ui.beginFrame();
    auto fb = FlowBox(
        Button("Zoom Out (-)").paddingXY(10, 5).height(28),
        Button("Reset (100%)").paddingXY(10, 5).height(28),
        Button("Zoom In (+)").paddingXY(10, 5).height(28),
        Button("Toggle Layout Inspector (F12)").paddingXY(10, 5).height(28)
    ).spacing(8);
    auto tail = Text("Below FlowBox").fontSize(13);
    auto wrapCard = VStack(fb, tail).spacing(8).padding(12).width(320).alignItems(AlignItems.Stretch);
    layoutTree(ui.store, wrapCard.id, 320, 400);
    assert(ui.store[fb.id].h > 50f);
    assert(ui.store[tail.id].y >= ui.store[fb.id].y + ui.store[fb.id].h - 0.1f);
    DisplayList dl;
    paintTree(ui.store, wrapCard.id, dl);
    auto issues = auditLayout(ui.store, wrapCard.id, dl);
    foreach (ref iss; issues)
        assert(iss.kind != LayoutIssueKind.childOverflowParent && iss.kind != LayoutIssueKind.textOverflowBottom, iss.detail);

    // 4. Overflow.clip sets clipContent cleanly
    ui.beginFrame();
    auto clipped = Container().overflow(Overflow.clip);
    assert(ui.store[clipped.id].overflow == Overflow.clip && ui.store[clipped.id].clipContent);

    // 5. ScrollView with a single auto-height VStack child preserves natural content height for scrolling
    ui.beginFrame();
    auto content = VStack(
        Container().height(200),
        Container().height(200),
        Container().height(200)
    ).spacing(10).width(Length.percent(100));
    auto svTall = ScrollView(content).flexGrow(1).width(Length.percent(100)).alignItems(AlignItems.Stretch);
    auto frameTall = VStack(svTall).width(400).height(300).alignItems(AlignItems.Stretch);
    layoutTree(ui.store, frameTall.id, 400, 300);
    assert(ui.store[svTall.id].h <= 301.0f);
    assert(ui.store[content.id].h >= 619.0f);

    // 6. Flex-height HStack constrains stretched sidebar with ScrollView + pinned button and keeps footer on screen
    ui.beginFrame();
    Widget[] navKids;
    foreach (_; 0 .. 17)
        navKids ~= Button("NavItem").height(28).width(Length.percent(100));
    auto navList = VStack(navKids).spacing(2).width(Length.percent(100));
    auto navScroll = ScrollView(navList).flexGrow(1).clipContent(true).width(Length.percent(100)).alignItems(AlignItems.Stretch);
    auto pinnedBtn = Button("Settings").height(28).width(Length.percent(100));
    auto sidebar = VStack(navScroll, pinnedBtn)
        .spacing(4)
        .width(228)
        .height(Length.percent(100))
        .clipContent(true)
        .alignItems(AlignItems.Stretch);
    auto mainPane = VStack(Container().height(100)).flexGrow(1).height(Length.percent(100));
    auto body = HStack(sidebar, mainPane).flexGrow(1).clipContent(true).alignItems(AlignItems.Stretch).width(Length.percent(100));
    auto topBar = Container().height(48).width(Length.percent(100));
    auto footer = Container().height(32).width(Length.percent(100));
    auto shell = VStack(topBar, body, footer).width(720).height(480).alignItems(AlignItems.Stretch);
    layoutTree(ui.store, shell.id, 720, 480);

    assert(ui.store[footer.id].y == 448.0f);
    assert(ui.store[footer.id].y + ui.store[footer.id].h <= 480.5f);
    assert(ui.store[sidebar.id].h <= 400.5f);
    assert(ui.store[pinnedBtn.id].y + ui.store[pinnedBtn.id].h <= ui.store[footer.id].y + 0.5f);
    assert(ui.store[navScroll.id].h > 0.0f);
    assert(ui.store[navList.id].h > ui.store[navScroll.id].h);
}

unittest
{
    import dew.dsl;
    import dew.icon : IconGlyph;
    import std.math : fabs;

    static immutable IconGlyph dummyIcon = IconGlyph("dummy", 24f, []);
    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto ic = Icon(&dummyIcon, 20).width(20).height(20);
    auto title = Text("Pathman").fontSize(14).bold(true);
    auto badgeLbl = Text("v0.5.1").fontSize(11);
    auto badge = HStack(badgeLbl).paddingXY(10, 4).alignItems(AlignItems.Center);
    auto btn = HStack(Icon(&dummyIcon, 16).width(16).height(16))
        .width(30).height(30).padding(7).alignItems(AlignItems.Center).justifyContent(JustifyContent.Center);

    auto bar = HStack(ic, title, badge, Spacer(), btn)
        .spacing(6)
        .paddingXY(10, 6)
        .width(Length.percent(100))
        .height(44)
        .alignItems(AlignItems.Center);

    layoutTree(ui.store, bar.id, 800, 600);

    foreach (kid; [ic.id, title.id, badge.id, btn.id])
    {
        const n = ui.store[kid];
        const cy = n.y + n.h * 0.5f;
        assert(fabs(cy - 22.0f) <= 0.5f, "Expected HStack child vertically centered at y=22.0");
    }
}

unittest
{
    import dew.dsl;
    import std.math : fabs;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    // Vertical margin collapsing: max(12, 8) == 12 (not additive 20)
    auto a = Container().height(20).marginBottom(12);
    auto b = Container().height(20).marginTop(8);
    auto col = VStack(a, b).spacing(0).width(200);
    layoutTree(ui.store, col.id, 200, 200);
    assert(fabs((ui.store[b.id].y - (ui.store[a.id].y + ui.store[a.id].h)) - 12.0f) < 0.01f);
    assert(fabs(ui.store[col.id].h - 52.0f) < 0.01f);

    // stack spacing acts as a floor when margins are smaller
    ui.beginFrame();
    auto a2 = Container().height(20).marginBottom(4);
    auto b2 = Container().height(20).marginTop(4);
    auto col2 = VStack(a2, b2).spacing(8).width(200);
    layoutTree(ui.store, col2.id, 200, 200);
    assert(fabs((ui.store[b2.id].y - (ui.store[a2.id].y + ui.store[a2.id].h)) - 8.0f) < 0.01f);

    // Horizontal margin collapsing: max(6, 10) == 10 (not additive 16)
    ui.beginFrame();
    auto h1 = Container().width(40).height(20).marginRight(6);
    auto h2 = Container().width(40).height(20).marginLeft(10);
    auto row = HStack(h1, h2).spacing(0).height(40);
    layoutTree(ui.store, row.id, 200, 40);
    assert(fabs((ui.store[h2.id].x - (ui.store[h1.id].x + ui.store[h1.id].w)) - 10.0f) < 0.01f);

    // 3-row wrapped HStack intrinsic height matches layoutWrappedRow (no ScrollView overflow)
    ui.beginFrame();
    auto w1 = Container().width(110).height(24).marginXY(0, 4);
    auto w2 = Container().width(110).height(24).marginXY(0, 4);
    auto w3 = Container().width(110).height(24).marginXY(0, 4);
    auto wrapBar = HStack(w1, w2, w3).spacing(6).flexWrap(FlexWrap.Wrap).width(Length.percent(100));
    auto scroll = ScrollView(Container().height(50)).flexGrow(1).minHeight(0).width(Length.percent(100));
    auto col3 = VStack(wrapBar, scroll).spacing(0).width(150).height(200);
    layoutTree(ui.store, col3.id, 150, 200);
    // Expected 3 rows: top(4)+24 + gap(6)+24 + gap(6)+24 + bottom(4) = 92
    assert(fabs(ui.store[wrapBar.id].h - 92.0f) < 0.1f);
    assert(ui.store[scroll.id].y + ui.store[scroll.id].h <= ui.store[col3.id].y + ui.store[col3.id].h + 0.1f);
}

unittest
{
    import dew.dsl;
    import std.math : fabs;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto body = Container().flexGrow(1).minHeight(0).width(Length.percent(100));
    auto chin = Container().height(40).width(Length.percent(100));
    auto col = VStack(body, chin).overlayLastChild(true).width(120).height(200).alignItems(AlignItems.Stretch);
    layoutTree(ui.store, col.id, 120, 200);
    assert(fabs(ui.store[body.id].h - 200.0f) < 0.5f);
    assert(fabs(ui.store[chin.id].y - 160.0f) < 0.5f);
    assert(fabs(ui.store[chin.id].h - 40.0f) < 0.5f);
    assert(ui.store[body.id].y + ui.store[body.id].h > ui.store[chin.id].y + 0.5f);
}

unittest
{
    import dew.dsl;
    import std.math : fabs;

    UiBuilder ui;
    beginUi(ui);
    scope (exit)
        endUi();

    auto col = VStack(
        Container().width(Length.percent(100)).maxWidth(640).height(40)
    ).width(1000).height(80).alignItems(AlignItems.Center);
    layoutTree(ui.store, col.id, 1000, 80);
    auto kid = ui.store[col.id].firstChild;
    assert(kid.valid);
    assert(fabs(ui.store[kid].w - 640.0f) < 0.5f);
    assert(fabs(ui.store[kid].x - 180.0f) < 0.5f);

    ui.beginFrame();
    auto narrow = VStack(
        Container().width(Length.percent(100)).maxWidth(640).height(40)
    ).width(400).height(80).alignItems(AlignItems.Center);
    layoutTree(ui.store, narrow.id, 400, 80);
    auto nkid = ui.store[narrow.id].firstChild;
    assert(nkid.valid);
    assert(fabs(ui.store[nkid].w - 400.0f) < 0.5f);
    assert(fabs(ui.store[nkid].x) < 0.5f);
}
