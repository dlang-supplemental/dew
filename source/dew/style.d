/// Declarative responsive stylesheet parser/resolver (`.dewstyle` KDL-like syntax).
///
/// Supports:
/// - Explicit aliased indirect file imports: `use "./tokens.dewstyle" as tokens`
/// - Explicit section/class composition: `apply tokens.card-base`
/// - Canonical logical-px presets (`mobile`, `tablet`, `desktop`, `uhd`)
/// - User-defined named custom size-cases (`size-case "desktop-compact" parent="desktop" ...`)
/// - Arbitrarily nested `case` rule sets inside canonical or custom cases
/// - Both CTFE (`enum sheet = compileStyleSheet(...)`) and runtime evaluation
module dew.style;

import dew.display_list : ColorRgba;
import dew.input : CursorShape;
import dew.responsive;
import dew.units : AlignItems, Axis, FlexWrap, JustifyContent, Length, Overflow;
import std.conv : to;

/// Resolved flat style properties applied to a `Widget` or dynamic A2UI component.
struct ResolvedStyle
{
    bool hasWidth;
    Length width;
    bool hasHeight;
    Length height;
    bool hasMinWidth;
    Length minWidth;
    bool hasMinHeight;
    Length minHeight;
    bool hasMaxWidth;
    Length maxWidth;
    bool hasMaxHeight;
    Length maxHeight;
    bool hasPadding;
    float padding = 0;
    bool hasPaddingX;
    float paddingX = 0;
    bool hasPaddingY;
    float paddingY = 0;
    bool hasSpacing;
    float spacing = 0;
    bool hasFlexGrow;
    float flexGrow = 0;
    bool hasAlignItems;
    AlignItems alignItems = AlignItems.Start;
    bool hasJustifyContent;
    JustifyContent justifyContent = JustifyContent.Start;
    bool hasFlexWrap;
    FlexWrap flexWrap = FlexWrap.NoWrap;
    bool hasOverflow;
    Overflow overflow = Overflow.clip;
    bool hasFontSize;
    float fontSize = 14;
    bool hasBold;
    bool bold;
    bool hasWrap;
    bool wrap;
    bool hasBackground;
    ColorRgba background;
    bool hasBackgroundOpacity;
    float backgroundOpacity = 1.0f;
    bool hasBackgroundBrightness;
    float backgroundBrightness = 1.0f;
    bool hasBackgroundExposure;
    float backgroundExposure = 0.0f;
    bool hasColor;
    ColorRgba color;
    bool hasDirection;
    Axis direction = Axis.Vertical;
    bool hasCursor;
    CursorShape cursor = CursorShape.Default;
    bool hasCustomCursor;
    string customCursor;

    void mergeFrom(const ref ResolvedStyle other) @safe @nogc pure nothrow
    {
        if (other.hasWidth) { hasWidth = true; width = other.width; }
        if (other.hasHeight) { hasHeight = true; height = other.height; }
        if (other.hasMinWidth) { hasMinWidth = true; minWidth = other.minWidth; }
        if (other.hasMinHeight) { hasMinHeight = true; minHeight = other.minHeight; }
        if (other.hasMaxWidth) { hasMaxWidth = true; maxWidth = other.maxWidth; }
        if (other.hasMaxHeight) { hasMaxHeight = true; maxHeight = other.maxHeight; }
        if (other.hasPadding) { hasPadding = true; padding = other.padding; }
        if (other.hasPaddingX) { hasPaddingX = true; paddingX = other.paddingX; }
        if (other.hasPaddingY) { hasPaddingY = true; paddingY = other.paddingY; }
        if (other.hasSpacing) { hasSpacing = true; spacing = other.spacing; }
        if (other.hasFlexGrow) { hasFlexGrow = true; flexGrow = other.flexGrow; }
        if (other.hasAlignItems) { hasAlignItems = true; alignItems = other.alignItems; }
        if (other.hasJustifyContent) { hasJustifyContent = true; justifyContent = other.justifyContent; }
        if (other.hasFlexWrap) { hasFlexWrap = true; flexWrap = other.flexWrap; }
        if (other.hasOverflow) { hasOverflow = true; overflow = other.overflow; }
        if (other.hasFontSize) { hasFontSize = true; fontSize = other.fontSize; }
        if (other.hasBold) { hasBold = true; bold = other.bold; }
        if (other.hasWrap) { hasWrap = true; wrap = other.wrap; }
        if (other.hasBackground) { hasBackground = true; background = other.background; }
        if (other.hasBackgroundOpacity) { hasBackgroundOpacity = true; backgroundOpacity = other.backgroundOpacity; }
        if (other.hasBackgroundBrightness) { hasBackgroundBrightness = true; backgroundBrightness = other.backgroundBrightness; }
        if (other.hasBackgroundExposure) { hasBackgroundExposure = true; backgroundExposure = other.backgroundExposure; }
        if (other.hasColor) { hasColor = true; color = other.color; }
        if (other.hasDirection) { hasDirection = true; direction = other.direction; }
        if (other.hasCursor) { hasCursor = true; cursor = other.cursor; }
        if (other.hasCustomCursor) { hasCustomCursor = true; customCursor = other.customCursor; }
    }
}

