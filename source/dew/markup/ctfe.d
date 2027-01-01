/**
 * CTFE markup → Pure D typed DSL lowering (Slint/QML-inspired brace syntax).
 *
 * Supports bidirectional nesting with the Pure D typed DSL:
 * - Pure D DSL can embed `mixin(uiMarkup!...)` anywhere a `Widget` is expected.
 * - CTFE markup can embed inline Pure D expressions via `@{ ... }` (as child
 *   widgets or property values) and named `Slot { name: "..."; }` placeholders.
 *
 * Example:
 * ---
 * enum src = `
 *     VStack {
 *         spacing: 12;
 *         Text { text: "Hi"; bold: true; font-size: 16; color: #1e293b; }
 *         @{ buildDynamicRow(state) }
 *         Slot { name: "actions"; Button { text: "Fallback"; } }
 *     }
 * `;
 * auto root = mixin(uiMarkup!src);
 * ---
 */
module dew.markup.ctfe;

import std.conv : to;

/// Internal compile result carrying line/col error diagnostics.
struct MarkupCompileResult
{
    string code;
    string error;
    size_t line = 1;
    size_t col = 1;

    bool ok() const @safe @nogc pure nothrow
    {
        return error.length == 0;
    }
}

/// Compile-time entry: returns a D expression instantiating the typed DSL.
template uiMarkup(string src)
{
    private enum _res = compileMarkupDetailed(src, null, null, null);
    static assert(_res.ok, "dew.markup: " ~ _res.error ~ " (line "
        ~ _res.line.to!string ~ ", col " ~ _res.col.to!string ~ ")");
    enum uiMarkup = _res.code;
}

/// Compile-time entry with named `Slot { name: "..."; }` bindings.
template uiMarkup(string src, string[string] slots)
{
    private enum _res = compileMarkupDetailed(src, slots, null, null);
    static assert(_res.ok, "dew.markup: " ~ _res.error ~ " (line "
        ~ _res.line.to!string ~ ", col " ~ _res.col.to!string ~ ")");
    enum uiMarkup = _res.code;
}

/// Compile-time entry with responsive `dew.style.StyleSheet` class binding.
template uiMarkupStyled(string src, string sheetExpr, string vpExpr, string[string] slots = null)
{
    private enum _res = compileMarkupDetailed(src, slots, sheetExpr, vpExpr);
    static assert(_res.ok, "dew.markup: " ~ _res.error ~ " (line "
        ~ _res.line.to!string ~ ", col " ~ _res.col.to!string ~ ")");
    enum uiMarkupStyled = _res.code;
}

/// Parse declarative markup into a D expression string.
/// Returns `assert(0, "...")` on syntax error for backward compatibility.
string compileMarkup(string src, const(string[string]) slots = null,
    string styleSheetExpr = null, string viewportExpr = null) @safe pure
{
    auto res = compileMarkupDetailed(src, slots, styleSheetExpr, viewportExpr);
    if (!res.ok)
        return `assert(0, "markup: ` ~ escapeDString(res.error) ~ `")`;
    return res.code;
}

/// Parse declarative markup and return detailed diagnostics.
MarkupCompileResult compileMarkupDetailed(string src, const(string[string]) slots = null,
    string styleSheetExpr = null, string viewportExpr = null) @safe pure
{
    auto p = Parser(src, slots, styleSheetExpr, viewportExpr);
    p.skipWs();
    if (p.i >= p.src.length)
        return p.makeErr("empty markup");
    auto expr = p.parseNode();
    if (p.hasError)
        return p.err;
    p.skipWs();
    if (p.i != p.src.length)
        return p.makeErr("trailing tokens after root element");
    MarkupCompileResult okRes;
    okRes.code = expr;
    return okRes;
}

private enum ValKind : ubyte
{
    Str,
    Num,
    Ident,
    Color,
    Splice,
}

private struct ParsedVal
{
    ValKind kind;
    string raw;   /// D literal or raw expression (for Str, already quoted; for Color, `ColorRgba(...)`)
    string unit;  /// "", "px", "lpx", "pt", "%"
    bool ok;
}

private struct Parser
{
    string src;
    const(string[string]) slots;
    string sheetExpr;
    string vpExpr;
    size_t i;
    bool hasError;
    MarkupCompileResult err;

    MarkupCompileResult makeErr(string msg) @safe pure nothrow
    {
        if (hasError)
            return err;
        size_t line = 1;
        size_t col = 1;
        const lim = i <= src.length ? i : src.length;
        foreach (k; 0 .. lim)
        {
            if (src[k] == '\n')
            {
                line++;
                col = 1;
            }
            else
                col++;
        }
        hasError = true;
        err.error = msg;
        err.line = line;
        err.col = col;
        return err;
    }

