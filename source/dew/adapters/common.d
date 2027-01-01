/**
 * Shared adapter intermediate representation (IR), CTFE XML/JSX parser,
 * CTFE CSS/USS/RCSS stylesheet engine, markup emitter, and runtime builder.
 */
module dew.adapters.common;

import dew.display_list : ColorRgba;
import dew.dsl;
import dew.input : ClickHandler, CursorShape;
import dew.node : NodeKind;
import dew.units : AlignItems, FlexWrap, JustifyContent, Length, Overflow;
import std.conv : to;

/// Single property attached to an `AdapterNode`.
struct AdapterProp
{
    string name;
    string value;
    bool isRawExpr;
    bool isString;
    bool isCallback;
}

/// Format-agnostic UI node IR emitted by every adapter parser.
struct AdapterNode
{
    string tag = "Container";
    string text;
    AdapterProp[] props;
    AdapterNode[] children;
    string rawDExpr;

    // Metadata for stylesheet matching (not emitted directly unless mapped to props)
    string idAttr;
    string[] classes;

    void setProp(string name, string value, bool isString = false,
        bool isRawExpr = false, bool isCallback = false) @safe pure
    {
        foreach (ref p; props)
        {
            if (p.name == name)
            {
                p.value = value;
                p.isString = isString;
                p.isRawExpr = isRawExpr;
                p.isCallback = isCallback;
                return;
            }
        }
        props ~= AdapterProp(name, value, isRawExpr, isString, isCallback);
    }

    bool hasProp(string name) const @safe @nogc pure nothrow
    {
        foreach (ref p; props)
            if (p.name == name)
                return true;
        return false;
    }

    string getProp(string name) const @safe @nogc pure nothrow
    {
        foreach (ref p; props)
            if (p.name == name)
                return p.value;
        return null;
    }

    void addClass(string cls) @safe pure
    {
        auto c = trimAscii(cls);
        if (!c.length)
            return;
        foreach (existing; classes)
            if (existing == c)
                return;
        classes ~= c;
    }

    void addClasses(string classList) @safe pure
    {
        size_t i = 0;
        while (i < classList.length)
        {
            while (i < classList.length && isWs(classList[i]))
                i++;
            const start = i;
            while (i < classList.length && !isWs(classList[i]))
                i++;
            if (i > start)
                addClass(classList[start .. i]);
        }
    }
}

/// Serialize an `AdapterNode` tree into canonical Dew CTFE markup.
string emitMarkup(const ref AdapterNode node, size_t indent = 0) @safe pure
{
    string pad = makeIndent(indent);
    if (node.rawDExpr.length)
        return pad ~ "@{ " ~ node.rawDExpr ~ " }\n";

    string out_;
    out_ ~= pad ~ (node.tag.length ? node.tag : "Container") ~ " {\n";
    string inner = makeIndent(indent + 2);

    if (node.text.length)
        out_ ~= inner ~ `text: "` ~ escapeMarkupString(node.text) ~ `";` ~ "\n";

    foreach (ref p; node.props)
    {
        if (!p.name.length)
            continue;
        if (p.isRawExpr)
            out_ ~= inner ~ p.name ~ ": @{ " ~ p.value ~ " };\n";
        else if (p.isCallback)
            out_ ~= inner ~ p.name ~ ": " ~ p.value ~ ";\n";
        else if (p.isString)
            out_ ~= inner ~ p.name ~ `: "` ~ escapeMarkupString(p.value) ~ `";` ~ "\n";
        else
            out_ ~= inner ~ p.name ~ ": " ~ p.value ~ ";\n";
    }

    foreach (ref ch; node.children)
        out_ ~= emitMarkup(ch, indent + 2);

    out_ ~= pad ~ "}\n";
    return out_;
}

/// Build a runtime `Widget` tree from an `AdapterNode` using the active `beginUi` builder.
Widget buildAdapterTree(const ref AdapterNode node, const(ClickHandler[string]) handlers = null) @safe
{
    Widget[] kids;
    kids.reserve(node.children.length);
    foreach (ref ch; node.children)
        kids ~= buildAdapterTree(ch, handlers);

    Widget w;
    switch (node.tag)
    {
    case "VStack":
    case "VerticalBox":
    case "Column":
        w = VStack(kids);
        break;
    case "HStack":
    case "HorizontalBox":
    case "Row":
        w = HStack(kids);
        break;
    case "FlowBox":
        w = FlowBox(kids);
        break;
    case "ScrollView":
        w = ScrollView(kids);
        break;
    case "Canvas":
        w = Canvas(kids);
        break;
    case "Text":
    case "Label":
        w = Text(node.text);
        break;
    case "Button":
        w = Button(node.text);
        break;
    case "TextField":
        w = TextField(node.text);
        break;
    case "CheckBox":
        w = CheckBox(node.text);
        break;
    case "Spacer":
        w = Spacer();
        break;
    case "Container":
    case "Rectangle":
    case "Box":
    default:
        w = Container(kids);
        break;
    }

    foreach (ref p; node.props)
    {
        applyPropToWidget(w, p, handlers);
    }
    return w;
}