struct StyleCaseRule
{
    /// Optional referenced preset or custom size-case name.
    string caseName;
    /// Optional inline condition qualifiers (e.g. `min-width=1400`).
    SizeCaseDef inlineCond;
    bool hasInlineCond;
    string[] applies;
    ResolvedStyle props;
    StyleCaseRule[] nested;
}

struct StyleClassDef
{
    string name;
    string[] applies;
    ResolvedStyle baseProps;
    StyleCaseRule[] cases;
}

struct StyleImport
{
    string aliasName;
    string path;
    StyleSheet* sheet; // unused in CTFE value-copy mode; see `modules`
}

struct ImportedModule
{
    string aliasName;
    string path;
    StyleClassDef[] classes;
    SizeCaseDef[] sizeCases;
}

/// Compiled responsive stylesheet usable at both CTFE and runtime.
struct StyleSheet
{
    SizeCaseRegistry sizeCases;
    StyleClassDef[] classes;
    ImportedModule[] imports;
    string[] errors;

    bool ok() const @safe @nogc pure nothrow
    {
        return errors.length == 0;
    }

    const(StyleClassDef)* findClass(string name) const @trusted @nogc pure nothrow
    {
        foreach (i; 0 .. classes.length)
            if (classes[i].name == name)
                return &classes[i];
        return null;
    }

    /// Resolve `className` (or `alias.className`) for the given DPI-aware `ViewportMetrics`.
    ResolvedStyle resolve(string className, const ViewportMetrics vp) const @safe pure nothrow
    {
        ResolvedStyle outStyle;
        string[] visiting;
        resolveInternal(className, vp, outStyle, visiting);
        return outStyle;
    }

    private void resolveInternal(string refName, const ref ViewportMetrics vp,
        ref ResolvedStyle outStyle, ref string[] visiting) const @safe pure nothrow
    {
        foreach (v; visiting)
            if (v == refName)
                return; // cycle guard
        visiting ~= refName;
        scope (exit)
            if (visiting.length) visiting.length--;

        const dot = findChar(refName, '.');
        if (dot >= 0)
        {
            const aliasName = refName[0 .. dot];
            const secName = refName[dot + 1 .. $];
            foreach (mi; 0 .. imports.length)
            {
                if (imports[mi].aliasName == aliasName)
                {
                    foreach (ci; 0 .. imports[mi].classes.length)
                    {
                        if (imports[mi].classes[ci].name == secName)
                        {
                            applyClassDef(imports[mi].classes[ci], vp, outStyle, visiting, cast(sizediff_t) mi);
                            return;
                        }
                    }
                }
            }
            return;
        }

        foreach (ci; 0 .. classes.length)
        {
            if (classes[ci].name == refName)
            {
                applyClassDef(classes[ci], vp, outStyle, visiting, -1);
                return;
            }
        }
    }