    void skipWs() @safe pure nothrow
    {
        while (i < src.length)
        {
            const c = src[i];
            if (c == ' ' || c == '\t' || c == '\n' || c == '\r')
            {
                i++;
                continue;
            }
            if (c == '/' && i + 1 < src.length && src[i + 1] == '/')
            {
                i += 2;
                while (i < src.length && src[i] != '\n')
                    i++;
                continue;
            }
            if (c == '/' && i + 1 < src.length && src[i + 1] == '*')
            {
                i += 2;
                while (i + 1 < src.length && !(src[i] == '*' && src[i + 1] == '/'))
                    i++;
                if (i + 1 < src.length)
                    i += 2;
                else
                    i = src.length;
                continue;
            }
            break;
        }
    }

    string parseIdent() @safe pure nothrow
    {
        skipWs();
        const start = i;
        if (i >= src.length || !isIdentStart(src[i]))
            return null;
        i++;
        while (i < src.length && isIdentChar(src[i]))
            i++;
        return src[start .. i];
    }

    /// Property name identifier allowing interior `-` (e.g. `font-size`, `min-width`, `on-click`).
    string parsePropIdent() @safe pure nothrow
    {
        skipWs();
        const start = i;
        if (i >= src.length || !isIdentStart(src[i]))
            return null;
        i++;
        while (i < src.length && (isIdentChar(src[i]) || src[i] == '-'))
            i++;
        // Trim any trailing '-' that could be an operator
        size_t end = i;
        while (end > start && src[end - 1] == '-')
            end--;
        i = end;
        return src[start .. i];
    }

    string parseString() @safe pure nothrow
    {
        skipWs();
        if (i >= src.length || src[i] != '"')
            return null;
        const start = i;
        i++;
        while (i < src.length && src[i] != '"')
        {
            if (src[i] == '\\' && i + 1 < src.length)
                i += 2;
            else
                i++;
        }
        if (i >= src.length)
        {
            makeErr("unterminated string literal");
            return null;
        }
        i++; // closing "
        return src[start .. i];
    }

    /// Scan balanced `@{ <D expression> }` block.
    string parseDExpr() @safe pure nothrow
    {
        skipWs();
        if (i + 1 >= src.length || src[i] != '@' || src[i + 1] != '{')
            return null;
        i += 2; // @{
        const exprStart = i;
        int depth = 1;
        while (i < src.length && depth > 0)
        {
            const c = src[i];
            // Line comment inside D splice
            if (c == '/' && i + 1 < src.length && src[i + 1] == '/')
            {
                i += 2;
                while (i < src.length && src[i] != '\n')
                    i++;
                continue;
            }
            // Block comment inside D splice
            if (c == '/' && i + 1 < src.length && src[i + 1] == '*')
            {
                i += 2;
                while (i + 1 < src.length && !(src[i] == '*' && src[i + 1] == '/'))
                    i++;
                if (i + 1 < src.length)
                    i += 2;
                else
                    i = src.length;
                continue;
            }
            // Double-quoted string
            if (c == '"')
            {
                i++;
                while (i < src.length && src[i] != '"')
                {
                    if (src[i] == '\\' && i + 1 < src.length)
                        i += 2;
                    else
                        i++;
                }
                if (i < src.length)
                    i++;
                continue;
            }
            // Backtick raw string
            if (c == '`')
            {
                i++;
                while (i < src.length && src[i] != '`')
                    i++;
                if (i < src.length)
                    i++;
                continue;
            }
            // Char literal
            if (c == '\'')
            {
                i++;
                while (i < src.length && src[i] != '\'')
                {
                    if (src[i] == '\\' && i + 1 < src.length)
                        i += 2;
                    else
                        i++;
                }
                if (i < src.length)
                    i++;
                continue;
            }
            if (c == '{')
                depth++;
            else if (c == '}')
            {
                depth--;
                if (depth == 0)
                {
                    auto expr = trimWs(src[exprStart .. i]);
                    i++; // closing }
                    if (!expr.length)
                    {
                        makeErr("empty D splice @{}");
                        return null;
                    }
                    return expr;
                }
            }
            i++;
        }
        makeErr("unclosed D splice @{");
        return null;
    }