private void applyPropToWidget(ref Widget w, const ref AdapterProp p,
    const(ClickHandler[string]) handlers) @safe
{
    switch (p.name)
    {
    case "spacing":
        w = w.spacing(parseFloatSafe(p.value));
        break;
    case "padding":
        w = w.padding(parseFloatSafe(p.value));
        break;
    case "padding_x":
    case "padding-x":
        w = w.paddingX(parseFloatSafe(p.value));
        break;
    case "padding_y":
    case "padding-y":
        w = w.paddingY(parseFloatSafe(p.value));
        break;
    case "width":
        w = w.width(parseLengthSafe(p.value));
        break;
    case "height":
        w = w.height(parseLengthSafe(p.value));
        break;
    case "min_width":
    case "min-width":
        w = w.minWidth(parseLengthSafe(p.value));
        break;
    case "min_height":
    case "min-height":
        w = w.minHeight(parseLengthSafe(p.value));
        break;
    case "max_width":
    case "max-width":
        w = w.maxWidth(parseLengthSafe(p.value));
        break;
    case "max_height":
    case "max-height":
        w = w.maxHeight(parseLengthSafe(p.value));
        break;
    case "flex_grow":
    case "flex-grow":
        w = w.flexGrow(parseFloatSafe(p.value));
        break;
    case "font_size":
    case "font-size":
        w = w.fontSize(parseFloatSafe(p.value));
        break;
    case "bold":
        w = w.bold(parseBoolSafe(p.value));
        break;
    case "wrap":
        w = w.wrap(parseBoolSafe(p.value));
        break;
    case "font_family":
    case "font-family":
        w = w.fontFamily(p.value);
        break;
    case "placeholder":
        w = w.placeholder(p.value);
        break;
    case "checked":
        w = w.checked(parseBoolSafe(p.value));
        break;
    case "password":
        w = w.password(parseBoolSafe(p.value));
        break;
    case "multiline":
        w = w.multiline(parseBoolSafe(p.value));
        break;
    case "clip_content":
    case "clip-content":
        w = w.clipContent(parseBoolSafe(p.value));
        break;
    case "focusable":
        w = w.focusable(parseBoolSafe(p.value));
        break;
    case "focus_key":
    case "focus-key":
        w = w.focusKey(p.value);
        break;
    case "anchor_id":
    case "anchor-id":
    case "id":
        w = w.anchorId(p.value);
        break;
    case "show_grid":
    case "show-grid":
        w = w.showGrid(parseBoolSafe(p.value));
        break;
    case "align_items":
    case "align-items":
        w = w.alignItems(parseAlignSafe(p.value));
        break;
    case "justify_content":
    case "justify-content":
        w = w.justifyContent(parseJustifySafe(p.value));
        break;
    case "flex_wrap":
    case "flex-wrap":
        w = w.flexWrap((toLowerAscii(p.value) == "wrap" || toLowerAscii(p.value) == "true")
            ? FlexWrap.Wrap : FlexWrap.NoWrap);
        break;
    case "overflow":
        const ov = toLowerAscii(p.value);
        w = w.overflow((ov == "clip" || ov == "hidden" || ov == "scroll")
            ? Overflow.clip : Overflow.visible);
        break;
    case "background":
    case "background_color":
    case "background-color":
        ColorRgba col;
        if (tryParseColor(p.value, col))
            w = w.background(col);
        break;
    case "color":
    case "foreground":
        ColorRgba col;
        if (tryParseColor(p.value, col))
            w = w.color(col);
        break;
    case "cursor":
        w = w.cursor(parseCursorSafe(p.value));
        break;
    case "on_click":
    case "on-click":
        if (handlers !is null)
        {
            if (auto h = p.value in handlers)
                w = w.onClick(*h);
        }
        break;
    default:
        break;
    }
}

// ===========================================================================
// Shared CTFE XML / HTML / JSX parser
// ===========================================================================

struct XmlAttr
{
    string name;
    string value;
    bool isBracedExpr;
}

struct XmlNode
{
    string tag;        /// Element tag name (empty for text/expr nodes)
    string text;       /// Non-empty when isText or isExpr
    bool isText;
    bool isExpr;       /// JSX `{expr}` child
    bool isFragment;   /// JSX `<>...</>`
    XmlAttr[] attrs;
    XmlNode[] children;

    string getAttr(string name) const @safe @nogc pure nothrow
    {
        foreach (ref a; attrs)
            if (a.name == name)
                return a.value;
        return null;
    }

    bool hasAttr(string name) const @safe @nogc pure nothrow
    {
        foreach (ref a; attrs)
            if (a.name == name)
                return true;
        return false;
    }
}

/// Parse an XML/HTML/JSX document into top-level `XmlNode[]`.
XmlNode[] parseXmlElements(string src, bool allowJsxBraces = false) @safe pure
{
    size_t i = 0;
    return parseXmlChildren(src, i, null, allowJsxBraces);
}

/// Parse an XML/HTML/JSX document returning its first root element (or synthetic fragment).
XmlNode parseXmlDocument(string src, bool allowJsxBraces = false) @safe pure
{
    auto nodes = parseXmlElements(src, allowJsxBraces);
    XmlNode[] elems;
    foreach (ref n; nodes)
    {
        if (!n.isText && (n.tag.length || n.isFragment || n.isExpr))
            elems ~= n;
    }
    if (elems.length == 1)
        return elems[0];
    XmlNode root;
    root.tag = "Container";
    root.isFragment = true;
    root.children = elems;
    return root;
}