    private void applyClassDef(const ref StyleClassDef c, const ViewportMetrics vp,
        ref ResolvedStyle outStyle, ref string[] visiting, sizediff_t modIdx) const @safe pure nothrow
    {
        foreach (ap; c.applies)
        {
            if (modIdx >= 0 && findChar(ap, '.') < 0)
                resolveInModule(modIdx, ap, vp, outStyle, visiting);
            else
                resolveInternal(ap, vp, outStyle, visiting);
        }
        outStyle.mergeFrom(c.baseProps);

        // Evaluate nested case rules: matching rules apply in order of increasing specificity.
        struct MatchedRule
        {
            int spec;
            size_t order;
            const(StyleCaseRule) rule;
        }
        const(MatchedRule)[] matched;
        size_t ord = 0;

        void collect(const(StyleCaseRule)[] rules, bool parentMatched, int parentSpec) @safe pure nothrow
        {
            if (!parentMatched)
                return;
            foreach (ref r; rules)
            {
                bool okMatch = true;
                int s = parentSpec;
                if (r.caseName.length)
                {
                    if (!sizeCases.matches(r.caseName, vp))
                        okMatch = false;
                    else
                        s += sizeCases.specificity(r.caseName);
                }
                if (okMatch && r.hasInlineCond)
                {
                    if (!r.inlineCond.matchesSelf(vp))
                        okMatch = false;
                    else
                        s += 1 + r.inlineCond.ownQualifierCount();
                }
                if (okMatch)
                {
                    matched ~= MatchedRule(s, ord++, r);
                    collect(r.nested, true, s);
                }
            }
        }
        collect(c.cases, true, 0);

        // Simple insertion sort (CTFE-safe, deterministic stable order).
        size_t[] orderIdx;
        orderIdx.length = matched.length;
        foreach (idx; 0 .. matched.length)
            orderIdx[idx] = idx;
        for (size_t i = 1; i < orderIdx.length; i++)
        {
            const keyIdx = orderIdx[i];
            const key = matched[keyIdx];
            size_t j = i;
            while (j > 0 && (matched[orderIdx[j - 1]].spec > key.spec
                || (matched[orderIdx[j - 1]].spec == key.spec && matched[orderIdx[j - 1]].order > key.order)))
            {
                orderIdx[j] = orderIdx[j - 1];
                j--;
            }
            orderIdx[j] = keyIdx;
        }

        foreach (idx; orderIdx)
        {
            const mr = matched[idx];
            foreach (ap; mr.rule.applies)
            {
                if (modIdx >= 0 && findChar(ap, '.') < 0)
                    resolveInModule(modIdx, ap, vp, outStyle, visiting);
                else
                    resolveInternal(ap, vp, outStyle, visiting);
            }
            outStyle.mergeFrom(mr.rule.props);
        }
    }

    private void resolveInModule(sizediff_t modIdx, string name, const ViewportMetrics vp,
        ref ResolvedStyle outStyle, ref string[] visiting) const @safe pure nothrow
    {
        if (modIdx < 0 || cast(size_t) modIdx >= imports.length)
            return;
        const key = imports[modIdx].aliasName ~ "." ~ name;
        foreach (v; visiting)
            if (v == key)
                return;
        visiting ~= key;
        scope (exit)
            if (visiting.length) visiting.length--;
        foreach (ci; 0 .. imports[modIdx].classes.length)
        {
            if (imports[modIdx].classes[ci].name == name)
            {
                applyClassDef(imports[modIdx].classes[ci], vp, outStyle, visiting, modIdx);
                return;
            }
        }
    }
}

/// Compile a `.dewstyle` stylesheet at CTFE or runtime.
/// `files` maps import paths (e.g. `"./tokens.dewstyle"`) to their source text.
StyleSheet compileStyleSheet(string src, const(string[string]) files = null, string rootPath = "<root>") @safe pure
{
    StyleSheet sheet;
    sheet.sizeCases = SizeCaseRegistry.withDefaults();
    string[] stack = [rootPath];
    parseModule(src, files, sheet, stack, true, "");
    return sheet;
}

