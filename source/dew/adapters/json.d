/// JSON layout trees → Dew IR / CTFE markup / Pure D DSL / runtime Widget tree.
module dew.adapters.json;

import dew.adapters.common;
import dew.dsl : Widget;
import dew.input : ClickHandler;
import dew.markup.ctfe;

/// Pure `@safe pure` CTFE-compatible JSON tree parser returning `AdapterNode`.
AdapterNode parseJson(string src) @safe pure
{
    size_t i = 0;
    return parseJsonNode(src, i);
}

private AdapterNode parseJsonNode(string s, ref size_t i) @safe pure
{
    skipJsonWs(s, i);
    AdapterNode node;
    node.tag = "Container";
    if (i >= s.length || s[i] != '{')
        return node;
    i++; // {
    while (i < s.length)
    {
        skipJsonWs(s, i);
        if (i >= s.length) break;
        if (s[i] == '}') { i++; break; }
        if (s[i] == ',') { i++; continue; }
        auto key = readJsonString(s, i);
        skipJsonWs(s, i);
        if (i >= s.length || s[i] != ':')
            break;
        i++; // :
        skipJsonWs(s, i);

        if (key == "type" && i < s.length && s[i] == '"')
        {
            node.tag = readJsonString(s, i);
            continue;
        }
        if (key == "children" && i < s.length && s[i] == '[')
        {
            i++; // [
            while (i < s.length)
            {
                skipJsonWs(s, i);
                if (i >= s.length) break;
                if (s[i] == ']') { i++; break; }
                if (s[i] == ',') { i++; continue; }
                node.children ~= parseJsonNode(s, i);
            }
            continue;
        }
        if (key == "style" && i < s.length && s[i] == '{')
        {
            i++; // {
            while (i < s.length)
            {
                skipJsonWs(s, i);
                if (i >= s.length) break;
                if (s[i] == '}') { i++; break; }
                if (s[i] == ',') { i++; continue; }
                auto sk = readJsonString(s, i);
                skipJsonWs(s, i);
                if (i >= s.length || s[i] != ':') break;
                i++;
                bool sIsStr;
                auto sv = readJsonScalar(s, i, sIsStr);
                applyJsonProp(node, sk, sv, sIsStr);
            }
            continue;
        }
        bool isStr;
        auto val = readJsonScalar(s, i, isStr);
        applyJsonProp(node, key, val, isStr);
    }
    return node;
}