private XmlNode[] parseXmlChildren(string s, ref size_t i, string stopTag, bool allowJsx) @safe pure
{
    XmlNode[] kids;
    while (i < s.length)
    {
        if (s[i] == '<')
        {
            // XML comment <!-- ... -->
            if (i + 3 < s.length && s[i .. i + 4] == "<!--")
            {
                i += 4;
                while (i + 2 < s.length && s[i .. i + 3] != "-->")
                    i++;
                if (i + 2 < s.length)
                    i += 3;
                else
                    i = s.length;
                continue;
            }
            // Processing instruction <? ... ?>
            if (i + 1 < s.length && s[i + 1] == '?')
            {
                i += 2;
                while (i + 1 < s.length && s[i .. i + 2] != "?>")
                    i++;
                if (i + 1 < s.length)
                    i += 2;
                else
                    i = s.length;
                continue;
            }
            // <!DOCTYPE ...> or <![CDATA[ ... ]]>
            if (i + 1 < s.length && s[i + 1] == '!')
            {
                if (i + 8 < s.length && s[i .. i + 9] == "<![CDATA[")
                {
                    i += 9;
                    const cs = i;
                    while (i + 2 < s.length && s[i .. i + 3] != "]]>")
                        i++;
                    XmlNode tn;
                    tn.isText = true;
                    tn.text = s[cs .. i];
                    kids ~= tn;
                    if (i + 2 < s.length)
                        i += 3;
                    continue;
                }
                i += 2;
                while (i < s.length && s[i] != '>')
                    i++;
                if (i < s.length)
                    i++;
                continue;
            }
            // Closing tag </Tag> or </>
            if (i + 1 < s.length && s[i + 1] == '/')
            {
                i += 2;
                while (i < s.length && isWs(s[i]))
                    i++;
                const ts = i;
                while (i < s.length && s[i] != '>' && !isWs(s[i]))
                    i++;
                auto closeName = s[ts .. i];
                while (i < s.length && s[i] != '>')
                    i++;
                if (i < s.length)
                    i++;
                if (stopTag is null || closeName == stopTag || (stopTag == "" && closeName == ""))
                    return kids;
                // Mismatched close tag — continue conservatively
                return kids;
            }
            // JSX fragment open <>
            if (allowJsx && i + 1 < s.length && s[i + 1] == '>')
            {
                i += 2;
                XmlNode frag;
                frag.tag = "";
                frag.isFragment = true;
                frag.children = parseXmlChildren(s, i, "", true);
                kids ~= frag;
                continue;
            }
            // Opening tag <Tag ...> or <Tag ... />
            i++; // <
            while (i < s.length && isWs(s[i]))
                i++;
            const ts = i;
            while (i < s.length && !isWs(s[i]) && s[i] != '>' && s[i] != '/')
                i++;
            auto tag = s[ts .. i];
            XmlNode el;
            el.tag = tag;
            while (i < s.length)
            {
                while (i < s.length && isWs(s[i]))
                    i++;
                if (i >= s.length || s[i] == '>' || s[i] == '/')
                    break;
                const an = i;
                while (i < s.length && s[i] != '=' && !isWs(s[i]) && s[i] != '>' && s[i] != '/')
                    i++;
                auto attrName = s[an .. i];
                if (!attrName.length)
                {
                    i++;
                    continue;
                }
                while (i < s.length && isWs(s[i]))
                    i++;
                XmlAttr a;
                a.name = attrName;
                if (i < s.length && s[i] == '=')
                {
                    i++; // =
                    while (i < s.length && isWs(s[i]))
                        i++;
                    if (i < s.length && (s[i] == '"' || s[i] == '\''))
                    {
                        const q = s[i++];
                        const vs = i;
                        while (i < s.length && s[i] != q)
                            i++;
                        a.value = decodeXmlEntities(s[vs .. i]);
                        if (i < s.length)
                            i++;
                    }
                    else if (allowJsx && i < s.length && s[i] == '{')
                    {
                        a.value = scanBalancedBraces(s, i);
                        a.isBracedExpr = true;
                    }
                    else
                    {
                        const vs = i;
                        while (i < s.length && !isWs(s[i]) && s[i] != '>' && s[i] != '/')
                            i++;
                        a.value = s[vs .. i];
                    }
                }
                else
                {
                    a.value = "true";
                }
                el.attrs ~= a;
            }
            bool selfClosing = false;
            if (i < s.length && s[i] == '/')
            {
                selfClosing = true;
                i++;
            }
            if (i < s.length && s[i] == '>')
                i++;
            if (!selfClosing)
            {
                // Raw text inside <style> or <script> tags
                const lt = toLowerAscii(tag);
                if (lt == "style" || lt == "script")
                {
                    const rs = i;
                    auto closeSeq = "</" ~ tag;
                    while (i < s.length)
                    {
                        if (i + closeSeq.length <= s.length
                            && toLowerAscii(s[i .. i + closeSeq.length]) == toLowerAscii(closeSeq))
                        {
                            break;
                        }
                        i++;
                    }
                    XmlNode raw;
                    raw.isText = true;
                    raw.text = s[rs .. i];
                    el.children ~= raw;
                    if (i < s.length)
                    {
                        while (i < s.length && s[i] != '>')
                            i++;
                        if (i < s.length)
                            i++;
                    }
                }
                else
                {
                    el.children = parseXmlChildren(s, i, tag, allowJsx);
                }
            }
            kids ~= el;
            continue;
        }
        // JSX `{expr}` or `{/* comment */}`
        if (allowJsx && s[i] == '{')
        {
            auto inner = trimAscii(scanBalancedBraces(s, i));
            if (!inner.length || (inner.length >= 4 && inner[0 .. 2] == "/*" && inner[$ - 2 .. $] == "*/"))
                continue;
            XmlNode ex;
            ex.isExpr = true;
            ex.text = inner;
            kids ~= ex;
            continue;
        }
        // Text node
        const ts = i;
        while (i < s.length && s[i] != '<' && (!allowJsx || s[i] != '{'))
            i++;
        auto txt = collapseTextWs(decodeXmlEntities(s[ts .. i]));
        if (txt.length)
        {
            XmlNode tn;
            tn.isText = true;
            tn.text = txt;
            kids ~= tn;
        }
    }
    return kids;
}