    ParsedVal parseValue() @safe pure
    {
        skipWs();
        ParsedVal pv;
        if (i >= src.length)
        {
            makeErr("expected property value");
            return pv;
        }
        // Inline Pure D splice: @{ ... }
        if (i + 1 < src.length && src[i] == '@' && src[i + 1] == '{')
        {
            auto expr = parseDExpr();
            if (hasError)
                return pv;
            pv.kind = ValKind.Splice;
            pv.raw = expr;
            pv.ok = true;
            return pv;
        }
        // String literal
        if (src[i] == '"')
        {
            auto str = parseString();
            if (hasError)
                return pv;
            pv.kind = ValKind.Str;
            pv.raw = str;
            pv.ok = true;
            return pv;
        }
        // Hex color literal: #RGB, #RRGGBB, #RRGGBBAA
        if (src[i] == '#')
        {
            const start = i;
            i++;
            while (i < src.length && isHexChar(src[i]))
                i++;
            auto hex = src[start .. i];
            auto rgba = hexToColorRgba(hex);
            if (!rgba.length)
            {
                makeErr("invalid hex color '" ~ hex ~ "'");
                return pv;
            }
            pv.kind = ValKind.Color;
            pv.raw = rgba;
            pv.ok = true;
            return pv;
        }
        // Numeric literal with optional unit (px, lpx, pt, %)
        if (src[i] == '-' || src[i] == '+' || (src[i] >= '0' && src[i] <= '9'))
        {
            const start = i;
            if (src[i] == '-' || src[i] == '+')
                i++;
            bool any;
            while (i < src.length && ((src[i] >= '0' && src[i] <= '9') || src[i] == '.'))
            {
                any = true;
                i++;
            }
            if (!any)
            {
                makeErr("invalid numeric literal");
                return pv;
            }
            auto num = src[start .. i];
            string unit = "";
            if (i + 3 <= src.length && src[i .. i + 3] == "lpx")
            {
                unit = "lpx";
                i += 3;
            }
            else if (i + 2 <= src.length && src[i .. i + 2] == "px")
            {
                unit = "px";
                i += 2;
            }
            else if (i + 2 <= src.length && src[i .. i + 2] == "pt")
            {
                unit = "pt";
                i += 2;
            }
            else if (i < src.length && src[i] == '%')
            {
                unit = "%";
                i += 1;
            }
            pv.kind = ValKind.Num;
            pv.raw = num;
            pv.unit = unit;
            pv.ok = true;
            return pv;
        }
        // Identifier (bool, enum keyword, named color, callback symbol)
        auto id = parsePropIdent();
        if (id !is null)
        {
            auto named = namedColorRgba(id);
            if (named.length)
            {
                pv.kind = ValKind.Color;
                pv.raw = named;
            }
            else
            {
                pv.kind = ValKind.Ident;
                pv.raw = id;
            }
            pv.ok = true;
            return pv;
        }
        makeErr("unexpected character in property value");
        return pv;
    }

    string parseNode() @safe pure
    {
        skipWs();
        // Child inline Pure D splice: @{ ... }
        if (i + 1 < src.length && src[i] == '@' && src[i + 1] == '{')
        {
            auto expr = parseDExpr();
            if (hasError)
                return null;
            return "(" ~ expr ~ ")";
        }
        return parseElement();
    }

    string parseElement() @safe pure
    {
        auto tag = parseIdent();
        if (tag is null)
        {
            makeErr("expected element tag");
            return null;
        }

        skipWs();
        if (i >= src.length || src[i] != '{')
            return mapCtor(tag, null, null, null, null, false);

        i++; // {
        string textLit;
        string slotName;
        string mods;
        string kids;
        bool hasKids;
        while (true)
        {
            skipWs();
            if (i >= src.length)
            {
                makeErr("unclosed '{' block for " ~ tag);
                return null;
            }
            if (src[i] == '}')
            {
                i++;
                break;
            }
            // Inline D splice child inside block
            if (i + 1 < src.length && src[i] == '@' && src[i + 1] == '{')
            {
                auto child = parseDExpr();
                if (hasError)
                    return null;
                skipWs();
                if (i < src.length && (src[i] == ';' || src[i] == ','))
                    i++;
                if (hasKids)
                    kids ~= ", ";
                kids ~= "(" ~ child ~ ")";
                hasKids = true;
                continue;
            }
            // Lookahead: property `name:` vs nested element `Tag {` / `Tag`
            const save = i;
            auto name = parsePropIdent();
            skipWs();
            if (name !is null && i < src.length && src[i] == ':')
            {
                i++; // :
                auto val = parseValue();
                if (hasError)
                    return null;
                skipWs();
                if (i < src.length && (src[i] == ';' || src[i] == ','))
                    i++;

                const norm = normalizePropName(name);
                if (norm == "text")
                {
                    textLit = val.raw;
                }
                else if (norm == "name" && tag == "Slot")
                {
                    slotName = unquote(val.raw);
                }
                else if (norm == "style_class" || norm == "class")
                {
                    if (sheetExpr.length && vpExpr.length)
                    {
                        auto clsLit = val.kind == ValKind.Str ? val.raw : `"` ~ escapeDString(val.raw) ~ `"`;
                        mods ~= ".applyStyle(" ~ sheetExpr ~ ".resolve(" ~ clsLit ~ ", " ~ vpExpr ~ "))";
                    }
                }
                else
                {
                    auto m = mapProp(norm, val);
                    if (m.length)
                        mods ~= m;
                }
                continue;
            }
            // Nested element — rewind and parse
            i = save;
            auto child = parseNode();
            if (hasError)
                return null;
            skipWs();
            if (i < src.length && (src[i] == ';' || src[i] == ','))
                i++;
            if (hasKids)
                kids ~= ", ";
            kids ~= child;
            hasKids = true;
        }
        return mapCtor(tag, textLit, slotName, mods, kids, hasKids);
    }

