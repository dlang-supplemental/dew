/// Slint subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.slint;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a Slint component snippet into `AdapterNode`.
AdapterNode parseSlint(string src) @safe pure
{
    size_t i = 0;
    AdapterNode root;
    root.tag = "Container";
    bool foundRoot;

    while (i < src.length)
    {
        skipSlintWs(src, i);
        if (i >= src.length)
            break;
        auto kw = readSlintIdent(src, i);
        if (!kw.length)
        {
            i++;
            continue;
        }
        // Skip `import ...;`
        if (kw == "import")
        {
            while (i < src.length && src[i] != ';')
                i++;
            if (i < src.length)
                i++;
            continue;
        }
        // Handle `export component Name inherits Base { ... }` or `component Name { ... }`
        if (kw == "export" || kw == "component")
        {
            if (kw == "export")
            {
                skipSlintWs(src, i);
                auto next = readSlintIdent(src, i);
                if (next != "component")
                    continue;
            }
            skipSlintWs(src, i);
            auto compName = readSlintIdent(src, i);
            string baseTag = "VStack";
            skipSlintWs(src, i);
            auto save = i;
            auto inh = readSlintIdent(src, i);
            if (inh == "inherits")
            {
                skipSlintWs(src, i);
                baseTag = readSlintIdent(src, i);
            }
            else
                i = save;
            skipSlintWs(src, i);
            if (i < src.length && src[i] == '{')
            {
                auto body_ = scanBalancedBraces(src, i);
                root = parseSlintBlock(mapSlintTag(baseTag), body_);
                if (compName.length && !root.hasProp("anchor_id"))
                    root.setProp("anchor_id", compName, true);
                foundRoot = true;
                break;
            }
            continue;
        }
        // Direct element: `VerticalBox { ... }` or `id := Button { ... }`
        skipSlintWs(src, i);
        string assignedId;
        if (i + 1 < src.length && src[i] == ':' && src[i + 1] == '=')
        {
            assignedId = kw;
            i += 2;
            skipSlintWs(src, i);
            kw = readSlintIdent(src, i);
            skipSlintWs(src, i);
        }
        if (i < src.length && src[i] == '{')
        {
            auto body_ = scanBalancedBraces(src, i);
            root = parseSlintBlock(mapSlintTag(kw), body_);
            if (assignedId.length)
                root.setProp("anchor_id", assignedId, true);
            foundRoot = true;
            break;
        }
    }
    if (!foundRoot)
        root.tag = "Container";
    return root;
}

