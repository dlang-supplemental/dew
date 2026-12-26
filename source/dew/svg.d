/// Pure-D SVG path & shape parser producing themed `IconGlyph` values.
module dew.svg;

import dew.icon;
import dew.display_list : ColorRgba;
import std.math : acos, atan2, ceil, cos, fabs, sin, sqrt, PI;

/// Parse an SVG XML document (e.g. Lucide icon or custom vector mark) into an `IconGlyph`.
/// Supports `<svg viewBox>`, `<path d=...>`, `<circle>`, `<rect>`, `<line>`, `<polyline>`,
/// `<polygon>`, `<ellipse>`, `<g>`, fill/stroke/stroke-width/stroke-linecap/color slots.
immutable(IconGlyph) parseSvgIcon(string svgXml, string name = "svg-icon",
    IconColorSlot defaultSlot = IconColorSlot.fg) @trusted
{
    float vb = 24f;
    // Extract viewBox="minx miny w h"
    const vbStr = extractAttr(svgXml, "viewBox");
    if (vbStr.length)
    {
        float[4] nums;
        size_t n = 0;
        size_t pos = 0;
        while (pos < vbStr.length && n < 4)
        {
            if (parseFloatToken(vbStr, pos, nums[n]))
                n++;
            else
                break;
        }
        if (n >= 4 && nums[2] > 0 && nums[3] > 0)
            vb = nums[2] > nums[3] ? nums[2] : nums[3];
    }

    IconLayer[] layers;
    SvgPaint[] paints;
    paints ~= SvgPaint.init;
    // Parse element tags sequentially. Root `<svg>` and `<g>` paint is inherited.
    size_t i = 0;
    while (i < svgXml.length)
    {
        if (svgXml[i] != '<')
        {
            i++;
            continue;
        }
        auto closeIdx = findTagEnd(svgXml, i + 1);
        if (closeIdx == size_t.max)
            break;
        auto tag = svgXml[i + 1 .. closeIdx];
        i = closeIdx + 1;
        if (!tag.length || tag[0] == '?' || tag[0] == '!')
            continue;
        if (tag[0] == '/')
        {
            auto closed = readTagName(tag[1 .. $]);
            if ((closed == "svg" || closed == "g") && paints.length > 1)
                paints.length = paints.length - 1;
            continue;
        }

        auto tagName = readTagName(tag);
        if (tagName == "defs" || tagName == "title")
            continue;
        if (tagName == "svg" || tagName == "g")
        {
            auto next = paints[$ - 1];
            applySvgPaint(next, tag);
            const selfClosing = tag.length && tag[$ - 1] == '/';
            if (!selfClosing)
                paints ~= next;
            else
                paints[$ - 1] = next;
            continue;
        }

        auto paint = paints[$ - 1];
        applySvgPaint(paint, tag);

        IconLayer layer;
        layer.slot = defaultSlot;
        layer.strokeWidth = paint.strokeWidth;
        layer.roundCap = paint.roundCap;

        const strokeAttr = paint.stroke;
        const fillAttr = paint.fill;
        if (fillAttr.length && fillAttr != "none" && (strokeAttr.length == 0 || strokeAttr == "none"))
        {
            layer.fill = true;
            if (fillAttr != "currentColor")
            {
                ColorRgba custom;
                if (parseHexColor(fillAttr, custom))
                {
                    layer.slot = IconColorSlot.custom;
                    layer.customColor = custom;
                }
            }
        }
        else if (strokeAttr.length && strokeAttr != "none" && strokeAttr != "currentColor")
        {
            ColorRgba custom;
            if (parseHexColor(strokeAttr, custom))
            {
                layer.slot = IconColorSlot.custom;
                layer.customColor = custom;
            }
        }

        IconPrim[] prims;
        if (tagName == "path")
        {
            auto d = extractAttr(tag, "d");
            if (d.length)
                prims = parseSvgPath(d);
        }
        else if (tagName == "circle")
        {
            const cx = attrFloat(tag, "cx", 0);
            const cy = attrFloat(tag, "cy", 0);
            const r = attrFloat(tag, "r", 0);
            if (r > 0)
                prims ~= IconPrim.circle(cx, cy, r);
        }
        else if (tagName == "ellipse")
        {
            const cx = attrFloat(tag, "cx", 0);
            const cy = attrFloat(tag, "cy", 0);
            const rx = attrFloat(tag, "rx", 0);
            const ry = attrFloat(tag, "ry", 0);
            if (rx > 0 && ry > 0)
                prims = ellipsePrims(cx, cy, rx, ry);
        }
        else if (tagName == "rect")
        {
            const x = attrFloat(tag, "x", 0);
            const y = attrFloat(tag, "y", 0);
            const w = attrFloat(tag, "width", 0);
            const h = attrFloat(tag, "height", 0);
            const rx = attrFloat(tag, "rx", attrFloat(tag, "ry", 0));
            if (w > 0 && h > 0)
                prims ~= IconPrim.rect(x, y, w, h, rx);
        }
        else if (tagName == "line")
        {
            const x1 = attrFloat(tag, "x1", 0);
            const y1 = attrFloat(tag, "y1", 0);
            const x2 = attrFloat(tag, "x2", 0);
            const y2 = attrFloat(tag, "y2", 0);
            prims ~= IconPrim.line(x1, y1, x2, y2);
        }
        else if (tagName == "polyline" || tagName == "polygon")
        {
            auto pts = extractAttr(tag, "points");
            prims = parsePoints(pts, tagName == "polygon");
        }

        if (prims.length)
        {
            layer.prims = prims.idup;
            layers ~= layer;
        }
    }

    return immutable(IconGlyph)(name, vb, layers.idup);
}