/// Scan `{ ... }` handling nested braces and quoted strings; advances `i` past closing `}`.
string scanBalancedBraces(string s, ref size_t i) @safe pure nothrow
{
    if (i >= s.length || s[i] != '{')
        return null;
    i++; // {
    const start = i;
    int depth = 1;
    while (i < s.length && depth > 0)
    {
        const c = s[i];
        if (c == '/' && i + 1 < s.length && s[i + 1] == '/')
        {
            i += 2;
            while (i < s.length && s[i] != '\n')
                i++;
            continue;
        }
        if (c == '/' && i + 1 < s.length && s[i + 1] == '*')
        {
            i += 2;
            while (i + 1 < s.length && !(s[i] == '*' && s[i + 1] == '/'))
                i++;
            if (i + 1 < s.length)
                i += 2;
            else
                i = s.length;
            continue;
        }
        if (c == '"' || c == '\'' || c == '`')
        {
            const q = c;
            i++;
            while (i < s.length && s[i] != q)
            {
                if (q != '`' && s[i] == '\\' && i + 1 < s.length)
                    i += 2;
                else
                    i++;
            }
            if (i < s.length)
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
                auto res = s[start .. i];
                i++;
                return res;
            }
        }
        i++;
    }
    return s[start .. i];
}

// ===========================================================================
// Shared CTFE CSS / USS / RCSS engine
// ===========================================================================

struct CssDecl
{
    string prop;
    string value;
}

struct CssRule
{
    string selector;
    int specificity;
    CssDecl[] decls;
}

/// Strip `/* ... */` comments from CSS/USS/RCSS text.
string stripBlockComments(string src) @safe pure
{
    string out_;
    size_t i = 0;
    while (i < src.length)
    {
        if (i + 1 < src.length && src[i] == '/' && src[i + 1] == '*')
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
        out_ ~= src[i++];
    }
    return out_;
}

/// Parse inline declarations (`flex-direction: row; gap: 8px;`).
CssDecl[] parseCssDecls(string src) @safe pure
{
    auto clean = stripBlockComments(src);
    CssDecl[] decls;
    size_t i = 0;
    while (i < clean.length)
    {
        while (i < clean.length && (isWs(clean[i]) || clean[i] == ';'))
            i++;
        if (i >= clean.length)
            break;
        const ks = i;
        while (i < clean.length && clean[i] != ':' && clean[i] != ';')
            i++;
        if (i >= clean.length || clean[i] != ':')
            continue;
        auto key = toLowerAscii(trimAscii(clean[ks .. i]));
        i++; // :
        const vs = i;
        int parens = 0;
        while (i < clean.length)
        {
            if (clean[i] == '(')
                parens++;
            else if (clean[i] == ')' && parens > 0)
                parens--;
            else if (clean[i] == ';' && parens == 0)
                break;
            i++;
        }
        auto val = trimAscii(clean[vs .. i]);
        if (i < clean.length && clean[i] == ';')
            i++;
        if (key.length && val.length)
            decls ~= CssDecl(key, val);
    }
    return decls;
}

/// Parse a CSS / USS / RCSS stylesheet into selector rules with specificity.
CssRule[] parseCssRules(string src) @safe pure
{
    auto clean = stripBlockComments(src);
    CssRule[] rules;
    size_t i = 0;
    while (i < clean.length)
    {
        while (i < clean.length && isWs(clean[i]))
            i++;
        if (i >= clean.length)
            break;
        const ss = i;
        while (i < clean.length && clean[i] != '{')
            i++;
        if (i >= clean.length)
            break;
        auto selGroup = trimAscii(clean[ss .. i]);
        auto body_ = scanBalancedBraces(clean, i);
        if (!selGroup.length || selGroup[0] == '@')
            continue;
        auto decls = parseCssDecls(body_);
        if (!decls.length)
            continue;
        // Split comma-separated selectors
        size_t j = 0;
        while (j < selGroup.length)
        {
            const start = j;
            while (j < selGroup.length && selGroup[j] != ',')
                j++;
            auto sel = trimAscii(selGroup[start .. j]);
            if (j < selGroup.length && selGroup[j] == ',')
                j++;
            if (sel.length)
                rules ~= CssRule(sel, computeSelectorSpecificity(sel), decls);
        }
    }
    return rules;
}

private int computeSelectorSpecificity(string sel) @safe pure nothrow
{
    int spec = 0;
    for (size_t i = 0; i < sel.length; i++)
    {
        const c = sel[i];
        if (c == '#')
        {
            spec += 100;
            i++;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            i--;
        }
        else if (c == '.')
        {
            spec += 10;
            i++;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            i--;
        }
        else if (isIdentStart(c))
        {
            spec += 1;
            i++;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            i--;
        }
    }
    return spec;
}

