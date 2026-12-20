/// RON (Rusty Object Notation) layout structs → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.ron;

import dew.adapters.common;
import dew.markup.ctfe;

/**
 * Parse a RON UI tree into `AdapterNode`:
 * ---
 * VStack(
 *     spacing: 12,
 *     padding: 16,
 *     children: [
 *         Text("Hello"),
 *         Button(text: "Save", on_click: "saveProfile"),
 *     ]
 * )
 * ---
 */
AdapterNode parseRon(string src) @safe pure
{
    size_t i = 0;
    return parseRonNode(src, i);
}

private AdapterNode parseRonNode(string s, ref size_t i) @safe pure
{
    skipRonWs(s, i);
    AdapterNode node;
    auto tag = readRonIdent(s, i);
    if (!tag.length)
    {
        node.tag = "Container";
        return node;
    }
    node.tag = tag;
    skipRonWs(s, i);
    if (i >= s.length || s[i] != '(')
        return node;

    i++; // (
    while (i < s.length)
    {
        skipRonWs(s, i);
        if (i >= s.length)
            break;
        if (s[i] == ')')
        {
            i++;
            break;
        }
        if (s[i] == ',')
        {
            i++;
            continue;
        }
        // Positional string arg: `Text("Hello")`
        if (s[i] == '"')
        {
            auto str = readRonString(s, i);
            if (!node.text.length)
                node.text = str;
            continue;
        }
        // Positional nested node: `Text("Hi")` inside parens
        const save = i;
        auto name = readRonIdent(s, i);
        skipRonWs(s, i);
        if (name.length && i < s.length && s[i] == ':')
        {
            i++; // :
            skipRonWs(s, i);
            if (name == "children" && i < s.length && s[i] == '[')
            {
                i++; // [
                while (i < s.length)
                {
                    skipRonWs(s, i);
                    if (i >= s.length) break;
                    if (s[i] == ']') { i++; break; }
                    if (s[i] == ',') { i++; continue; }
                    node.children ~= parseRonNode(s, i);
                }
                continue;
            }
            if (name == "style" && i < s.length && s[i] == '(')
            {
                parseRonStyleBlock(node, s, i);
                continue;
            }
            // Handle `Some(val)` / `None`
            bool isStr;
            auto val = readRonValue(s, i, isStr);
            if (val != "__NONE__")
                applyRonProp(node, name, val, isStr);
            continue;
        }
        // Otherwise rewind and treat as positional child node
        i = save;
        if (name.length)
            node.children ~= parseRonNode(s, i);
        else
            i++;
    }
    return node;
}

private void parseRonStyleBlock(ref AdapterNode node, string s, ref size_t i) @safe pure
{
    i++; // (
    while (i < s.length)
    {
        skipRonWs(s, i);
        if (i >= s.length) break;
        if (s[i] == ')') { i++; break; }
        if (s[i] == ',') { i++; continue; }
        auto k = readRonIdent(s, i);
        skipRonWs(s, i);
        if (!k.length || i >= s.length || s[i] != ':')
        {
            i++;
            continue;
        }
        i++;
        skipRonWs(s, i);
        bool isStr;
        auto val = readRonValue(s, i, isStr);
        if (val != "__NONE__")
            applyRonProp(node, k, val, isStr);
    }
}

private void applyRonProp(ref AdapterNode node, string key, string val, bool isStr) @safe pure
{
    switch (key)
    {
    case "text":
        node.text = val;
        break;
    case "placeholder":
        node.setProp("placeholder", val, true);
        break;
    case "id":
    case "anchor_id":
        node.setProp("anchor_id", val, true);
        break;
    case "font_family":
        node.setProp("font_family", val, true);
        break;
    case "on_click":
    case "onClick":
        auto fn = extractCallbackIdent(val);
        if (fn.length)
            node.setProp("on_click", fn, false, false, true);
        break;
    case "width":
    case "height":
    case "min_width":
    case "min_height":
        node.setProp(key, normalizeCssLength(val), false);
        break;
    case "background":
    case "color":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp(key, hex, false);
        break;
    case "bold":
    case "wrap":
    case "checked":
    case "password":
    case "multiline":
    case "clip_content":
    case "focusable":
    case "show_grid":
        node.setProp(key, toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "spacing":
    case "padding":
    case "padding_x":
    case "padding_y":
    case "flex_grow":
    case "font_size":
        node.setProp(key, stripUnitForScalar(val), false);
        break;
    default:
        applySingleCssDecl(node, key, val);
        break;
    }
}

private string readRonValue(string s, ref size_t i, out bool isStr) @safe pure
{
    skipRonWs(s, i);
    if (i < s.length && s[i] == '"')
    {
        isStr = true;
        return readRonString(s, i);
    }
    const start = i;
    while (i < s.length && s[i] != ',' && s[i] != ')' && s[i] != ']' && !isWs(s[i]))
    {
        if (s[i] == '(')
        {
            auto tok = s[start .. i];
            if (tok == "Some")
            {
                i++; // (
                auto inner = readRonValue(s, i, isStr);
                skipRonWs(s, i);
                if (i < s.length && s[i] == ')')
                    i++;
                return inner;
            }
            break;
        }
        i++;
    }
    auto res = trimAscii(s[start .. i]);
    if (res == "None")
        return "__NONE__";
    isStr = false;
    return res;
}

private string readRonString(string s, ref size_t i) @safe pure
{
    i++; // "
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

private string readRonIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    if (i >= s.length || !isIdentStart(s[i]))
        return null;
    i++;
    while (i < s.length && isIdentChar(s[i]))
        i++;
    return s[start .. i];
}

private void skipRonWs(string s, ref size_t i) @safe pure nothrow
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
            if (i + 1 < s.length) i += 2;
            else i = s.length;
            continue;
        }
        break;
    }
}

/// Translate RON layout struct into Dew CTFE markup.
string ronToMarkup(string src) @safe pure
{
    auto node = parseRon(src);
    return emitMarkup(node);
}

/// CTFE: lower RON layout struct straight to Pure D DSL code.
template importRon(string src)
{
    enum importRon = compileMarkup(ronToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    void onGo() @safe {}

    enum ronSrc = `
        VStack(
            spacing: 10,
            padding: 14,
            style: (background: "#1e293b"),
            children: [
                Text("RON Title", bold: true, font_size: 18),
                HStack(
                    spacing: 6,
                    children: [
                        CheckBox("Fast", checked: Some(true)),
                        Button(text: "Go", on_click: "onGo"),
                    ],
                ),
            ],
        )
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importRon!ronSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].spacing == 10);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x1e, 0x29, 0x3b, 255));
    bool sawTxt, sawChk, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "RON Title" && n.bold && n.fontSize == 18)
            sawTxt = true;
        if (n.kind == NodeKind.CheckBox && n.text == "Fast" && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Go")
            sawBtn = true;
    }
    assert(sawTxt && sawChk && sawBtn);
}