private struct SvgPaint
{
    string stroke;
    string fill;
    float strokeWidth = 1.85f;
    bool roundCap = true;
}

private void applySvgPaint(ref SvgPaint paint, string tag) @safe
{
    const strokeAttr = extractAttr(tag, "stroke");
    const fillAttr = extractAttr(tag, "fill");
    const swAttr = extractAttr(tag, "stroke-width");
    const capAttr = extractAttr(tag, "stroke-linecap");
    if (strokeAttr.length)
        paint.stroke = strokeAttr;
    if (fillAttr.length)
        paint.fill = fillAttr;
    if (capAttr == "butt" || capAttr == "square")
        paint.roundCap = false;
    else if (capAttr == "round")
        paint.roundCap = true;
    if (swAttr.length)
    {
        size_t sp = 0;
        float swv = paint.strokeWidth;
        if (parseFloatToken(swAttr, sp, swv) && swv > 0)
            paint.strokeWidth = swv;
    }
}

private IconPrim[] parseSvgPath(string d) @safe
{
    IconPrim[] outPrims;
    size_t pos = 0;
    char cmd = 0;
    float curX = 0, curY = 0;
    float startX = 0, startY = 0;
    float lastCtrlX = 0, lastCtrlY = 0;
    char lastCmd = 0;

    void skipSep()
    {
        while (pos < d.length)
        {
            const c = d[pos];
            if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == ',')
                pos++;
            else
                break;
        }
    }

    bool nextNum(out float v)
    {
        return parseFloatToken(d, pos, v);
    }

    bool nextFlag(out bool flag)
    {
        skipSep();
        if (pos >= d.length)
            return false;
        if (d[pos] == '0')
        {
            flag = false;
            pos++;
            return true;
        }
        if (d[pos] == '1')
        {
            flag = true;
            pos++;
            return true;
        }
        return false;
    }

    bool hasMoreNums()
    {
        skipSep();
        if (pos >= d.length)
            return false;
        const c = d[pos];
        return (c >= '0' && c <= '9') || c == '-' || c == '+' || c == '.';
    }

    while (pos < d.length)
    {
        skipSep();
        if (pos >= d.length)
            break;
        const ch = d[pos];
        if ((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z'))
        {
            cmd = ch;
            pos++;
        }
        else if (cmd == 0)
            break;

        const rel = (cmd >= 'a' && cmd <= 'z');
        const upper = rel ? cast(char)(cmd - 32) : cmd;

        if (upper == 'Z')
        {
            outPrims ~= IconPrim.close();
            curX = startX;
            curY = startY;
            lastCmd = 'Z';
            cmd = 0;
            continue;
        }

        bool firstInSeq = true;
        while (hasMoreNums())
        {
            if (upper == 'M')
            {
                float x, y;
                if (!nextNum(x) || !nextNum(y))
                    break;
                if (rel)
                {
                    x += curX;
                    y += curY;
                }
                if (firstInSeq)
                {
                    outPrims ~= IconPrim.moveTo(x, y);
                    startX = x;
                    startY = y;
                    firstInSeq = false;
                }
                else
                {
                    outPrims ~= IconPrim.lineTo(x, y);
                }
                curX = x;
                curY = y;
                lastCmd = 'M';
            }
            else if (upper == 'L')
            {
                float x, y;
                if (!nextNum(x) || !nextNum(y))
                    break;
                if (rel)
                {
                    x += curX;
                    y += curY;
                }
                outPrims ~= IconPrim.lineTo(x, y);
                curX = x;
                curY = y;
                lastCmd = 'L';
            }
            else if (upper == 'H')
            {
                float x;
                if (!nextNum(x))
                    break;
                if (rel)
                    x += curX;
                outPrims ~= IconPrim.lineTo(x, curY);
                curX = x;
                lastCmd = 'H';
            }
            else if (upper == 'V')
            {
                float y;
                if (!nextNum(y))
                    break;
                if (rel)
                    y += curY;
                outPrims ~= IconPrim.lineTo(curX, y);
                curY = y;
                lastCmd = 'V';
            }
            else if (upper == 'C')
            {
                float x1, y1, x2, y2, x, y;
                if (!nextNum(x1) || !nextNum(y1) || !nextNum(x2) || !nextNum(y2)
                    || !nextNum(x) || !nextNum(y))
                    break;
                if (rel)
                {
                    x1 += curX; y1 += curY;
                    x2 += curX; y2 += curY;
                    x += curX; y += curY;
                }
                outPrims ~= IconPrim.cubicTo(x1, y1, x2, y2, x, y);
                lastCtrlX = x2;
                lastCtrlY = y2;
                curX = x;
                curY = y;
                lastCmd = 'C';
            }
            else if (upper == 'S')
            {
                float x2, y2, x, y;
                if (!nextNum(x2) || !nextNum(y2) || !nextNum(x) || !nextNum(y))
                    break;
                float x1 = curX, y1 = curY;
                if (lastCmd == 'C' || lastCmd == 'S')
                {
                    x1 = 2 * curX - lastCtrlX;
                    y1 = 2 * curY - lastCtrlY;
                }
                if (rel)
                {
                    x2 += curX; y2 += curY;
                    x += curX; y += curY;
                }
                outPrims ~= IconPrim.cubicTo(x1, y1, x2, y2, x, y);
                lastCtrlX = x2;
                lastCtrlY = y2;
                curX = x;
                curY = y;
                lastCmd = 'S';
            }
            else if (upper == 'Q')
            {
                float cx, cy, x, y;
                if (!nextNum(cx) || !nextNum(cy) || !nextNum(x) || !nextNum(y))
                    break;
                if (rel)
                {
                    cx += curX; cy += curY;
                    x += curX; y += curY;
                }
                outPrims ~= IconPrim.quadTo(cx, cy, x, y);
                lastCtrlX = cx;
                lastCtrlY = cy;
                curX = x;
                curY = y;
                lastCmd = 'Q';
            }
            else if (upper == 'T')
            {
                float x, y;
                if (!nextNum(x) || !nextNum(y))
                    break;
                float cx = curX, cy = curY;
                if (lastCmd == 'Q' || lastCmd == 'T')
                {
                    cx = 2 * curX - lastCtrlX;
                    cy = 2 * curY - lastCtrlY;
                }
                if (rel)
                {
                    x += curX;
                    y += curY;
                }
                outPrims ~= IconPrim.quadTo(cx, cy, x, y);
                lastCtrlX = cx;
                lastCtrlY = cy;
                curX = x;
                curY = y;
                lastCmd = 'T';
            }
            else if (upper == 'A')
            {
                float rx, ry, rot, x, y;
                bool largeArc, sweep;
                if (!nextNum(rx) || !nextNum(ry) || !nextNum(rot)
                    || !nextFlag(largeArc) || !nextFlag(sweep)
                    || !nextNum(x) || !nextNum(y))
                    break;
                if (rel)
                {
                    x += curX;
                    y += curY;
                }
                arcToCubics(curX, curY, rx, ry, rot, largeArc, sweep, x, y, outPrims);
                curX = x;
                curY = y;
                lastCmd = 'A';
            }
            else
                break;
        }
    }
    return outPrims;
}

/// Convert SVG elliptical arc `(x0, y0) -> (x1, y1)` to cubic Bezier segments.
private void arcToCubics(float x0, float y0, float rx, float ry, float xAxisRotDeg,
    bool largeArc, bool sweep, float x1, float y1, ref IconPrim[] outPrims) @safe
{
    if ((x0 == x1 && y0 == y1))
        return;
    rx = fabs(rx);
    ry = fabs(ry);
    if (rx < 1e-6f || ry < 1e-6f)
    {
        outPrims ~= IconPrim.lineTo(x1, y1);
        return;
    }

    const double phi = xAxisRotDeg * PI / 180.0;
    const double cosPhi = cos(phi);
    const double sinPhi = sin(phi);

    const double dx2 = (x0 - x1) * 0.5;
    const double dy2 = (y0 - y1) * 0.5;
    const double x1p = cosPhi * dx2 + sinPhi * dy2;
    const double y1p = -sinPhi * dx2 + cosPhi * dy2;

    double rxD = rx, ryD = ry;
    const double lambda = (x1p * x1p) / (rxD * rxD) + (y1p * y1p) / (ryD * ryD);
    if (lambda > 1.0)
    {
        const s = sqrt(lambda);
        rxD *= s;
        ryD *= s;
    }

    const double rx2 = rxD * rxD;
    const double ry2 = ryD * ryD;
    const double x1p2 = x1p * x1p;
    const double y1p2 = y1p * y1p;
    double denom = rx2 * y1p2 + ry2 * x1p2;
    double sq = denom > 1e-12 ? (rx2 * ry2 - denom) / denom : 0.0;
    if (sq < 0.0)
        sq = 0.0;
    double coef = sqrt(sq);
    if (largeArc == sweep)
        coef = -coef;

    const double cxp = coef * ((rxD * y1p) / ryD);
    const double cyp = coef * (-(ryD * x1p) / rxD);
    const double cx = cosPhi * cxp - sinPhi * cyp + (x0 + x1) * 0.5;
    const double cy = sinPhi * cxp + cosPhi * cyp + (y0 + y1) * 0.5;

    static double vecAngle(double ux, double uy, double vx, double vy) @safe @nogc pure nothrow
    {
        const double dot = ux * vx + uy * vy;
        const double len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
        if (len < 1e-12)
            return 0.0;
        double ratio = dot / len;
        if (ratio > 1.0) ratio = 1.0;
        if (ratio < -1.0) ratio = -1.0;
        const double ang = acos(ratio);
        return (ux * vy - uy * vx) < 0 ? -ang : ang;
    }

    const double ux = (x1p - cxp) / rxD;
    const double uy = (y1p - cyp) / ryD;
    const double vx = (-x1p - cxp) / rxD;
    const double vy = (-y1p - cyp) / ryD;

    const double theta1 = vecAngle(1.0, 0.0, ux, uy);
    double dTheta = vecAngle(ux, uy, vx, vy);
    if (!sweep && dTheta > 0)
        dTheta -= 2.0 * PI;
    else if (sweep && dTheta < 0)
        dTheta += 2.0 * PI;

    const int segs = cast(int) ceil(fabs(dTheta) / (PI * 0.5));
    const int nSegs = segs < 1 ? 1 : segs;
    const double delta = dTheta / nSegs;
    const double t = (4.0 / 3.0) * (1.0 - cos(delta * 0.5)) / sin(delta * 0.5);

    foreach (s; 0 .. nSegs)
    {
        const double a1 = theta1 + s * delta;
        const double a2 = a1 + delta;
        const double c1 = cos(a1), s1 = sin(a1);
        const double c2 = cos(a2), s2 = sin(a2);

        const double p1x = c1 - t * s1;
        const double p1y = s1 + t * c1;
        const double p2x = c2 + t * s2;
        const double p2y = s2 - t * c2;

        const double q1x = cosPhi * (rxD * p1x) - sinPhi * (ryD * p1y) + cx;
        const double q1y = sinPhi * (rxD * p1x) + cosPhi * (ryD * p1y) + cy;
        const double q2x = cosPhi * (rxD * p2x) - sinPhi * (ryD * p2y) + cx;
        const double q2y = sinPhi * (rxD * p2x) + cosPhi * (ryD * p2y) + cy;
        const double ex = cosPhi * (rxD * c2) - sinPhi * (ryD * s2) + cx;
        const double ey = sinPhi * (rxD * c2) + cosPhi * (ryD * s2) + cy;

        outPrims ~= IconPrim.cubicTo(
            cast(float) q1x, cast(float) q1y,
            cast(float) q2x, cast(float) q2y,
            cast(float) ex, cast(float) ey);
    }
}

private IconPrim[] ellipsePrims(float cx, float cy, float rx, float ry) @safe
{
    enum float k = 0.55228475f;
    return [
        IconPrim.moveTo(cx + rx, cy),
        IconPrim.cubicTo(cx + rx, cy + k * ry, cx + k * rx, cy + ry, cx, cy + ry),
        IconPrim.cubicTo(cx - k * rx, cy + ry, cx - rx, cy + k * ry, cx - rx, cy),
        IconPrim.cubicTo(cx - rx, cy - k * ry, cx - k * rx, cy - ry, cx, cy - ry),
        IconPrim.cubicTo(cx + k * rx, cy - ry, cx + rx, cy - k * ry, cx + rx, cy),
        IconPrim.close(),
    ];
}

private IconPrim[] parsePoints(string pts, bool closed) @safe
{
    IconPrim[] outPrims;
    size_t pos = 0;
    bool first = true;
    while (pos < pts.length)
    {
        float x, y;
        if (!parseFloatToken(pts, pos, x) || !parseFloatToken(pts, pos, y))
            break;
        if (first)
        {
            outPrims ~= IconPrim.moveTo(x, y);
            first = false;
        }
        else
            outPrims ~= IconPrim.lineTo(x, y);
    }
    if (closed && outPrims.length)
        outPrims ~= IconPrim.close();
    return outPrims;
}

private size_t findTagEnd(string s, size_t start) @safe @nogc pure nothrow
{
    bool inQ = false;
    char qCh = 0;
    foreach (i; start .. s.length)
    {
        const c = s[i];
        if (inQ)
        {
            if (c == qCh)
                inQ = false;
        }
        else
        {
            if (c == '"' || c == '\'')
            {
                inQ = true;
                qCh = c;
            }
            else if (c == '>')
                return i;
        }
    }
    return size_t.max;
}

private string readTagName(string tag) @safe @nogc pure nothrow
{
    size_t s = 0;
    while (s < tag.length && (tag[s] == ' ' || tag[s] == '\t' || tag[s] == '\n' || tag[s] == '\r'))
        s++;
    size_t e = s;
    while (e < tag.length && tag[e] != ' ' && tag[e] != '\t' && tag[e] != '\n'
        && tag[e] != '\r' && tag[e] != '/')
        e++;
    return tag[s .. e];
}

private string extractAttr(string tag, string attrName) @safe @nogc pure nothrow
{
    size_t i = 0;
    while (i < tag.length)
    {
        while (i < tag.length && (tag[i] == ' ' || tag[i] == '\t' || tag[i] == '\n' || tag[i] == '\r'))
            i++;
        if (i >= tag.length || tag[i] == '/')
            break;
        size_t nameStart = i;
        while (i < tag.length && tag[i] != '=' && tag[i] != ' ' && tag[i] != '\t' && tag[i] != '/')
            i++;
        const name = tag[nameStart .. i];
        while (i < tag.length && (tag[i] == ' ' || tag[i] == '\t'))
            i++;
        if (i < tag.length && tag[i] == '=')
        {
            i++;
            while (i < tag.length && (tag[i] == ' ' || tag[i] == '\t'))
                i++;
            if (i < tag.length && (tag[i] == '"' || tag[i] == '\''))
            {
                const q = tag[i++];
                const vStart = i;
                while (i < tag.length && tag[i] != q)
                    i++;
                const val = tag[vStart .. i];
                if (i < tag.length)
                    i++;
                if (name == attrName)
                    return val;
            }
        }
    }
    return null;
}

private float attrFloat(string tag, string attrName, float fallback) @safe @nogc pure nothrow
{
    auto v = extractAttr(tag, attrName);
    if (!v.length)
        return fallback;
    size_t p = 0;
    float res = fallback;
    return parseFloatToken(v, p, res) ? res : fallback;
}

private bool parseFloatToken(string s, ref size_t pos, out float val) @safe @nogc pure nothrow
{
    while (pos < s.length && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\n'
        || s[pos] == '\r' || s[pos] == ','))
        pos++;
    if (pos >= s.length)
        return false;
    bool neg = false;
    if (s[pos] == '-')
    {
        neg = true;
        pos++;
    }
    else if (s[pos] == '+')
        pos++;

    double num = 0;
    bool anyDigit = false;
    while (pos < s.length && s[pos] >= '0' && s[pos] <= '9')
    {
        num = num * 10 + (s[pos] - '0');
        anyDigit = true;
        pos++;
    }
    if (pos < s.length && s[pos] == '.')
    {
        pos++;
        double frac = 0.1;
        while (pos < s.length && s[pos] >= '0' && s[pos] <= '9')
        {
            num += (s[pos] - '0') * frac;
            frac *= 0.1;
            anyDigit = true;
            pos++;
        }
    }
    if (!anyDigit)
        return false;
    if (pos < s.length && (s[pos] == 'e' || s[pos] == 'E'))
    {
        pos++;
        bool eneg = false;
        if (pos < s.length && s[pos] == '-')
        {
            eneg = true;
            pos++;
        }
        else if (pos < s.length && s[pos] == '+')
            pos++;
        int exp = 0;
        while (pos < s.length && s[pos] >= '0' && s[pos] <= '9')
        {
            exp = exp * 10 + (s[pos] - '0');
            pos++;
        }
        double pow10 = 1.0;
        foreach (_; 0 .. exp)
            pow10 *= 10.0;
        num = eneg ? (num / pow10) : (num * pow10);
    }
    val = cast(float)(neg ? -num : num);
    return true;
}