private AdapterNode parseSlintBlock(string tag, string body_) @safe pure
{
    AdapterNode node;
    node.tag = tag;
    size_t i = 0;
    while (i < body_.length)
    {
        skipSlintWs(body_, i);
        if (i >= body_.length)
            break;
        // Pass through inline D splices `@{ ... }`
        if (i + 1 < body_.length && body_[i] == '@' && body_[i + 1] == '{')
        {
            i++; // point at `{`
            auto expr = trimAscii(scanBalancedBraces(body_, i));
            if (expr.length)
            {
                AdapterNode raw;
                raw.rawDExpr = expr;
                node.children ~= raw;
            }
            continue;
        }
        const save = i;
        auto id = readSlintIdent(body_, i);
        if (!id.length)
        {
            i++;
            continue;
        }
        // Skip Slint declarations: `in property`, `in-out property`, `out property`, `property`, `callback`
        if (id == "in" || id == "in-out" || id == "out" || id == "property" || id == "callback" || id == "private")
        {
            while (i < body_.length && body_[i] != ';' && body_[i] != '\n')
                i++;
            if (i < body_.length && body_[i] == ';')
                i++;
            continue;
        }
        skipSlintWs(body_, i);
        // Optional `name := Tag { ... }`
        string childId;
        string elemTag = id;
        if (i + 1 < body_.length && body_[i] == ':' && body_[i + 1] == '=')
        {
            childId = id;
            i += 2;
            skipSlintWs(body_, i);
            elemTag = readSlintIdent(body_, i);
            skipSlintWs(body_, i);
        }
        // Nested element block
        if (i < body_.length && body_[i] == '{')
        {
            auto subBody = scanBalancedBraces(body_, i);
            auto child = parseSlintBlock(mapSlintTag(elemTag), subBody);
            if (childId.length)
                child.setProp("anchor_id", childId, true);
            node.children ~= child;
            continue;
        }
        // Callback: `clicked => { fn(); }` or `clicked => fn();`
        if (i + 1 < body_.length && body_[i] == '=' && body_[i + 1] == '>')
        {
            i += 2;
            skipSlintWs(body_, i);
            string rhs;
            if (i < body_.length && body_[i] == '{')
                rhs = scanBalancedBraces(body_, i);
            else
            {
                const rs = i;
                while (i < body_.length && body_[i] != ';')
                    i++;
                rhs = body_[rs .. i];
            }
            if (i < body_.length && body_[i] == ';')
                i++;
            if (id == "clicked")
            {
                auto fn = extractCallbackIdent(rhs);
                if (fn.length)
                    node.setProp("on_click", fn, false, false, true);
            }
            continue;
        }
        // Property: `name: value;`
        if (i < body_.length && body_[i] == ':')
        {
            i++;
            skipSlintWs(body_, i);
            string val;
            if (i + 1 < body_.length && body_[i] == '@' && body_[i + 1] == '{')
            {
                i++;
                auto expr = trimAscii(scanBalancedBraces(body_, i));
                if (i < body_.length && body_[i] == ';')
                    i++;
                applySlintSplice(node, id, expr);
                continue;
            }
            if (i < body_.length && body_[i] == '"')
            {
                val = readSlintQuoted(body_, i);
                if (i < body_.length && body_[i] == ';')
                    i++;
                applySlintProp(node, id, val, true);
                continue;
            }
            const vs = i;
            while (i < body_.length && body_[i] != ';' && body_[i] != '\n' && body_[i] != '}')
                i++;
            val = trimAscii(body_[vs .. i]);
            if (i < body_.length && body_[i] == ';')
                i++;
            applySlintProp(node, id, val, false);
            continue;
        }
        // Otherwise rewind/skip unknown token
        if (i == save)
            i++;
    }
    return node;
}

private void applySlintSplice(ref AdapterNode node, string name, string expr) @safe pure
{
    if (name == "text")
    {
        node.setProp("text", expr, false, true);
        return;
    }
    node.setProp(normalizeSlintProp(name), expr, false, true);
}