private void parseModule(string src, const(string[string]) files, ref StyleSheet sheet,
    ref string[] stack, bool isRoot, string aliasPrefix) @safe pure
{
    size_t i = 0;
    ImportedModule curMod;
    curMod.aliasName = aliasPrefix;
    curMod.path = stack.length ? stack[$ - 1] : "";

    while (true)
    {
        skipWsAndComments(src, i);
        if (i >= src.length)
            break;
        auto kw = readToken(src, i);
        if (!kw.length)
        {
            sheet.errors ~= "unexpected token in stylesheet";
            break;
        }
        if (kw == "use")
        {
            skipWsAndComments(src, i);
            auto impPath = readQuoted(src, i);
            skipWsAndComments(src, i);
            auto asKw = readToken(src, i);
            skipWsAndComments(src, i);
            auto aliasName = readToken(src, i);
            consumeSemi(src, i);
            if (!impPath.length || asKw != "as" || !aliasName.length)
            {
                sheet.errors ~= "invalid use syntax; expected: use \"path\" as alias";
                continue;
            }
            bool cycle = false;
            foreach (s; stack)
                if (s == impPath)
                    cycle = true;
            if (cycle)
            {
                sheet.errors ~= "cyclic style import detected: " ~ impPath;
                continue;
            }
            if (files is null || (impPath !in files))
            {
                sheet.errors ~= "style import not found: " ~ impPath;
                continue;
            }
            stack ~= impPath;
            parseModule(files[impPath], files, sheet, stack, false, aliasName);
            stack.length--;
        }
        else if (kw == "size-case")
        {
            skipWsAndComments(src, i);
            auto name = readQuotedOrToken(src, i);
            SizeCaseDef def;
            def.name = name;
            while (true)
            {
                skipWsAndComments(src, i);
                if (i >= src.length || src[i] == ';' || src[i] == '\n')
                {
                    if (i < src.length && src[i] == ';') i++;
                    break;
                }
                auto save = i;
                auto k = readIdent(src, i);
                skipWsAndComments(src, i);
                if (!k.length || i >= src.length || src[i] != '=')
                {
                    i = save;
                    break;
                }
                i++; // =
                auto v = readQuotedOrToken(src, i);
                applySizeCaseAttr(def, k, v);
            }
            string err;
            if (!sheet.sizeCases.define(def, err))
                sheet.errors ~= err;
            if (!isRoot)
                curMod.sizeCases ~= def;
        }
        else if (kw == "class")
        {
            skipWsAndComments(src, i);
            auto name = readQuotedOrToken(src, i);
            skipWsAndComments(src, i);
            if (i >= src.length || src[i] != '{')
            {
                sheet.errors ~= "expected '{' after class " ~ name;
                continue;
            }
            i++; // {
            StyleClassDef cls;
            cls.name = name;
            parseClassBody(src, i, cls.applies, cls.baseProps, cls.cases, sheet);
            if (isRoot)
                sheet.classes ~= cls;
            else
                curMod.classes ~= cls;
        }
        else
        {
            sheet.errors ~= "unknown top-level directive: " ~ kw;
            skipToLineEnd(src, i);
        }
    }

    if (!isRoot)
        sheet.imports ~= curMod;
}

private void parseClassBody(string src, ref size_t i, ref string[] applies,
    ref ResolvedStyle props, ref StyleCaseRule[] cases, ref StyleSheet sheet) @safe pure
{
    while (true)
    {
        skipWsAndComments(src, i);
        if (i >= src.length)
        {
            sheet.errors ~= "unclosed '{' block in stylesheet";
            return;
        }
        if (src[i] == '}')
        {
            i++;
            return;
        }
        auto key = readIdent(src, i);
        if (!key.length)
        {
            sheet.errors ~= "expected property or directive inside block";
            skipToLineEnd(src, i);
            continue;
        }
        if (key == "apply")
        {
            skipWsAndComments(src, i);
            auto target = readQuotedOrToken(src, i);
            consumeSemi(src, i);
            if (target.length)
                applies ~= target;
            continue;
        }
        if (key == "case")
        {
            StyleCaseRule rule;
            while (true)
            {
                skipWsAndComments(src, i);
                if (i >= src.length || src[i] == '{')
                    break;
                if (src[i] == '"')
                {
                    rule.caseName = readQuoted(src, i);
                    continue;
                }
                auto save = i;
                auto tok = readIdent(src, i);
                skipWsAndComments(src, i);
                if (tok.length && i < src.length && src[i] == '=')
                {
                    i++; // =
                    auto v = readQuotedOrToken(src, i);
                    rule.hasInlineCond = true;
                    applySizeCaseAttr(rule.inlineCond, tok, v);
                }
                else if (tok.length && !rule.caseName.length)
                {
                    rule.caseName = tok;
                }
                else
                {
                    i = save;
                    break;
                }
            }
            skipWsAndComments(src, i);
            if (i >= src.length || src[i] != '{')
            {
                sheet.errors ~= "expected '{' after case directive";
                continue;
            }
            i++; // {
            parseClassBody(src, i, rule.applies, rule.props, rule.nested, sheet);
            cases ~= rule;
            continue;
        }

        // Property: key value | key=value | key: value
        skipWsAndComments(src, i);
        if (i < src.length && (src[i] == '=' || src[i] == ':'))
            i++;
        skipWsAndComments(src, i);
        auto val = readQuotedOrToken(src, i);
        consumeSemi(src, i);
        if (!applyProp(props, key, val))
            sheet.errors ~= "unknown or invalid style property '" ~ key ~ "' = '" ~ val ~ "'";
    }
}