/// Match a simple selector (`tag`, `.class`, `#id`, `tag.class`, `tag#id`, `*`) against a node.
bool selectorMatches(string selector, string rawTag, const ref AdapterNode node) @safe pure
{
    auto sel = trimAscii(selector);
    if (!sel.length)
        return false;
    // If descendant selector, match against the last segment
    size_t lastSpace = size_t.max;
    foreach (idx, c; sel)
        if (isWs(c) || c == '>')
            lastSpace = idx;
    if (lastSpace != size_t.max)
        sel = trimAscii(sel[lastSpace + 1 .. $]);
    if (sel == "*")
        return true;

    string reqTag;
    string reqId;
    string[] reqClasses;
    size_t i = 0;
    while (i < sel.length)
    {
        if (sel[i] == ':')
            break; // skip pseudo-class suffix matching conservatively
        if (sel[i] == '#')
        {
            i++;
            const s = i;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            reqId = sel[s .. i];
        }
        else if (sel[i] == '.')
        {
            i++;
            const s = i;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            reqClasses ~= sel[s .. i];
        }
        else if (isSelChar(sel[i]))
        {
            const s = i;
            while (i < sel.length && isSelChar(sel[i]))
                i++;
            reqTag = sel[s .. i];
        }
        else
            i++;
    }

    if (reqTag.length && toLowerAscii(reqTag) != toLowerAscii(rawTag)
        && toLowerAscii(reqTag) != toLowerAscii(node.tag))
        return false;
    if (reqId.length && reqId != node.idAttr)
        return false;
    foreach (rc; reqClasses)
    {
        bool found;
        foreach (nc; node.classes)
            if (nc == rc)
            {
                found = true;
                break;
            }
        if (!found)
            return false;
    }
    return true;
}

/// Apply matching CSS/USS/RCSS rules + inline style declarations onto an `AdapterNode`.
void applyCssToAdapterNode(ref AdapterNode node, string rawTag,
    const(CssRule)[] rules, const(CssDecl)[] inlineDecls = null) @safe pure
{
    struct Matched
    {
        int spec;
        size_t ord;
        const(CssDecl)[] decls;
    }
    Matched[] matched;
    size_t ord = 0;
    foreach (ref r; rules)
    {
        if (selectorMatches(r.selector, rawTag, node))
            matched ~= Matched(r.specificity, ord++, r.decls);
    }
    if (inlineDecls.length)
        matched ~= Matched(1000, ord++, inlineDecls);

    // Insertion sort by (specificity, source order)
    for (size_t i = 1; i < matched.length; i++)
    {
        auto key = matched[i];
        size_t j = i;
        while (j > 0 && (matched[j - 1].spec > key.spec
            || (matched[j - 1].spec == key.spec && matched[j - 1].ord > key.ord)))
        {
            matched[j] = matched[j - 1];
            j--;
        }
        matched[j] = key;
    }

    foreach (ref m; matched)
    {
        foreach (ref d; m.decls)
            applySingleCssDecl(node, d.prop, d.value);
    }
}

/// Apply one CSS/USS/RCSS property declaration to an `AdapterNode`.
void applySingleCssDecl(ref AdapterNode node, string rawProp, string rawVal) @safe pure
{
    auto prop = toLowerAscii(rawProp);
    auto val = trimAscii(rawVal);
    if (!prop.length || !val.length)
        return;

    switch (prop)
    {
    case "flex-direction":
    case "flex_direction":
    case "flexdirection":
        auto lv = toLowerAscii(val);
        if (node.tag == "Container" || node.tag == "VStack" || node.tag == "HStack")
        {
            if (lv == "row" || lv == "row-reverse")
                node.tag = "HStack";
            else if (lv == "column" || lv == "column-reverse")
                node.tag = "VStack";
        }
        break;
    case "flex-wrap":
    case "flex_wrap":
    case "flexwrap":
        auto lv = toLowerAscii(val);
        if (lv == "wrap" || lv == "wrap-reverse")
        {
            if (node.tag == "Container")
                node.tag = "HStack";
            node.setProp("flex_wrap", "wrap", false);
        }
        else
            node.setProp("flex_wrap", "nowrap", false);
        break;
    case "gap":
    case "row-gap":
    case "column-gap":
    case "spacing":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "padding":
        auto parts = splitWs(val);
        if (parts.length == 1)
            node.setProp("padding", stripUnitForScalar(parts[0]), false);
        else if (parts.length >= 2)
        {
            node.setProp("padding_y", stripUnitForScalar(parts[0]), false);
            node.setProp("padding_x", stripUnitForScalar(parts[1]), false);
        }
        break;
    case "padding-left":
    case "padding-right":
    case "padding-x":
    case "padding_x":
        node.setProp("padding_x", stripUnitForScalar(val), false);
        break;
    case "padding-top":
    case "padding-bottom":
    case "padding-y":
    case "padding_y":
        node.setProp("padding_y", stripUnitForScalar(val), false);
        break;
    case "width":
        node.setProp("width", normalizeCssLength(val), false);
        break;
    case "height":
        node.setProp("height", normalizeCssLength(val), false);
        break;
    case "min-width":
    case "min_width":
    case "minwidth":
        node.setProp("min_width", normalizeCssLength(val), false);
        break;
    case "min-height":
    case "min_height":
    case "minheight":
        node.setProp("min_height", normalizeCssLength(val), false);
        break;
    case "max-width":
    case "max_width":
    case "maxwidth":
        node.setProp("max_width", normalizeCssLength(val), false);
        break;
    case "max-height":
    case "max_height":
    case "maxheight":
        node.setProp("max_height", normalizeCssLength(val), false);
        break;
    case "flex-grow":
    case "flex_grow":
    case "flexgrow":
        node.setProp("flex_grow", stripUnitForScalar(val), false);
        break;
    case "flex":
        auto parts = splitWs(val);
        if (parts.length)
            node.setProp("flex_grow", stripUnitForScalar(parts[0]), false);
        break;
    case "align-items":
    case "align_items":
    case "alignitems":
        node.setProp("align_items", normalizeEnumToken(val), false);
        break;
    case "justify-content":
    case "justify_content":
    case "justifycontent":
        node.setProp("justify_content", normalizeEnumToken(val), false);
        break;
    case "overflow":
        auto lv = toLowerAscii(val);
        if (lv == "scroll" || lv == "auto")
        {
            if (node.tag == "Container" || node.tag == "VStack" || node.tag == "HStack")
                node.tag = "ScrollView";
            node.setProp("overflow", "clip", false);
        }
        else if (lv == "hidden" || lv == "clip")
            node.setProp("overflow", "clip", false);
        else
            node.setProp("overflow", "visible", false);
        break;
    case "font-size":
    case "font_size":
    case "fontsize":
        node.setProp("font_size", stripUnitForScalar(val), false);
        break;
    case "font-weight":
    case "font_weight":
    case "fontweight":
        auto lv = toLowerAscii(val);
        const isBold = lv == "bold" || lv == "bolder" || lv == "semibold"
            || lv == "600" || lv == "700" || lv == "800" || lv == "900";
        node.setProp("bold", isBold ? "true" : "false", false);
        break;
    case "-unity-font-style":
        auto lv = toLowerAscii(val);
        if (lv == "bold" || lv == "bold-and-italic")
            node.setProp("bold", "true", false);
        break;
    case "font-family":
    case "font_family":
    case "fontfamily":
        node.setProp("font_family", stripQuotes(val), true);
        break;
    case "white-space":
    case "white_space":
        auto lv = toLowerAscii(val);
        node.setProp("wrap", (lv == "normal" || lv == "pre-wrap") ? "true" : "false", false);
        break;
    case "background-color":
    case "background_color":
    case "backgroundcolor":
    case "background":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp("background", hex, false);
        break;
    case "color":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp("color", hex, false);
        break;
    case "cursor":
        node.setProp("cursor", normalizeEnumToken(val), false);
        break;
    default:
        break;
    }
}

