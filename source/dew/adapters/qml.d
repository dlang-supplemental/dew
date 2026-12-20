/// QML subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.qml;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a QML snippet into `AdapterNode`.
AdapterNode parseQml(string src) @safe pure
{
    size_t i = 0;
    while (i < src.length)
    {
        skipQmlWs(src, i);
        if (i >= src.length)
            break;
        auto id = readQmlIdent(src, i);
        if (!id.length)
        {
            i++;
            continue;
        }
        // Skip `import ...` and `pragma ...` lines
        if (id == "import" || id == "pragma")
        {
            while (i < src.length && src[i] != '\n')
                i++;
            continue;
        }
        skipQmlWs(src, i);
        if (i < src.length && src[i] == '{')
        {
            auto body_ = scanBalancedBraces(src, i);
            return parseQmlBlock(mapQmlTag(id), body_);
        }
    }
    AdapterNode empty;
    empty.tag = "Container";
    return empty;
}

private AdapterNode parseQmlBlock(string tag, string body_) @safe pure
{
    AdapterNode node;
    node.tag = tag;
    size_t i = 0;
    while (i < body_.length)
    {
        skipQmlWs(body_, i);
        if (i >= body_.length)
            break;
        // Pass through Dew inline D splice `@{ ... }`
        if (i + 1 < body_.length && body_[i] == '@' && body_[i + 1] == '{')
        {
            i++;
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
        auto id = readQmlIdent(body_, i);
        if (!id.length)
        {
            i++;
            continue;
        }
        // Skip `property type name: ...` and `signal ...`
        if (id == "property" || id == "signal" || id == "function" || id == "required")
        {
            while (i < body_.length && body_[i] != '\n' && body_[i] != ';')
            {
                if (body_[i] == '{')
                    scanBalancedBraces(body_, i);
                else
                    i++;
            }
            if (i < body_.length && body_[i] == ';')
                i++;
            continue;
        }
        skipQmlWs(body_, i);
        // Nested child element: `Tag { ... }`
        if (i < body_.length && body_[i] == '{')
        {
            auto sub = scanBalancedBraces(body_, i);
            node.children ~= parseQmlBlock(mapQmlTag(id), sub);
            continue;
        }
        // Property assignment: `prop: value` (allows dotted props like `font.pixelSize`, `anchors.fill`)
        if (i < body_.length && body_[i] == ':')
        {
            i++;
            skipQmlWs(body_, i);
            string val;
            bool isStr;
            if (i < body_.length && body_[i] == '{')
            {
                val = trimAscii(scanBalancedBraces(body_, i));
            }
            else if (i < body_.length && (body_[i] == '"' || body_[i] == '\''))
            {
                val = readQmlQuoted(body_, i);
                isStr = true;
            }
            else
            {
                const vs = i;
                while (i < body_.length && body_[i] != '\n' && body_[i] != ';' && body_[i] != '}')
                    i++;
                val = trimAscii(body_[vs .. i]);
            }
            if (i < body_.length && body_[i] == ';')
                i++;
            applyQmlProp(node, id, val, isStr);
            continue;
        }
        if (i == save)
            i++;
    }
    return node;
}

private void applyQmlProp(ref AdapterNode node, string name, string val, bool isStr) @safe pure
{
    switch (name)
    {
    case "id":
        node.setProp("anchor_id", val, true);
        break;
    case "text":
        node.text = val;
        break;
    case "placeholderText":
        node.setProp("placeholder", val, true);
        break;
    case "spacing":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "padding":
        node.setProp("padding", stripUnitForScalar(val), false);
        break;
    case "leftPadding":
    case "rightPadding":
        node.setProp("padding_x", stripUnitForScalar(val), false);
        break;
    case "topPadding":
    case "bottomPadding":
        node.setProp("padding_y", stripUnitForScalar(val), false);
        break;
    case "width":
        if (val != "parent.width")
            node.setProp("width", normalizeCssLength(val), false);
        else
            node.setProp("width", "100%", false);
        break;
    case "height":
        if (val != "parent.height")
            node.setProp("height", normalizeCssLength(val), false);
        else
            node.setProp("height", "100%", false);
        break;
    case "anchors.fill":
        if (val == "parent")
        {
            node.setProp("width", "100%", false);
            node.setProp("height", "100%", false);
        }
        break;
    case "Layout.fillWidth":
    case "Layout.fillHeight":
        if (toLowerAscii(val) == "true")
            node.setProp("flex_grow", "1", false);
        break;
    case "Layout.minimumWidth":
        node.setProp("min_width", normalizeCssLength(val), false);
        break;
    case "Layout.minimumHeight":
        node.setProp("min_height", normalizeCssLength(val), false);
        break;
    case "font.pixelSize":
    case "font.pointSize":
        node.setProp("font_size", stripUnitForScalar(val), false);
        break;
    case "font.bold":
        node.setProp("bold", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "font.family":
        node.setProp("font_family", stripQuotes(val), true);
        break;
    case "color":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
        {
            // In QML, `Rectangle.color` is background fill while `Text.color` is foreground ink.
            if (node.tag == "Container" || node.tag == "VStack" || node.tag == "HStack"
                || node.tag == "FlowBox" || node.tag == "Canvas")
                node.setProp("background", hex, false);
            else
                node.setProp("color", hex, false);
        }
        break;
    case "background":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp("background", hex, false);
        break;
    case "checked":
        node.setProp("checked", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "wrapMode":
        node.setProp("wrap", (val != "Text.NoWrap" && val != "NoWrap" && val != "false") ? "true" : "false", false);
        break;
    case "echoMode":
        if (val == "TextInput.Password" || val == "Password")
            node.setProp("password", "true", false);
        break;
    case "clip":
        node.setProp("clip_content", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "onClicked":
        auto fn = extractCallbackIdent(val);
        if (fn.length)
            node.setProp("on_click", fn, false, false, true);
        break;
    default:
        break;
    }
}

private string mapQmlTag(string tag) @safe pure
{
    switch (tag)
    {
    case "Column":
    case "ColumnLayout":
    case "VerticalBox":
    case "VStack":
        return "VStack";
    case "Row":
    case "RowLayout":
    case "HorizontalBox":
    case "HStack":
        return "HStack";
    case "Flow":
    case "FlowBox":
        return "FlowBox";
    case "Item":
    case "Rectangle":
    case "ApplicationWindow":
    case "Window":
    case "Pane":
    case "Frame":
    case "Container":
        return "Container";
    case "ScrollView":
    case "Flickable":
        return "ScrollView";
    case "Canvas":
        return "Canvas";
    case "Text":
    case "Label":
        return "Text";
    case "Button":
    case "ToolButton":
        return "Button";
    case "TextField":
    case "TextInput":
    case "TextArea":
        return "TextField";
    case "CheckBox":
    case "Switch":
        return "CheckBox";
    case "Spacer":
        return "Spacer";
    default:
        return tag;
    }
}

private void skipQmlWs(string s, ref size_t i) @safe pure nothrow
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

private string readQmlIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    if (i >= s.length || !isIdentStart(s[i]))
        return null;
    i++;
    while (i < s.length && (isIdentChar(s[i]) || s[i] == '.'))
        i++;
    return s[start .. i];
}

private string readQmlQuoted(string s, ref size_t i) @safe pure
{
    const q = s[i++];
    string out_;
    while (i < s.length && s[i] != q)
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

/// Translate QML subset into Dew CTFE markup.
string qmlToMarkup(string src) @safe pure
{
    auto node = parseQml(src);
    return emitMarkup(node);
}

/// CTFE: lower QML subset straight to Pure D DSL code.
template importQml(string src)
{
    enum importQml = compileMarkup(qmlToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;
    import dew.units : Length;

    void handleClick() @safe {}

    enum qmlSrc = `
        import QtQuick 2.15
        import QtQuick.Controls 2.15
        Column {
            spacing: 10
            padding: 14
            Rectangle {
                color: "#0f172a"
                width: 240
                height: 48
                Text { text: "QML Title"; font.pixelSize: 18; font.bold: true; color: "#ffffff" }
            }
            Row {
                spacing: 6
                TextField { placeholderText: "Query"; Layout.fillWidth: true }
                Button { text: "Run"; onClicked: { handleClick() } }
            }
        }
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importQml!qmlSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    bool sawTitle, sawBg, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "QML Title" && n.fontSize == 18 && n.bold)
            sawTitle = true;
        if (n.kind == NodeKind.Container && n.bgColor == ColorRgba(0x0f, 0x17, 0x2a, 255))
            sawBg = true;
        if (n.kind == NodeKind.Button && n.text == "Run")
            sawBtn = true;
    }
    assert(sawTitle && sawBg && sawBtn);
}