private void applySizeCaseAttr(ref SizeCaseDef def, string key, string val) @safe pure
{
    switch (key)
    {
    case "parent":
        def.parentName = val;
        break;
    case "min-width":
        def.hasMinWidth = true;
        def.minWidth = parseFloatPx(val);
        break;
    case "max-width":
        def.hasMaxWidth = true;
        def.maxWidth = parseFloatPx(val);
        break;
    case "min-height":
        def.hasMinHeight = true;
        def.minHeight = parseFloatPx(val);
        break;
    case "max-height":
        def.hasMaxHeight = true;
        def.maxHeight = parseFloatPx(val);
        break;
    case "min-raw-width":
        def.hasMinRawWidth = true;
        def.minRawWidth = parseFloatPx(val);
        break;
    case "min-scale":
        def.hasMinScale = true;
        def.minScale = parseFloatPx(val);
        break;
    case "orientation":
        if (val == "portrait") def.orientation = Orientation.portrait;
        else if (val == "landscape") def.orientation = Orientation.landscape;
        else def.orientation = Orientation.any;
        break;
    default:
        break;
    }
}

private bool applyProp(ref ResolvedStyle s, string key, string val) @safe pure
{
    switch (key)
    {
    case "width":
        s.hasWidth = true;
        s.width = parseLength(val);
        return true;
    case "height":
        s.hasHeight = true;
        s.height = parseLength(val);
        return true;
    case "min-width":
        s.hasMinWidth = true;
        s.minWidth = parseLength(val);
        return true;
    case "min-height":
        s.hasMinHeight = true;
        s.minHeight = parseLength(val);
        return true;
    case "max-width":
        s.hasMaxWidth = true;
        s.maxWidth = parseLength(val);
        return true;
    case "max-height":
        s.hasMaxHeight = true;
        s.maxHeight = parseLength(val);
        return true;
    case "padding":
        s.hasPadding = true;
        s.padding = parseFloatPx(val);
        return true;
    case "padding-x":
        s.hasPaddingX = true;
        s.paddingX = parseFloatPx(val);
        return true;
    case "padding-y":
        s.hasPaddingY = true;
        s.paddingY = parseFloatPx(val);
        return true;
    case "spacing":
        s.hasSpacing = true;
        s.spacing = parseFloatPx(val);
        return true;
    case "flex-grow":
        s.hasFlexGrow = true;
        s.flexGrow = parseFloatPx(val);
        return true;
    case "font-size":
        s.hasFontSize = true;
        s.fontSize = parseFloatPx(val);
        return true;
    case "bold":
        s.hasBold = true;
        s.bold = parseBool(val);
        return true;
    case "wrap":
        s.hasWrap = true;
        s.wrap = parseBool(val);
        return true;
    case "flex-wrap":
        s.hasFlexWrap = true;
        s.flexWrap = (val == "wrap" || val == "true") ? FlexWrap.Wrap : FlexWrap.NoWrap;
        return true;
    case "overflow":
        s.hasOverflow = true;
        s.overflow = (val == "visible") ? Overflow.visible : Overflow.clip;
        return true;
    case "align-items":
        s.hasAlignItems = true;
        if (val == "center") s.alignItems = AlignItems.Center;
        else if (val == "end") s.alignItems = AlignItems.End;
        else if (val == "stretch") s.alignItems = AlignItems.Stretch;
        else s.alignItems = AlignItems.Start;
        return true;
    case "justify-content":
        s.hasJustifyContent = true;
        if (val == "center") s.justifyContent = JustifyContent.Center;
        else if (val == "end") s.justifyContent = JustifyContent.End;
        else if (val == "space-between") s.justifyContent = JustifyContent.SpaceBetween;
        else if (val == "space-around") s.justifyContent = JustifyContent.SpaceAround;
        else s.justifyContent = JustifyContent.Start;
        return true;
    case "direction":
        s.hasDirection = true;
        s.direction = (val == "row" || val == "horizontal") ? Axis.Horizontal : Axis.Vertical;
        return true;
    case "background":
        ColorRgba col;
        if (!parseHex(val, col))
            return false;
        s.hasBackground = true;
        s.background = col;
        return true;
    case "background-opacity":
        s.hasBackgroundOpacity = true;
        s.backgroundOpacity = parseFloatPx(val);
        return true;
    case "background-brightness":
        s.hasBackgroundBrightness = true;
        s.backgroundBrightness = parseFloatPx(val);
        return true;
    case "background-exposure":
        s.hasBackgroundExposure = true;
        s.backgroundExposure = parseFloatPx(val);
        return true;
    case "color":
        ColorRgba col;
        if (!parseHex(val, col))
            return false;
        s.hasColor = true;
        s.color = col;
        return true;
    case "cursor":
        s.hasCursor = true;
        if (val == "ibeam" || val == "text") s.cursor = CursorShape.IBeam;
        else if (val == "pointer") s.cursor = CursorShape.Pointer;
        else if (val == "grab") s.cursor = CursorShape.Grab;
        else if (val == "grabbing") s.cursor = CursorShape.Grabbing;
        else if (val == "ew-resize") s.cursor = CursorShape.ResizeEW;
        else if (val == "ns-resize") s.cursor = CursorShape.ResizeNS;
        else s.cursor = CursorShape.Default;
        return true;
    case "custom-cursor":
        s.hasCustomCursor = true;
        s.customCursor = val;
        return true;
    default:
        return false;
    }
}