private bool parseHexColor(string s, out ColorRgba col) @safe @nogc pure nothrow
{
    if (!s.length || s[0] != '#')
        return false;
    static int hex(char c) @safe @nogc pure nothrow
    {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return 10 + (c - 'a');
        if (c >= 'A' && c <= 'F') return 10 + (c - 'A');
        return -1;
    }
    if (s.length == 7)
    {
        int[6] d;
        foreach (idx; 0 .. 6)
        {
            d[idx] = hex(s[idx + 1]);
            if (d[idx] < 0) return false;
        }
        col = ColorRgba.rgb(cast(ubyte)(d[0] * 16 + d[1]),
            cast(ubyte)(d[2] * 16 + d[3]), cast(ubyte)(d[4] * 16 + d[5]));
        return true;
    }
    return false;
}

unittest
{
    enum sample = `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M12 5v14"/><path d="M5 12h14"/><circle cx="12" cy="12" r="9"/></svg>`;
    auto glyph = parseSvgIcon(sample, "plus-circle");
    assert(glyph.viewBox == 24f);
    assert(glyph.layers.length == 3);
    assert(glyph.layers[0].prims.length == 2);
    assert(glyph.layers[0].strokeWidth == 2f);
    assert(glyph.layers[1].strokeWidth == 2f);
    assert(glyph.layers[2].strokeWidth == 2f);
    assert(glyph.layers[0].roundCap);
    assert(glyph.layers[2].prims[0].op == IconOp.circle);

    enum overrideSvg = `<svg viewBox="0 0 24 24" stroke="currentColor" stroke-width="2"><path d="M4 12h16" stroke-width="3"/></svg>`;
    auto overrideGlyph = parseSvgIcon(overrideSvg, "override");
    assert(overrideGlyph.layers.length == 1);
    assert(overrideGlyph.layers[0].strokeWidth == 3f);

    enum arcSvg = `<svg viewBox="0 0 24 24"><path d="M21 12a9 9 0 1 1-9-9"/></svg>`;
    auto arcGlyph = parseSvgIcon(arcSvg, "arc");
    assert(arcGlyph.layers.length == 1);
    assert(arcGlyph.layers[0].prims.length >= 3);
}