    string mapCtor(string tag, string textLit, string slotName, string mods, string kids, bool hasKids) @safe pure
    {
        if (tag == "Slot")
        {
            if (slots !is null)
            {
                if (auto p = slotName in slots)
                {
                    if (p.length)
                        return "(" ~ *p ~ ")" ~ (mods ? mods : "");
                }
            }
            if (hasKids)
            {
                // If single fallback child, return it directly; otherwise wrap in VStack
                if (hasTopLevelComma(kids))
                    return "VStack(" ~ kids ~ ")" ~ (mods ? mods : "");
                return kids ~ (mods ? mods : "");
            }
            return "Spacer(0)" ~ (mods ? mods : "");
        }

        string base;
        switch (tag)
        {
        case "VStack":
        case "VerticalBox":
        case "Column":
            base = hasKids ? "VStack(" ~ kids ~ ")" : "VStack()";
            break;
        case "HStack":
        case "HorizontalBox":
        case "Row":
            base = hasKids ? "HStack(" ~ kids ~ ")" : "HStack()";
            break;
        case "FlowBox":
            base = hasKids ? "FlowBox(" ~ kids ~ ")" : "FlowBox()";
            break;
        case "Container":
        case "Rectangle":
        case "Box":
            base = hasKids ? "Container(" ~ kids ~ ")" : "Container()";
            break;
        case "ScrollView":
            base = hasKids ? "ScrollView(" ~ kids ~ ")" : "ScrollView()";
            break;
        case "Canvas":
            base = hasKids ? "Canvas(" ~ kids ~ ")" : "Canvas()";
            break;
        case "Text":
        case "Label":
            base = "Text(" ~ (textLit.length ? textLit : `""`) ~ ")";
            break;
        case "Button":
            base = "Button(" ~ (textLit.length ? textLit : `""`) ~ ")";
            break;
        case "TextField":
            base = "TextField(" ~ (textLit.length ? textLit : `""`) ~ ")";
            break;
        case "CheckBox":
            base = "CheckBox(" ~ (textLit.length ? textLit : `""`) ~ ")";
            break;
        case "Spacer":
            base = "Spacer()";
            break;
        default:
            // Custom component: Tag() or Tag(text), children via variadic @nogc .children(k1, k2)
            base = textLit.length ? tag ~ "(" ~ textLit ~ ")" : tag ~ "()";
            if (hasKids)
                mods ~= ".children(" ~ kids ~ ")";
            break;
        }
        return base ~ (mods ? mods : "");
    }
}

private string normalizePropName(string name) @safe pure
{
    char[] buf;
    bool changed;
    foreach (idx, c; name)
    {
        if (c == '-')
        {
            if (!changed)
            {
                buf = name.dup;
                changed = true;
            }
            buf[idx] = '_';
        }
    }
    return changed ? buf.idup : name;
}