private Length parseLength(string v) @safe pure
{
    if (!v.length || v == "auto")
        return Length.auto_();
    if (v[$ - 1] == '%')
        return Length.percent(parseFloatPx(v[0 .. $ - 1]));
    return Length.px(parseFloatPx(v));
}

private float parseFloatPx(string v) @safe pure
{
    if (!v.length)
        return 0f;
    if (v.length >= 2 && v[$ - 2 .. $] == "px")
        v = v[0 .. $ - 2];
    if (v.length >= 3 && v[$ - 3 .. $] == "lpx")
        v = v[0 .. $ - 3];
    return parseFloatSimple(v);
}

private float parseFloatSimple(string s) @safe @nogc pure nothrow
{
    if (!s.length)
        return 0f;
    size_t pos = 0;
    bool neg = false;
    if (s[pos] == '-') { neg = true; pos++; }
    else if (s[pos] == '+') { pos++; }
    double num = 0;
    while (pos < s.length && s[pos] >= '0' && s[pos] <= '9')
    {
        num = num * 10 + (s[pos] - '0');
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
            pos++;
        }
    }
    return cast(float)(neg ? -num : num);
}

private bool parseBool(string v) @safe @nogc pure nothrow
{
    return v == "true" || v == "#true" || v == "1" || v == "yes";
}

private bool parseHex(string s, out ColorRgba col) @safe @nogc pure nothrow
{
    if (!s.length || s[0] != '#')
        return false;
    static int hx(char c) @safe @nogc pure nothrow
    {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return 10 + c - 'a';
        if (c >= 'A' && c <= 'F') return 10 + c - 'A';
        return -1;
    }
    if (s.length == 7 || s.length == 9)
    {
        int[8] d;
        const n = s.length - 1;
        foreach (k; 0 .. n)
        {
            d[k] = hx(s[k + 1]);
            if (d[k] < 0) return false;
        }
        const a = n == 8 ? cast(ubyte)(d[6] * 16 + d[7]) : 255;
        col = ColorRgba(cast(ubyte)(d[0] * 16 + d[1]), cast(ubyte)(d[2] * 16 + d[3]),
            cast(ubyte)(d[4] * 16 + d[5]), a);
        return true;
    }
    return false;
}