// ===========================================================================
// Shared formatting / parsing helpers (all @safe pure CTFE-compatible)
// ===========================================================================

string normalizeCssLength(string v) @safe pure
{
    auto t = stripQuotes(trimAscii(v));
    if (!t.length || toLowerAscii(t) == "auto")
        return "auto";
    if (t[$ - 1] == '%')
        return t;
    if (t.length > 3 && t[$ - 3 .. $] == "lpx")
        return t;
    if (t.length > 2 && t[$ - 2 .. $] == "px")
        return t;
    return t ~ "px";
}

string stripUnitForScalar(string v) @safe pure
{
    auto t = stripQuotes(trimAscii(v));
    if (t.length > 3 && t[$ - 3 .. $] == "lpx")
        return t[0 .. $ - 3];
    if (t.length > 2 && (t[$ - 2 .. $] == "px" || t[$ - 2 .. $] == "pt" || t[$ - 2 .. $] == "dp"))
        return t[0 .. $ - 2];
    return t;
}

string normalizeColorToHex(string v) @safe pure
{
    auto t = stripQuotes(trimAscii(v));
    if (!t.length)
        return null;
    if (t[0] == '#')
    {
        if (t.length == 4 || t.length == 7 || t.length == 9)
            return t;
        return null;
    }
    auto lt = toLowerAscii(t);
    if (lt.length > 5 && lt[0 .. 4] == "rgb(" && lt[$ - 1] == ')')
    {
        auto nums = splitChar(lt[4 .. $ - 1], ',');
        if (nums.length >= 3)
        {
            const r = clampUbyte(parseIntSafe(nums[0]));
            const g = clampUbyte(parseIntSafe(nums[1]));
            const b = clampUbyte(parseIntSafe(nums[2]));
            return "#" ~ toHex2(r) ~ toHex2(g) ~ toHex2(b);
        }
    }
    if (lt.length > 6 && lt[0 .. 5] == "rgba(" && lt[$ - 1] == ')')
    {
        auto nums = splitChar(lt[5 .. $ - 1], ',');
        if (nums.length >= 4)
        {
            const r = clampUbyte(parseIntSafe(nums[0]));
            const g = clampUbyte(parseIntSafe(nums[1]));
            const b = clampUbyte(parseIntSafe(nums[2]));
            float af = parseFloatSafe(nums[3]);
            ubyte a = af <= 1.0f ? clampUbyte(cast(int)(af * 255.0f + 0.5f)) : clampUbyte(cast(int) af);
            return "#" ~ toHex2(r) ~ toHex2(g) ~ toHex2(b) ~ toHex2(a);
        }
    }
    switch (lt)
    {
    case "transparent":
        return "#00000000";
    case "white":
        return "#ffffff";
    case "black":
        return "#000000";
    case "red":
        return "#dc2626";
    case "green":
        return "#16a34a";
    case "blue":
        return "#2563eb";
    case "gray":
    case "grey":
        return "#6b7280";
    case "yellow":
        return "#eab308";
    case "orange":
        return "#f97316";
    case "purple":
        return "#9333ea";
    case "cyan":
        return "#06b6d4";
    default:
        return null;
    }
}

/// Convert WPF/Noesis `#AARRGGBB` hex string to `#RRGGBBAA` (leaves `#RGB` and `#RRGGBB` as-is).
string argbHexToRgbaHex(string v) @safe pure
{
    auto t = stripQuotes(trimAscii(v));
    if (t.length == 9 && t[0] == '#')
        return "#" ~ t[3 .. 9] ~ t[1 .. 3];
    return normalizeColorToHex(t);
}