private void applySlintProp(ref AdapterNode node, string name, string val, bool isStr) @safe pure
{
    switch (name)
    {
    case "text":
        node.text = val;
        break;
    case "placeholder-text":
    case "placeholder_text":
    case "placeholder":
        node.setProp("placeholder", val, true);
        break;
    case "spacing":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "padding":
        node.setProp("padding", stripUnitForScalar(val), false);
        break;
    case "padding-left":
    case "padding-right":
        node.setProp("padding_x", stripUnitForScalar(val), false);
        break;
    case "padding-top":
    case "padding-bottom":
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
        node.setProp("min_width", normalizeCssLength(val), false);
        break;
    case "min-height":
    case "min_height":
        node.setProp("min_height", normalizeCssLength(val), false);
        break;
    case "font-size":
    case "font_size":
        node.setProp("font_size", stripUnitForScalar(val), false);
        break;
    case "font-weight":
    case "font_weight":
        const isBold = val == "bold" || parseIntSafe(val) >= 600;
        node.setProp("bold", isBold ? "true" : "false", false);
        break;
    case "bold":
        node.setProp("bold", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "font-family":
    case "font_family":
        node.setProp("font_family", stripQuotes(val), true);
        break;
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
    case "checked":
        node.setProp("checked", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "wrap":
        node.setProp("wrap", (val == "word-wrap" || toLowerAscii(val) == "true") ? "true" : "false", false);
        break;
    case "alignment":
        node.setProp("justify_content", normalizeEnumToken(val), false);
        break;
    case "horizontal-stretch":
    case "vertical-stretch":
    case "flex-grow":
    case "flex_grow":
        node.setProp("flex_grow", stripUnitForScalar(val), false);
        break;
    case "on-click":
    case "on_click":
        node.setProp("on_click", extractCallbackIdent(val), false, false, true);
        break;
    default:
        break;
    }
}

private string normalizeSlintProp(string name) @safe pure
{
    char[] buf = name.dup;
    foreach (ref c; buf)
        if (c == '-')
            c = '_';
    return buf.idup;
}

private string mapSlintTag(string tag) @safe pure
{
    switch (tag)
    {
    case "VerticalBox":
    case "VerticalLayout":
    case "VStack":
        return "VStack";
    case "HorizontalBox":
    case "HorizontalLayout":
    case "HStack":
        return "HStack";
    case "FlowBox":
        return "FlowBox";
    case "Rectangle":
    case "GridLayout":
    case "Window":
    case "GroupBox":
    case "Container":
        return "Container";
    case "ScrollView":
    case "Flickable":
        return "ScrollView";
    case "Text":
        return "Text";
    case "Button":
        return "Button";
    case "LineEdit":
    case "TextInput":
    case "TextEdit":
    case "TextField":
        return "TextField";
    case "CheckBox":
        return "CheckBox";
    case "Spacer":
        return "Spacer";
    default:
        return tag;
    }
}

private void skipSlintWs(string s, ref size_t i) @safe pure nothrow
{
    while (i < s.length)
    {
        if (isWs(s[i]))
        {
            i++;
            continue;
        }
        if (i + 1 < s.length && s[i] == '/' && s[i + 1] == '/')
        {
            i += 2;
            while (i < s.length && s[i] != '\n')
                i++;
            continue;
        }
        if (i + 1 < s.length && s[i] == '/' && s[i + 1] == '*')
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
        break;
    }
}

private string readSlintIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    if (i >= s.length || !isIdentStart(s[i]))
        return null;
    i++;
    while (i < s.length && (isIdentChar(s[i]) || s[i] == '-'))
        i++;
    size_t end = i;
    while (end > start && s[end - 1] == '-')
        end--;
    i = end;
    return s[start .. i];
}

private string readSlintQuoted(string s, ref size_t i) @safe pure
{
    if (i >= s.length || s[i] != '"')
        return null;
    i++;
    string out_;
    while (i < s.length && s[i] != '"')
    {
        if (s[i] == '\\' && i + 1 < s.length)
        {
            i++;
            if (s[i] == 'n') out_ ~= '\n';
            else if (s[i] == 't') out_ ~= '\t';
            else out_ ~= s[i];
            i++;
        }
        else
            out_ ~= s[i++];
    }
    if (i < s.length)
        i++;
    return out_;
}

/// Translate a Slint snippet into Dew CTFE markup.
string slintToMarkup(string src) @safe pure
{
    auto node = parseSlint(src);
    return emitMarkup(node);
}

/// CTFE: lower Slint subset straight to Pure D DSL code.
template importSlint(string src)
{
    enum importSlint = compileMarkup(slintToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    int clicks = 0;
    void onSave() @safe { clicks++; }

    enum slintSrc = `
        import { Button, VerticalBox, LineEdit } from "std-widgets.slint";
        export component Profile inherits Window {
            in-out property <string> username;
            VerticalBox {
                spacing: 8px;
                padding: 12px;
                Text { text: "Slint Hi"; font-size: 16px; font-weight: 700; color: #f8fafc; }
                LineEdit { placeholder-text: "Name"; }
                Button { text: "Save"; clicked => { onSave(); } }
            }
        }
    `;
    enum m = slintToMarkup(slintSrc);
    import std.string : indexOf;
    assert(m.indexOf("VStack") >= 0);

    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importSlint!slintSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(400, 300);
    app.frame();

    bool sawText, sawField, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Slint Hi" && n.bold && n.fontSize == 16)
            sawText = true;
        if (n.kind == NodeKind.TextField && n.placeholder == "Name")
            sawField = true;
        if (n.kind == NodeKind.Button && n.text == "Save")
            sawBtn = true;
    }
    assert(sawText && sawField && sawBtn);
}