private sizediff_t findChar(string s, char ch) @safe @nogc pure nothrow
{
    foreach (i, c; s)
        if (c == ch)
            return cast(sizediff_t) i;
    return -1;
}

private void skipWsAndComments(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length)
    {
        const c = s[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n')
        {
            i++;
            continue;
        }
        if (c == '/' && i + 1 < s.length && s[i + 1] == '/')
        {
            i += 2;
            while (i < s.length && s[i] != '\n')
                i++;
            continue;
        }
        break;
    }
}

private void skipToLineEnd(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && s[i] != '\n')
        i++;
}

private void consumeSemi(string s, ref size_t i) @safe @nogc pure nothrow
{
    while (i < s.length && (s[i] == ' ' || s[i] == '\t'))
        i++;
    if (i < s.length && s[i] == ';')
        i++;
}

private string readIdent(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipWsAndComments(s, i);
    const start = i;
    while (i < s.length)
    {
        const c = s[i];
        const ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
            || (c >= '0' && c <= '9') || c == '-' || c == '_';
        if (!ok)
            break;
        i++;
    }
    return s[start .. i];
}

private string readToken(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipWsAndComments(s, i);
    const start = i;
    while (i < s.length)
    {
        const c = s[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == ';'
            || c == '{' || c == '}' || c == '=' || c == ':')
            break;
        i++;
    }
    return s[start .. i];
}

private string readQuoted(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipWsAndComments(s, i);
    if (i >= s.length || s[i] != '"')
        return null;
    i++;
    const start = i;
    while (i < s.length && s[i] != '"')
        i++;
    const res = s[start .. i];
    if (i < s.length)
        i++;
    return res;
}

private string readQuotedOrToken(string s, ref size_t i) @safe @nogc pure nothrow
{
    skipWsAndComments(s, i);
    if (i < s.length && s[i] == '"')
        return readQuoted(s, i);
    return readToken(s, i);
}

unittest
{
    enum tokensSrc = `
        class "card-base" {
            padding 12px;
            spacing 8px;
            overflow clip;
            background #FFFFFF;
        }
    `;
    enum appSrc = `
        use "./tokens.dewstyle" as tokens;
        size-case "desktop-compact" parent="desktop" min-width=1024 max-width=1279;
        size-case "desktop-hidpi-4k" parent="desktop" min-raw-width=3840 min-scale=1.5;

        class "panel" {
            apply tokens.card-base;
            direction column;
            case "mobile" {
                padding 8px;
                spacing 4px;
            }
            case "desktop" {
                padding 16px;
                case "desktop-compact" {
                    padding 12px;
                }
                case "desktop-hidpi-4k" {
                    spacing 12px;
                }
                case min-width=1800 {
                    spacing 16px;
                }
            }
            case "uhd" {
                padding 24px;
                spacing 20px;
            }
        }
    `;

    // Pure CTFE compilation
    enum StyleSheet ctfeSheet = compileStyleSheet(appSrc, ["./tokens.dewstyle": tokensSrc]);
    static assert(ctfeSheet.ok());

    const mob = ctfeSheet.resolve("panel", ViewportMetrics.fromLogical(390, 844));
    assert(mob.hasPadding && mob.padding == 8f);
    assert(mob.hasSpacing && mob.spacing == 4f);
    assert(mob.hasOverflow && mob.overflow == Overflow.clip);
    assert(mob.hasBackground && mob.background.r == 255);

    const dskCompact = ctfeSheet.resolve("panel", ViewportMetrics.fromLogical(1152, 720));
    assert(dskCompact.padding == 12f);
    assert(dskCompact.spacing == 8f);

    const dsk4k = ctfeSheet.resolve("panel", ViewportMetrics.fromDpi(3840, 2160, 192));
    assert(dsk4k.padding == 16f);
    assert(dsk4k.spacing == 12f); // desktop-hidpi-4k (parent+raw+scale) beats single min-width=1800 qualifier

    const uhd = ctfeSheet.resolve("panel", ViewportMetrics.fromDpi(3840, 2160, 96));
    assert(uhd.padding == 24f && uhd.spacing == 20f);

    // Cycle detection
    auto cyc = compileStyleSheet(`use "a.dewstyle" as a;`, ["a.dewstyle": `use "a.dewstyle" as self;`]);
    assert(!cyc.ok());
}