bool tryParseColor(string s, out ColorRgba col) @safe pure nothrow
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
    if (s.length == 4)
    {
        const r = hx(s[1]);
        const g = hx(s[2]);
        const b = hx(s[3]);
        if (r < 0 || g < 0 || b < 0) return false;
        col = ColorRgba(cast(ubyte)(r * 17), cast(ubyte)(g * 17), cast(ubyte)(b * 17), 255);
        return true;
    }
    if (s.length == 7 || s.length == 9)
    {
        int[8] d;
        foreach (k; 0 .. s.length - 1)
        {
            d[k] = hx(s[k + 1]);
            if (d[k] < 0) return false;
        }
        const a = s.length == 9 ? cast(ubyte)(d[6] * 16 + d[7]) : cast(ubyte) 255;
        col = ColorRgba(cast(ubyte)(d[0] * 16 + d[1]), cast(ubyte)(d[2] * 16 + d[3]),
            cast(ubyte)(d[4] * 16 + d[5]), a);
        return true;
    }
    return false;
}

string normalizeEnumToken(string v) @safe pure
{
    auto lv = toLowerAscii(stripQuotes(trimAscii(v)));
    switch (lv)
    {
    case "flex-start":
    case "flex_start":
        return "start";
    case "flex-end":
    case "flex_end":
        return "end";
    case "space-between":
    case "space_between":
    case "spacebetween":
        return "space-between";
    case "space-around":
    case "space_around":
    case "spacearound":
        return "space-around";
    default:
        return lv;
    }
}

/// Extract bare callback identifier from expressions like `fn()`, `{ fn(); }`, `() => fn()`, `move |_| fn()`.
string extractCallbackIdent(string raw) @safe pure
{
    auto s = trimAscii(raw);
    // Strip trailing/leading braces and `move |_|` / `() =>`
    while (s.length >= 2 && s[0] == '{' && s[$ - 1] == '}')
        s = trimAscii(s[1 .. $ - 1]);
    while (s.length && s[$ - 1] == ';')
        s = trimAscii(s[0 .. $ - 1]);
    // After `=>`
    for (size_t i = 0; i + 1 < s.length; i++)
    {
        if (s[i] == '=' && s[i + 1] == '>')
        {
            s = trimAscii(s[i + 2 .. $]);
            while (s.length >= 2 && s[0] == '{' && s[$ - 1] == '}')
                s = trimAscii(s[1 .. $ - 1]);
            break;
        }
    }
    // After `|...|`
    if (s.length && s[0] == '|')
    {
        size_t close = 1;
        while (close < s.length && s[close] != '|')
            close++;
        if (close < s.length)
            s = trimAscii(s[close + 1 .. $]);
    }
    if (s.length >= 4 && s[0 .. 4] == "move")
    {
        auto rest = trimAscii(s[4 .. $]);
        if (rest.length && rest[0] == '|')
        {
            size_t close = 1;
            while (close < rest.length && rest[close] != '|')
                close++;
            if (close < rest.length)
                s = trimAscii(rest[close + 1 .. $]);
        }
    }
    // Take first identifier (ignoring `self.` or `this.` prefix)
    while (s.length >= 5 && (s[0 .. 5] == "self." || s[0 .. 5] == "this."))
        s = s[5 .. $];
    while (s.length && s[$ - 1] == ';')
        s = trimAscii(s[0 .. $ - 1]);
    size_t i = 0;
    while (i < s.length && !isIdentStart(s[i]))
        i++;
    const start = i;
    while (i < s.length && isIdentChar(s[i]))
        i++;
    return s[start .. i];
}

string escapeMarkupString(string s) @safe pure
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
        else if (c == '\t')
            out_ ~= `\t`;
        else
            out_ ~= c;
    }
    return out_;
}

string stripQuotes(string s) @safe pure nothrow
{
    if (s.length >= 2 && ((s[0] == '"' && s[$ - 1] == '"') || (s[0] == '\'' && s[$ - 1] == '\'')))
        return s[1 .. $ - 1];
    return s;
}

string trimAscii(string s) @safe @nogc pure nothrow
{
    size_t a = 0;
    size_t b = s.length;
    while (a < b && isWs(s[a]))
        a++;
    while (b > a && isWs(s[b - 1]))
        b--;
    return s[a .. b];
}

string toLowerAscii(string s) @safe pure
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

string[] splitWs(string s) @safe pure
{
    string[] parts;
    size_t i = 0;
    while (i < s.length)
    {
        while (i < s.length && isWs(s[i]))
            i++;
        const start = i;
        while (i < s.length && !isWs(s[i]))
            i++;
        if (i > start)
            parts ~= s[start .. i];
    }
    return parts;
}

string[] splitChar(string s, char sep) @safe pure
{
    string[] parts;
    size_t start = 0;
    foreach (i, c; s)
    {
        if (c == sep)
        {
            parts ~= trimAscii(s[start .. i]);
            start = i + 1;
        }
    }
    if (start <= s.length)
        parts ~= trimAscii(s[start .. $]);
    return parts;
}