private void applyJsonProp(ref AdapterNode node, string key, string val, bool isStr) @safe pure
{
    if (val == "__SKIP__")
        return;
    switch (key)
    {
    case "text":
    case "label":
        node.text = val;
        break;
    case "placeholder":
        node.setProp("placeholder", val, true);
        break;
    case "id":
    case "anchor_id":
    case "anchorId":
        node.setProp("anchor_id", val, true);
        break;
    case "font_family":
    case "fontFamily":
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
    case "minWidth":
    case "min_height":
    case "minHeight":
    case "max_width":
    case "maxWidth":
    case "max_height":
    case "maxHeight":
        auto normKey = key == "minWidth" ? "min_width"
            : key == "minHeight" ? "min_height"
            : key == "maxWidth" ? "max_width"
            : key == "maxHeight" ? "max_height"
            : key;
        node.setProp(normKey, normalizeCssLength(val), false);
        break;
    case "background":
    case "backgroundColor":
    case "background_color":
    case "color":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp((key == "color") ? "color" : "background", hex, false);
        break;
    case "spacing":
    case "gap":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "padding":
        node.setProp("padding", stripUnitForScalar(val), false);
        break;
    case "paddingX":
    case "padding_x":
        node.setProp("padding_x", stripUnitForScalar(val), false);
        break;
    case "paddingY":
    case "padding_y":
        node.setProp("padding_y", stripUnitForScalar(val), false);
        break;
    case "fontSize":
    case "font_size":
        node.setProp("font_size", stripUnitForScalar(val), false);
        break;
    case "flexGrow":
    case "flex_grow":
        node.setProp("flex_grow", stripUnitForScalar(val), false);
        break;
    case "bold":
    case "wrap":
    case "checked":
    case "password":
    case "multiline":
    case "clip_content":
    case "clipContent":
    case "focusable":
    case "show_grid":
    case "showGrid":
        auto normKey = key == "clipContent" ? "clip_content" : (key == "showGrid" ? "show_grid" : key);
        node.setProp(normKey, toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    default:
        applySingleCssDecl(node, key, val);
        break;
    }
}

private string readJsonScalar(string s, ref size_t i, out bool isStr) @safe pure
{
    skipJsonWs(s, i);
    if (i >= s.length)
        return "__SKIP__";
    if (s[i] == '"')
    {
        isStr = true;
        return readJsonString(s, i);
    }
    if (s[i] == '{')
    {
        scanBalancedBraces(s, i);
        return "__SKIP__";
    }
    if (s[i] == '[')
    {
        int depth = 1;
        i++;
        while (i < s.length && depth > 0)
        {
            if (s[i] == '"') readJsonString(s, i);
            else if (s[i] == '[') { depth++; i++; }
            else if (s[i] == ']') { depth--; i++; }
            else i++;
        }
        return "__SKIP__";
    }
    const start = i;
    while (i < s.length && s[i] != ',' && s[i] != '}' && s[i] != ']' && !isWs(s[i]))
        i++;
    isStr = false;
    auto tok = s[start .. i];
    if (tok == "null")
        return "__SKIP__";
    return tok;
}

private string readJsonString(string s, ref size_t i) @safe pure
{
    skipJsonWs(s, i);
    if (i >= s.length || s[i] != '"')
        return null;
    i++;
    string out_;
    while (i < s.length && s[i] != '"')
    {
        if (s[i] == '\\' && i + 1 < s.length)
        {
            i++;
            const esc = s[i++];
            switch (esc)
            {
            case '"': out_ ~= '"'; break;
            case '\\': out_ ~= '\\'; break;
            case '/': out_ ~= '/'; break;
            case 'n': out_ ~= '\n'; break;
            case 'r': out_ ~= '\r'; break;
            case 't': out_ ~= '\t'; break;
            case 'u':
                if (i + 4 <= s.length)
                {
                    uint cp = 0;
                    foreach (k; 0 .. 4)
                    {
                        const c = s[i + k];
                        cp <<= 4;
                        if (c >= '0' && c <= '9') cp |= (c - '0');
                        else if (c >= 'a' && c <= 'f') cp |= 10 + (c - 'a');
                        else if (c >= 'A' && c <= 'F') cp |= 10 + (c - 'A');
                    }
                    i += 4;
                    if (cp < 0x80)
                        out_ ~= cast(char) cp;
                    else
                        out_ ~= '?';
                }
                break;
            default: out_ ~= esc; break;
            }
        }
        else
            out_ ~= s[i++];
    }
    if (i < s.length)
        i++;
    return out_;
}

private void skipJsonWs(string s, ref size_t i) @safe pure nothrow
{
    while (i < s.length && isWs(s[i]))
        i++;
}

/// Translate JSON layout tree into Dew CTFE markup.
string jsonToMarkup(string src) @safe pure
{
    auto node = parseJson(src);
    return emitMarkup(node);
}

/// CTFE: lower JSON layout tree straight to Pure D DSL code.
template importJson(string src)
{
    enum importJson = compileMarkup(jsonToMarkup(src));
}

/// Runtime JSON → `Widget` builder using the active `beginUi` builder.
Widget buildFromJson(string src, const(ClickHandler[string]) handlers = null) @safe
{
    auto ir = parseJson(src);
    return buildAdapterTree(ir, handlers);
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

    enum jsonSrc = `{
        "type": "VStack",
        "spacing": 8,
        "style": { "padding": 12, "background": "#1e293b" },
        "children": [
            { "type": "Text", "text": "JSON Hi", "bold": true, "fontSize": 16 },
            { "type": "Button", "text": "Save", "onClick": "onSave" }
        ]
    }`;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importJson!jsonSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].padding == 12);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x1e, 0x29, 0x3b, 255));

    // Also verify runtime buildFromJson + click handler map
    ClickHandler[string] map;
    map["onSave"] = () @safe { clicks++; };
    auto rt = buildFromJson(jsonSrc, map);
    assert(app.ui.store[rt.id].kind == NodeKind.VStack);
    auto btnId = app.ui.store[app.ui.store[rt.id].firstChild].nextSibling;
    assert(app.ui.store[btnId].onClick !is null);
    app.ui.store[btnId].onClick();
    assert(clicks == 1);
}