private string mapLength(ParsedVal val) @safe pure
{
    if (val.kind == ValKind.Splice)
        return val.raw;
    if (val.kind == ValKind.Ident && val.raw == "auto")
        return "Length.auto_()";
    if (val.kind == ValKind.Num)
    {
        if (val.unit == "%")
            return "Length.percent(" ~ val.raw ~ ")";
        if (val.unit == "px" || val.unit == "lpx")
            return "Length.px(" ~ val.raw ~ ")";
        return val.raw;
    }
    if (val.kind == ValKind.Str)
    {
        auto s = unquote(val.raw);
        if (s == "auto")
            return "Length.auto_()";
        if (s.length > 1 && s[$ - 1] == '%')
            return "Length.percent(" ~ s[0 .. $ - 1] ~ ")";
        if (s.length > 3 && s[$ - 3 .. $] == "lpx")
            return "Length.px(" ~ s[0 .. $ - 3] ~ ")";
        if (s.length > 2 && s[$ - 2 .. $] == "px")
            return "Length.px(" ~ s[0 .. $ - 2] ~ ")";
    }
    return val.raw;
}

private string mapScalar(ParsedVal val) @safe pure
{
    if (val.kind == ValKind.Splice)
        return val.raw;
    if (val.kind == ValKind.Num)
        return val.raw;
    if (val.kind == ValKind.Str)
    {
        auto s = unquote(val.raw);
        if (s.length > 3 && s[$ - 3 .. $] == "lpx")
            return s[0 .. $ - 3];
        if (s.length > 2 && (s[$ - 2 .. $] == "px" || s[$ - 2 .. $] == "pt"))
            return s[0 .. $ - 2];
        return s;
    }
    return val.raw;
}

private string mapColor(ParsedVal val) @safe pure
{
    if (val.kind == ValKind.Splice || val.kind == ValKind.Color)
        return val.raw;
    if (val.kind == ValKind.Str)
    {
        auto s = unquote(val.raw);
        auto h = hexToColorRgba(s);
        if (h.length)
            return h;
        auto n = namedColorRgba(s);
        if (n.length)
            return n;
    }
    return val.raw;
}

private string mapProp(string norm, ParsedVal val) @safe pure
{
    if (!val.ok)
        return null;

    switch (norm)
    {
    case "spacing":
        return ".spacing(" ~ mapScalar(val) ~ ")";
    case "padding":
        return ".padding(" ~ mapScalar(val) ~ ")";
    case "padding_x":
        return ".paddingX(" ~ mapScalar(val) ~ ")";
    case "padding_y":
        return ".paddingY(" ~ mapScalar(val) ~ ")";
    case "width":
        return ".width(" ~ mapLength(val) ~ ")";
    case "height":
        return ".height(" ~ mapLength(val) ~ ")";
    case "min_width":
        return ".minWidth(" ~ mapLength(val) ~ ")";
    case "min_height":
        return ".minHeight(" ~ mapLength(val) ~ ")";
    case "max_width":
        return ".maxWidth(" ~ mapLength(val) ~ ")";
    case "max_height":
        return ".maxHeight(" ~ mapLength(val) ~ ")";
    case "flex_grow":
        return ".flexGrow(" ~ mapScalar(val) ~ ")";
    case "align_items":
        if (val.kind == ValKind.Splice)
            return ".alignItems(" ~ val.raw ~ ")";
        return ".alignItems(" ~ mapAlignItems(unquoteIfStr(val)) ~ ")";
    case "justify_content":
        if (val.kind == ValKind.Splice)
            return ".justifyContent(" ~ val.raw ~ ")";
        return ".justifyContent(" ~ mapJustifyContent(unquoteIfStr(val)) ~ ")";
    case "flex_wrap":
        if (val.kind == ValKind.Splice)
            return ".flexWrap(" ~ val.raw ~ ")";
        return ".flexWrap(" ~ mapFlexWrap(unquoteIfStr(val)) ~ ")";
    case "overflow":
        if (val.kind == ValKind.Splice)
            return ".overflow(" ~ val.raw ~ ")";
        return ".overflow(" ~ mapOverflow(unquoteIfStr(val)) ~ ")";
    case "font_size":
        return ".fontSize(" ~ mapScalar(val) ~ ")";
    case "bold":
        return ".bold(" ~ mapBool(val) ~ ")";
    case "font_family":
        return ".fontFamily(" ~ val.raw ~ ")";
    case "wrap":
        return ".wrap(" ~ mapBool(val) ~ ")";
    case "background":
    case "background_color":
        return ".background(" ~ mapColor(val) ~ ")";
    case "color":
    case "foreground":
        return ".color(" ~ mapColor(val) ~ ")";
    case "placeholder":
        return ".placeholder(" ~ val.raw ~ ")";
    case "checked":
        return ".checked(" ~ mapBool(val) ~ ")";
    case "password":
        return ".password(" ~ mapBool(val) ~ ")";
    case "multiline":
        return ".multiline(" ~ mapBool(val) ~ ")";
    case "clip_content":
        return ".clipContent(" ~ mapBool(val) ~ ")";
    case "focusable":
        return ".focusable(" ~ mapBool(val) ~ ")";
    case "focus_key":
        return ".focusKey(" ~ val.raw ~ ")";
    case "anchor_id":
    case "id":
        return ".anchorId(" ~ ensureQuotedIfIdent(val) ~ ")";
    case "touch_friendly":
        return ".touchFriendly(" ~ mapBool(val) ~ ")";
    case "draggable":
        return ".draggable(" ~ mapBool(val) ~ ")";
    case "show_grid":
        return ".showGrid(" ~ mapBool(val) ~ ")";
    case "middle_click_scroll":
        return ".middleClickScroll(" ~ mapBool(val) ~ ")";
    case "icon_size":
        return ".iconSize(" ~ mapScalar(val) ~ ")";
    case "image_alpha":
        return ".imageAlpha(" ~ mapScalar(val) ~ ")";
    case "cursor":
        if (val.kind == ValKind.Splice)
            return ".cursor(" ~ val.raw ~ ")";
        return ".cursor(" ~ mapCursor(unquoteIfStr(val)) ~ ")";
    case "custom_cursor":
        return ".customCursor(" ~ ensureQuotedIfIdent(val) ~ ")";
    case "style":
        return ".applyStyle(" ~ val.raw ~ ")";
    case "on_click":
        if (val.kind == ValKind.Splice)
            return ".onClick(" ~ val.raw ~ ")";
        return ".onClick(() { " ~ unquoteIfStr(val) ~ "(); })";
    case "on_context_menu":
        if (val.kind == ValKind.Splice)
            return ".onContextMenu(" ~ val.raw ~ ")";
        return ".onContextMenu(" ~ val.raw ~ ")";
    default:
        return "." ~ norm ~ "(" ~ val.raw ~ ")";
    }
}

