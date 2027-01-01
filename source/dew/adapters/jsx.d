/// JSX/TSX subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.jsx;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a JSX/TSX snippet into `AdapterNode`.
AdapterNode parseJsx(string src) @safe pure
{
    auto xml = parseXmlDocument(src, true);
    return convertJsxNode(xml);
}

private AdapterNode convertJsxNode(const ref XmlNode x) @safe pure
{
    AdapterNode node;
    if (x.isExpr)
    {
        node.rawDExpr = x.text;
        return node;
    }
    if (x.isText)
    {
        node.tag = "Text";
        node.text = x.text;
        return node;
    }
    if (x.isFragment)
    {
        node.tag = "VStack";
        foreach (ref ch; x.children)
            node.children ~= convertJsxNode(ch);
        return node;
    }

    const rawTag = x.tag;
    node.tag = mapJsxTag(rawTag);
    if (rawTag == "textarea")
        node.setProp("multiline", "true", false);
    applyHeadingDefaults(node, rawTag);

    string inputType;
    foreach (ref a; x.attrs)
    {
        if (a.name == "type")
        {
            inputType = toLowerAscii(stripQuotes(a.value));
            continue;
        }
        if (a.name == "style" && a.isBracedExpr)
        {
            applyJsxStyleObject(node, a.value);
            continue;
        }
        if (a.name == "className" || a.name == "class")
        {
            if (node.tag == "Container")
            {
                if (hasClassToken(a.value, "flex-col")) node.tag = "VStack";
                else if (hasClassToken(a.value, "flex-row")) node.tag = "HStack";
            }
            node.addClasses(a.value);
            continue;
        }
        if (a.name == "id")
        {
            node.setProp("anchor_id", a.value, !a.isBracedExpr, a.isBracedExpr);
            continue;
        }
        if (a.name == "text" || a.name == "value")
        {
            if (a.isBracedExpr)
                node.setProp("text", a.value, false, true);
            else
                node.text = a.value;
            continue;
        }
        if (a.name == "placeholder")
        {
            node.setProp("placeholder", a.value, !a.isBracedExpr, a.isBracedExpr);
            continue;
        }
        if (a.name == "checked" || a.name == "defaultChecked")
        {
            node.setProp("checked", a.isBracedExpr ? trimAscii(a.value)
                : (toLowerAscii(a.value) == "true" ? "true" : "false"), false);
            continue;
        }
        if (a.name == "bold")
        {
            node.setProp("bold", a.isBracedExpr ? trimAscii(a.value)
                : (toLowerAscii(a.value) == "true" ? "true" : "false"), false);
            continue;
        }
        if (a.name == "gap" || a.name == "spacing")
        {
            node.setProp("spacing", stripUnitForScalar(a.value), false);
            continue;
        }
        if (a.name == "padding")
        {
            node.setProp("padding", stripUnitForScalar(a.value), false);
            continue;
        }
        if (a.name == "width" || a.name == "height" || a.name == "minWidth" || a.name == "minHeight"
            || a.name == "maxWidth" || a.name == "maxHeight")
        {
            applySingleCssDecl(node, a.name, a.value);
            continue;
        }
        if (a.name == "fontSize")
        {
            node.setProp("font_size", stripUnitForScalar(a.value), false);
            continue;
        }
        if (a.name == "onClick" || a.name == "on_click")
        {
            auto fn = extractCallbackIdent(a.value);
            if (fn.length)
                node.setProp("on_click", fn, false, false, true);
            continue;
        }
    }

    if (rawTag == "input")
    {
        if (inputType == "checkbox")
            node.tag = "CheckBox";
        else if (inputType == "password")
        {
            node.tag = "TextField";
            node.setProp("password", "true", false);
        }
        else
            node.tag = "TextField";
    }

    foreach (ref ch; x.children)
    {
        if (ch.isText && (node.tag == "Text" || node.tag == "Button" || node.tag == "CheckBox"))
        {
            node.text = node.text.length ? node.text ~ " " ~ ch.text : ch.text;
        }
        else if (ch.isExpr && (node.tag == "Text" || node.tag == "Button") && !node.text.length && !node.hasProp("text"))
        {
            node.setProp("text", ch.text, false, true);
        }
        else
        {
            node.children ~= convertJsxNode(ch);
        }
    }
    return node;
}