bool isWs(char c) @safe @nogc pure nothrow
{
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

bool isIdentStart(char c) @safe @nogc pure nothrow
{
    return (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

bool isIdentChar(char c) @safe @nogc pure nothrow
{
    return isIdentStart(c) || (c >= '0' && c <= '9');
}

bool isSelChar(char c) @safe @nogc pure nothrow
{
    return isIdentChar(c) || c == '-' || c == '_';
}

bool isHexDigit(char c) @safe @nogc pure nothrow
{
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

string makeIndent(size_t n) @safe pure
{
    string out_;
    foreach (_; 0 .. n)
        out_ ~= ' ';
    return out_;
}

private string toHex2(ubyte v) @safe pure
{
    static immutable char[16] digits = "0123456789abcdef";
    char[2] b = [digits[v >> 4], digits[v & 0xF]];
    return b[].idup;
}

private ubyte clampUbyte(int v) @safe @nogc pure nothrow
{
    if (v < 0) return 0;
    if (v > 255) return 255;
    return cast(ubyte) v;
}

int parseIntSafe(string s) @safe @nogc pure nothrow
{
    auto t = trimAscii(s);
    if (!t.length) return 0;
    size_t i = 0;
    bool neg = false;
    if (t[i] == '-') { neg = true; i++; }
    else if (t[i] == '+') { i++; }
    int acc = 0;
    while (i < t.length && t[i] >= '0' && t[i] <= '9')
    {
        acc = acc * 10 + (t[i] - '0');
        i++;
    }
    return neg ? -acc : acc;
}

float parseFloatSafe(string s) @safe @nogc pure nothrow
{
    auto t = trimAscii(s);
    if (t.length >= 3 && t[$ - 3 .. $] == "lpx")
        t = t[0 .. $ - 3];
    else if (t.length >= 2 && (t[$ - 2 .. $] == "px" || t[$ - 2 .. $] == "pt"))
        t = t[0 .. $ - 2];
    if (!t.length) return 0f;
    size_t i = 0;
    bool neg = false;
    if (t[i] == '-') { neg = true; i++; }
    else if (t[i] == '+') { i++; }
    double acc = 0;
    while (i < t.length && t[i] >= '0' && t[i] <= '9')
    {
        acc = acc * 10.0 + (t[i] - '0');
        i++;
    }
    if (i < t.length && t[i] == '.')
    {
        i++;
        double frac = 0.1;
        while (i < t.length && t[i] >= '0' && t[i] <= '9')
        {
            acc += (t[i] - '0') * frac;
            frac *= 0.1;
            i++;
        }
    }
    return cast(float)(neg ? -acc : acc);
}

private Length parseLengthSafe(string s) @safe @nogc pure nothrow
{
    auto t = trimAscii(s);
    if (!t.length || t == "auto")
        return Length.auto_();
    if (t[$ - 1] == '%')
        return Length.percent(parseFloatSafe(t[0 .. $ - 1]));
    return Length.px(parseFloatSafe(t));
}

private bool parseBoolSafe(string s) @safe @nogc pure nothrow
{
    auto t = trimAscii(s);
    return t == "true" || t == "True" || t == "#true" || t == "1" || t == "yes";
}

private AlignItems parseAlignSafe(string s) @safe pure
{
    switch (normalizeEnumToken(s))
    {
    case "center": return AlignItems.Center;
    case "end": return AlignItems.End;
    case "stretch": return AlignItems.Stretch;
    default: return AlignItems.Start;
    }
}

private JustifyContent parseJustifySafe(string s) @safe pure
{
    switch (normalizeEnumToken(s))
    {
    case "center": return JustifyContent.Center;
    case "end": return JustifyContent.End;
    case "space-between": return JustifyContent.SpaceBetween;
    case "space-around": return JustifyContent.SpaceAround;
    default: return JustifyContent.Start;
    }
}

private CursorShape parseCursorSafe(string s) @safe pure
{
    switch (toLowerAscii(s))
    {
    case "ibeam":
    case "text":
        return CursorShape.IBeam;
    case "pointer":
    case "hand":
        return CursorShape.Pointer;
    case "grab":
        return CursorShape.Grab;
    case "grabbing":
        return CursorShape.Grabbing;
    case "ew-resize":
        return CursorShape.ResizeEW;
    case "ns-resize":
        return CursorShape.ResizeNS;
    default:
        return CursorShape.Default;
    }
}

private string decodeXmlEntities(string s) @safe pure
{
    string out_;
    size_t i = 0;
    while (i < s.length)
    {
        if (s[i] == '&')
        {
            if (i + 4 <= s.length && s[i .. i + 4] == "&lt;") { out_ ~= '<'; i += 4; continue; }
            if (i + 4 <= s.length && s[i .. i + 4] == "&gt;") { out_ ~= '>'; i += 4; continue; }
            if (i + 5 <= s.length && s[i .. i + 5] == "&amp;") { out_ ~= '&'; i += 5; continue; }
            if (i + 6 <= s.length && s[i .. i + 6] == "&quot;") { out_ ~= '"'; i += 6; continue; }
            if (i + 6 <= s.length && s[i .. i + 6] == "&apos;") { out_ ~= '\''; i += 6; continue; }
        }
        out_ ~= s[i++];
    }
    return out_;
}

private string collapseTextWs(string s) @safe pure
{
    auto t = trimAscii(s);
    if (!t.length)
        return null;
    string out_;
    bool prevWs = false;
    foreach (c; t)
    {
        if (isWs(c))
        {
            if (!prevWs)
                out_ ~= ' ';
            prevWs = true;
        }
        else
        {
            out_ ~= c;
            prevWs = false;
        }
    }
    return out_;
}

unittest
{
    auto rules = parseCssRules(`
        /* comment */
        .row { flex-direction: row; gap: 8px; }
        #hero { background-color: rgba(30, 41, 59, 1.0); }
    `);
    assert(rules.length == 2);
    AdapterNode n;
    n.tag = "Container";
    n.idAttr = "hero";
    n.addClasses("row");
    applyCssToAdapterNode(n, "div", rules, parseCssDecls("padding: 12px;"));
    assert(n.tag == "HStack");
    assert(n.getProp("spacing") == "8");
    assert(n.getProp("padding") == "12");
    assert(n.getProp("background") == "#1e293bff");
}