private string mapBool(ParsedVal val) @safe pure
{
    if (val.kind == ValKind.Splice)
        return val.raw;
    auto s = toLowerAscii(unquoteIfStr(val));
    if (s == "true" || s == "1" || s == "yes")
        return "true";
    if (s == "false" || s == "0" || s == "no")
        return "false";
    return val.raw;
}

private string mapAlignItems(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "center":
        return "AlignItems.Center";
    case "end":
    case "flex-end":
    case "flex_end":
        return "AlignItems.End";
    case "stretch":
        return "AlignItems.Stretch";
    case "start":
    case "flex-start":
    case "flex_start":
    default:
        return "AlignItems.Start";
    }
}

private string mapJustifyContent(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "center":
        return "JustifyContent.Center";
    case "end":
    case "flex-end":
    case "flex_end":
        return "JustifyContent.End";
    case "space-between":
    case "space_between":
    case "spacebetween":
        return "JustifyContent.SpaceBetween";
    case "space-around":
    case "space_around":
    case "spacearound":
        return "JustifyContent.SpaceAround";
    case "start":
    case "flex-start":
    case "flex_start":
    default:
        return "JustifyContent.Start";
    }
}

private string mapFlexWrap(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "wrap":
    case "true":
        return "FlexWrap.Wrap";
    case "nowrap":
    case "no_wrap":
    case "false":
    default:
        return "FlexWrap.NoWrap";
    }
}

private string mapOverflow(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "clip":
    case "hidden":
    case "scroll":
        return "Overflow.clip";
    case "visible":
    default:
        return "Overflow.visible";
    }
}

private string mapCursor(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "ibeam":
    case "text":
        return "CursorShape.IBeam";
    case "pointer":
    case "hand":
        return "CursorShape.Pointer";
    case "grab":
        return "CursorShape.Grab";
    case "grabbing":
        return "CursorShape.Grabbing";
    case "ew-resize":
    case "ew_resize":
        return "CursorShape.ResizeEW";
    case "ns-resize":
    case "ns_resize":
        return "CursorShape.ResizeNS";
    default:
        return "CursorShape.Default";
    }
}

private string ensureQuotedIfIdent(ParsedVal val) @safe pure
{
    if (val.kind == ValKind.Ident)
        return `"` ~ escapeDString(val.raw) ~ `"`;
    return val.raw;
}

private string unquoteIfStr(ParsedVal val) @safe pure nothrow
{
    return val.kind == ValKind.Str ? unquote(val.raw) : val.raw;
}

private string unquote(string s) @safe pure nothrow
{
    if (s.length >= 2 && s[0] == '"' && s[$ - 1] == '"')
        return s[1 .. $ - 1];
    return s;
}