private void applyJsxStyleObject(ref AdapterNode node, string raw) @safe pure
{
    auto s = trimAscii(raw);
    if (s.length >= 2 && s[0] == '{' && s[$ - 1] == '}')
        s = s[1 .. $ - 1];
    size_t i = 0;
    while (i < s.length)
    {
        while (i < s.length && (isWs(s[i]) || s[i] == ','))
            i++;
        if (i >= s.length)
            break;
        const ks = i;
        while (i < s.length && s[i] != ':' && s[i] != ',')
            i++;
        if (i >= s.length || s[i] != ':')
            continue;
        auto key = stripQuotes(trimAscii(s[ks .. i]));
        i++; // :
        while (i < s.length && isWs(s[i]))
            i++;
        string val;
        if (i < s.length && (s[i] == '"' || s[i] == '\''))
        {
            const q = s[i++];
            const vs = i;
            while (i < s.length && s[i] != q)
                i++;
            val = s[vs .. i];
            if (i < s.length)
                i++;
        }
        else
        {
            const vs = i;
            while (i < s.length && s[i] != ',')
                i++;
            val = trimAscii(s[vs .. i]);
        }
        if (i < s.length && s[i] == ',')
            i++;
        applySingleCssDecl(node, key, val);
    }
}

private void applyHeadingDefaults(ref AdapterNode node, string rawTag) @safe pure
{
    switch (rawTag)
    {
    case "h1": node.setProp("font_size", "24", false); node.setProp("bold", "true", false); break;
    case "h2": node.setProp("font_size", "20", false); node.setProp("bold", "true", false); break;
    case "h3": node.setProp("font_size", "17", false); node.setProp("bold", "true", false); break;
    case "h4": node.setProp("font_size", "15", false); node.setProp("bold", "true", false); break;
    default: break;
    }
}

private string mapJsxTag(string tag) @safe pure
{
    switch (tag)
    {
    case "VStack":
        return "VStack";
    case "HStack":
        return "HStack";
    case "FlowBox":
        return "FlowBox";
    case "ScrollView":
        return "ScrollView";
    case "Canvas":
        return "Canvas";
    case "Spacer":
        return "Spacer";
    case "Text":
    case "p":
    case "span":
    case "label":
    case "h1":
    case "h2":
    case "h3":
    case "h4":
    case "h5":
    case "h6":
        return "Text";
    case "Button":
    case "button":
        return "Button";
    case "TextField":
    case "input":
    case "textarea":
        return "TextField";
    case "CheckBox":
        return "CheckBox";
    case "Container":
    case "div":
    case "section":
    case "main":
    case "header":
    case "footer":
    default:
        return "Container";
    }
}

private bool hasClassToken(string s, string tok) @safe @nogc pure nothrow
{
    size_t i = 0;
    while (i < s.length)
    {
        while (i < s.length && isWs(s[i])) i++;
        const start = i;
        while (i < s.length && !isWs(s[i])) i++;
        if (s[start .. i] == tok)
            return true;
    }
    return false;
}

/// Translate JSX/TSX subset into Dew CTFE markup.
string jsxToMarkup(string src) @safe pure
{
    auto node = parseJsx(src);
    return emitMarkup(node);
}

/// CTFE: lower JSX/TSX subset straight to Pure D DSL code.
template importJsx(string src)
{
    enum importJsx = compileMarkup(jsxToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    void saveProfile() @safe {}

    enum jsxSrc = `
        <VStack gap={12} padding={16} style={{ backgroundColor: "#1e293b" }}>
            {/* header comment */}
            <Text fontSize={18} bold={true}>JSX Ready</Text>
            <div style={{ flexDirection: "row", gap: 8 }}>
                <input type="checkbox" checked={true} />
                <Button onClick={() => saveProfile()}>Save</Button>
            </div>
        </VStack>
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importJsx!jsxSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].spacing == 12);
    assert(app.ui.store[root.id].padding == 16);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x1e, 0x29, 0x3b, 255));
    bool sawText, sawRow, sawChk, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "JSX Ready" && n.bold && n.fontSize == 18)
            sawText = true;
        if (n.kind == NodeKind.HStack && n.spacing == 8)
            sawRow = true;
        if (n.kind == NodeKind.CheckBox && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Save")
            sawBtn = true;
    }
    assert(sawText && sawRow && sawChk && sawBtn);
}