private string hexToColorRgba(string hex) @safe pure
{
    if (!hex.length || hex[0] != '#')
        return null;
    auto h = hex[1 .. $];
    if (h.length == 3)
    {
        const r = hexVal(h[0]);
        const g = hexVal(h[1]);
        const b = hexVal(h[2]);
        if (r < 0 || g < 0 || b < 0)
            return null;
        return "ColorRgba(" ~ to!string(r * 17) ~ ", " ~ to!string(g * 17) ~ ", "
            ~ to!string(b * 17) ~ ", 255)";
    }
    if (h.length == 6 || h.length == 8)
    {
        int[8] d;
        foreach (k; 0 .. h.length)
        {
            d[k] = hexVal(h[k]);
            if (d[k] < 0)
                return null;
        }
        const r = d[0] * 16 + d[1];
        const g = d[2] * 16 + d[3];
        const b = d[4] * 16 + d[5];
        const a = h.length == 8 ? (d[6] * 16 + d[7]) : 255;
        return "ColorRgba(" ~ to!string(r) ~ ", " ~ to!string(g) ~ ", "
            ~ to!string(b) ~ ", " ~ to!string(a) ~ ")";
    }
    return null;
}

private string namedColorRgba(string name) @safe pure
{
    switch (toLowerAscii(name))
    {
    case "transparent":
        return "ColorRgba(0, 0, 0, 0)";
    case "white":
        return "ColorRgba(255, 255, 255, 255)";
    case "black":
        return "ColorRgba(0, 0, 0, 255)";
    case "red":
        return "ColorRgba(220, 38, 38, 255)";
    case "green":
        return "ColorRgba(22, 163, 74, 255)";
    case "blue":
        return "ColorRgba(37, 99, 235, 255)";
    case "gray":
    case "grey":
        return "ColorRgba(107, 114, 128, 255)";
    case "yellow":
        return "ColorRgba(234, 179, 8, 255)";
    case "orange":
        return "ColorRgba(249, 115, 22, 255)";
    case "purple":
        return "ColorRgba(147, 51, 234, 255)";
    case "cyan":
        return "ColorRgba(6, 182, 212, 255)";
    default:
        return null;
    }
}

private int hexVal(char c) @safe @nogc pure nothrow
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return 10 + (c - 'a');
    if (c >= 'A' && c <= 'F')
        return 10 + (c - 'A');
    return -1;
}

private bool isHexChar(char c) @safe @nogc pure nothrow
{
    return hexVal(c) >= 0;
}

private bool isIdentStart(char c) @safe @nogc pure nothrow
{
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

private bool isIdentChar(char c) @safe @nogc pure nothrow
{
    return isIdentStart(c) || (c >= '0' && c <= '9');
}

private string trimWs(string s) @safe @nogc pure nothrow
{
    size_t a = 0;
    size_t b = s.length;
    while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\n' || s[a] == '\r'))
        a++;
    while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\n' || s[b - 1] == '\r'))
        b--;
    return s[a .. b];
}

private string toLowerAscii(string s) @safe pure
{
    char[] buf;
    bool changed;
    foreach (idx, c; s)
    {
        if (c >= 'A' && c <= 'Z')
        {
            if (!changed)
            {
                buf = s.dup;
                changed = true;
            }
            buf[idx] = cast(char)(c + ('a' - 'A'));
        }
    }
    return changed ? buf.idup : s;
}

private string escapeDString(string s) @safe pure
{
    string out_;
    foreach (c; s)
    {
        if (c == '\\')
            out_ ~= `\\`;
        else if (c == '"')
            out_ ~= `\"`;
        else if (c == '\n')
            out_ ~= `\n`;
        else if (c == '\r')
            out_ ~= `\r`;
        else
            out_ ~= c;
    }
    return out_;
}

private bool hasTopLevelComma(string s) @safe @nogc pure nothrow
{
    int parens = 0;
    int braces = 0;
    bool inStr = false;
    for (size_t i = 0; i < s.length; i++)
    {
        const c = s[i];
        if (inStr)
        {
            if (c == '\\' && i + 1 < s.length)
                i++;
            else if (c == '"')
                inStr = false;
            continue;
        }
        if (c == '"')
            inStr = true;
        else if (c == '(')
            parens++;
        else if (c == ')')
            parens--;
        else if (c == '{')
            braces++;
        else if (c == '}')
            braces--;
        else if (c == ',' && parens == 0 && braces == 0)
            return true;
    }
    return false;
}

unittest
{
    enum code = compileMarkup(`
        VStack {
            spacing: 12;
            Text { text: "Hello"; bold: true; font_size: 16; }
            Button { text: "Save"; on_click: saveProfile; }
        }
    `);
    assert(code.length > 0);
    assert(code[0 .. 6] == "VStack");
}

unittest
{
    // 3-level bidirectional nesting: Pure D DSL -> CTFE markup -> @{ Pure D DSL } -> CTFE markup
    import dew.app : App;
    import dew.arena : Arena;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl : ArenaUi, beginUi, endUi, Button, Canvas, CheckBox, FlowBox, HStack,
        ScrollView, Text, TextField, VStack, Widget;
    import dew.node : NodeKind;
    import dew.units : AlignItems, FlexWrap, JustifyContent, Length, Overflow;
    import dew.input : CursorShape;
    import dew.style : compileStyleSheet;
    import dew.responsive : ViewportMetrics;

    int clicks = 0;
    void saveProfile() @safe
    {
        clicks++;
    }

    App app;
    beginUi(app.ui);
    scope (exit)
        endUi();

    Widget innerCard() @safe
    {
        return mixin(uiMarkup!`
            HStack {
                /* block comment */
                spacing: 6px;
                background: #1e293b;
                align-items: center;
                justify-content: space-between;
                overflow: clip;
                Text { text: "Inner"; color: white; font-size: 12px; }
                Button { text: "Hit"; on-click: saveProfile; }
            }
        `);
    }

    auto midMarkup = mixin(uiMarkup!(`
        VStack {
            spacing: 10;
            width: 100%;
            min-width: 120px;
            Text { text: @{ "Dynamic Title" }; bold: true; font-size: @{ 14 + 4 }; }
            @{ innerCard() }
            Slot { name: "actions"; Text { text: "Default"; } }
            Slot { name: "fallback_slot"; Text { text: "Fallback"; } }
        }
    `, [
        "actions": `CheckBox("Auto", true).anchorId("chk-auto")`,
    ]));

    app.setRoot(VStack(
        Text("Outer Pure D"),
        midMarkup,
        FlowBox(
            TextField("abc").placeholder("Search"),
            ScrollView(Canvas().showGrid(true).height(60))
        )
    ).padding(8));

    app.backend = new SoftwareBackend(480, 320);
    app.resize(480, 320);
    app.frame();

    bool sawDynamic, sawInner, sawAuto, sawFallback, sawHit;
    float bx = 0, by = 0, bw = 0, bh = 0;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.text == "Dynamic Title" && n.fontSize == 18)
            sawDynamic = true;
        if (n.text == "Inner")
            sawInner = true;
        if (n.anchorId == "chk-auto" && n.kind == NodeKind.CheckBox && n.checked)
            sawAuto = true;
        if (n.text == "Fallback")
            sawFallback = true;
        if (n.kind == NodeKind.Button && n.text == "Hit")
        {
            sawHit = true;
            bx = n.x;
            by = n.y;
            bw = n.w;
            bh = n.h;
        }
    }
    assert(sawDynamic && sawInner && sawAuto && sawFallback && sawHit);

    // Trigger click via pointer down+up
    import dew.event : touchDown, touchUp;
    app.pointer(touchDown(bx + bw * 0.5f, by + bh * 0.5f, 1));
    app.pointer(touchUp(bx + bw * 0.5f, by + bh * 0.5f, 1));
    assert(clicks == 1);

    // Styled markup integration with dew.style
    enum sheet = compileStyleSheet(`
        class card {
            padding 12
            spacing 6
            background #334155
        }
    `);
    const vp = ViewportMetrics(1280, 720, 1.0f);
    auto styled = mixin(uiMarkupStyled!(`
        VStack {
            class: "card";
            Text { text: "Styled"; }
        }
    `, "sheet", "vp"));
    assert(app.ui.store[styled.id].padding == 12);
    assert(app.ui.store[styled.id].spacing == 6);
    assert(app.ui.store[styled.id].bgColor == ColorRgba(0x33, 0x41, 0x55, 255));

    // Fully @nogc nothrow markup + nested D splice via ArenaUi
    @trusted @nogc nothrow void testNoGcMarkup()
    {
        Arena arena;
        auto aui = ArenaUi(&arena);
        aui.beginFrame();
        with (aui)
        {
            auto tree = mixin(uiMarkup!`
                VStack {
                    spacing: 8;
                    Text { text: "NoGC"; bold: true; }
                    @{ HStack(Text("NestedD"), Button("Go")).spacing(4) }
                }
            `);
            assert(tree.id.valid);
            assert(aui.store.length == 5);
        }
    }
    testNoGcMarkup();
}
