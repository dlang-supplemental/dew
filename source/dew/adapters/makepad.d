/// Makepad `live_design!` subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.makepad;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a Makepad `live_design!` DSL snippet into `AdapterNode`.
AdapterNode parseMakepad(string src) @safe pure
{
    size_t i = 0;
    string body_ = src;
    skipMpWs(src, i);
    // Unwrap optional `live_design! { ... }`
    if (i < src.length && isIdentStart(src[i]))
    {
        const save = i;
        auto kw = readMpIdent(src, i);
        skipMpWs(src, i);
        if (kw == "live_design" && i < src.length && src[i] == '!')
        {
            i++;
            skipMpWs(src, i);
            if (i < src.length && src[i] == '{')
                body_ = scanBalancedBraces(src, i);
        }
        else
            i = save;
    }

    size_t j = 0;
    while (j < body_.length)
    {
        skipMpWs(body_, j);
        if (j >= body_.length)
            break;
        // Skip `use ...;`
        const save = j;
        auto ident = readMpIdent(body_, j);
        if (ident == "use")
        {
            while (j < body_.length && body_[j] != ';')
                j++;
            if (j < body_.length)
                j++;
            continue;
        }
        skipMpWs(body_, j);
        string assignedName;
        if (ident.length && j < body_.length && body_[j] == '=')
        {
            assignedName = ident;
            j++;
            skipMpWs(body_, j);
            if (j < body_.length && body_[j] == '{')
            {
                // Anonymous block assignment
                auto blk = scanBalancedBraces(body_, j);
                auto n = parseMakepadBlock("Container", blk);
                if (assignedName.length)
                    n.setProp("anchor_id", assignedName, true);
                return n;
            }
        }
        else
            j = save;

        skipMpWs(body_, j);
        if (j < body_.length && body_[j] == '<')
        {
            auto widgetType = readMpAngleType(body_, j);
            skipMpWs(body_, j);
            string blk;
            if (j < body_.length && body_[j] == '{')
                blk = scanBalancedBraces(body_, j);
            auto n = parseMakepadBlock(mapMakepadTag(widgetType), blk);
            if (assignedName.length)
                n.setProp("anchor_id", assignedName, true);
            return n;
        }
        if (j == save)
            j++;
    }

    AdapterNode fallback;
    fallback.tag = "Container";
    return fallback;
}

private AdapterNode parseMakepadBlock(string tag, string body_) @safe pure
{
    AdapterNode node;
    node.tag = tag;
    size_t i = 0;
    while (i < body_.length)
    {
        skipMpWs(body_, i);
        if (i >= body_.length)
            break;
        if (body_[i] == ',')
        {
            i++;
            continue;
        }
        // Unnamed child widget: `<Label> { ... }`
        if (body_[i] == '<')
        {
            auto wtype = readMpAngleType(body_, i);
            skipMpWs(body_, i);
            string blk;
            if (i < body_.length && body_[i] == '{')
                blk = scanBalancedBraces(body_, i);
            node.children ~= parseMakepadBlock(mapMakepadTag(wtype), blk);
            continue;
        }
        const save = i;
        auto name = readMpIdent(body_, i);
        if (!name.length)
        {
            i++;
            continue;
        }
        skipMpWs(body_, i);
        // Named child widget: `header = <View> { ... }`
        if (i < body_.length && body_[i] == '=')
        {
            i++;
            skipMpWs(body_, i);
            if (i < body_.length && body_[i] == '<')
            {
                auto wtype = readMpAngleType(body_, i);
                skipMpWs(body_, i);
                string blk;
                if (i < body_.length && body_[i] == '{')
                    blk = scanBalancedBraces(body_, i);
                auto child = parseMakepadBlock(mapMakepadTag(wtype), blk);
                child.setProp("anchor_id", name, true);
                node.children ~= child;
                continue;
            }
            // Skip non-widget assignment
            while (i < body_.length && body_[i] != '\n' && body_[i] != ',')
                i++;
            continue;
        }
        // Property: `prop: value`
        if (i < body_.length && body_[i] == ':')
        {
            i++;
            skipMpWs(body_, i);
            if (i < body_.length && body_[i] == '{')
            {
                auto sub = scanBalancedBraces(body_, i);
                applyMakepadSubObject(node, name, sub);
                continue;
            }
            if (i < body_.length && body_[i] == '"')
            {
                auto s = readMpQuoted(body_, i);
                if (i < body_.length && body_[i] == ',')
                    i++;
                applyMakepadProp(node, name, s, true);
                continue;
            }
            const vs = i;
            int parens = 0;
            while (i < body_.length)
            {
                if (body_[i] == '(') parens++;
                else if (body_[i] == ')' && parens > 0) parens--;
                else if (parens == 0 && (body_[i] == ',' || body_[i] == '\n' || body_[i] == ';'))
                    break;
                i++;
            }
            auto val = trimAscii(body_[vs .. i]);
            if (i < body_.length && (body_[i] == ',' || body_[i] == ';'))
                i++;
            applyMakepadProp(node, name, val, false);
            continue;
        }
        if (i == save)
            i++;
    }
    return node;
}

private void applyMakepadSubObject(ref AdapterNode node, string name, string sub) @safe pure
{
    size_t i = 0;
    float padL = -1, padR = -1, padT = -1, padB = -1;
    while (i < sub.length)
    {
        skipMpWs(sub, i);
        if (i >= sub.length)
            break;
        if (sub[i] == ',') { i++; continue; }
        auto k = readMpIdent(sub, i);
        if (!k.length) { i++; continue; }
        skipMpWs(sub, i);
        if (i >= sub.length || sub[i] != ':')
            continue;
        i++;
        skipMpWs(sub, i);
        if (i < sub.length && sub[i] == '{')
        {
            auto inner = scanBalancedBraces(sub, i);
            if (name == "draw_text" && k == "text_style")
                applyMakepadSubObject(node, "text_style", inner);
            continue;
        }
        string val;
        if (i < sub.length && sub[i] == '"')
            val = readMpQuoted(sub, i);
        else
        {
            const vs = i;
            while (i < sub.length && sub[i] != ',' && sub[i] != '\n' && sub[i] != ';')
                i++;
            val = trimAscii(sub[vs .. i]);
        }
        if (i < sub.length && (sub[i] == ',' || sub[i] == ';'))
            i++;

        if (name == "padding")
        {
            const fv = parseFloatSafe(val);
            if (k == "left") padL = fv;
            else if (k == "right") padR = fv;
            else if (k == "top") padT = fv;
            else if (k == "bottom") padB = fv;
        }
        else if (name == "align")
        {
            const fv = parseFloatSafe(val);
            string tok = fv >= 0.9f ? "end" : (fv >= 0.4f ? "center" : "start");
            if (k == "x")
                node.setProp(node.tag == "VStack" ? "align_items" : "justify_content", tok, false);
            else if (k == "y")
                node.setProp(node.tag == "VStack" ? "justify_content" : "align_items", tok, false);
        }
        else if (name == "draw_bg" && k == "color")
        {
            auto hex = normalizeColorToHex(val);
            if (hex.length)
                node.setProp("background", hex, false);
        }
        else if (name == "draw_text" && k == "color")
        {
            auto hex = normalizeColorToHex(val);
            if (hex.length)
                node.setProp("color", hex, false);
        }
        else if (name == "text_style" && k == "font_size")
        {
            node.setProp("font_size", stripUnitForScalar(val), false);
        }
    }
    if (name == "padding")
    {
        if (padL >= 0 || padR >= 0)
            node.setProp("padding_x", trimNum(padL >= 0 ? padL : padR), false);
        if (padT >= 0 || padB >= 0)
            node.setProp("padding_y", trimNum(padT >= 0 ? padT : padB), false);
    }
}

private void applyMakepadProp(ref AdapterNode node, string name, string val, bool isStr) @safe pure
{
    switch (name)
    {
    case "flow":
        if (val == "Down" || val == "Flow::Down")
            node.tag = "VStack";
        else if (val == "Right" || val == "Flow::Right")
            node.tag = "HStack";
        else if (val == "RightWrap" || val == "Flow::RightWrap")
            node.tag = "FlowBox";
        break;
    case "width":
        applyMakepadSize(node, "width", val);
        break;
    case "height":
        applyMakepadSize(node, "height", val);
        break;
    case "spacing":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "padding":
        node.setProp("padding", stripUnitForScalar(val), false);
        break;
    case "text":
        node.text = val;
        break;
    case "empty_message":
        node.setProp("placeholder", val, true);
        break;
    case "on_click":
        auto fn = extractCallbackIdent(val);
        if (fn.length)
            node.setProp("on_click", fn, false, false, true);
        break;
    default:
        break;
    }
}

private void applyMakepadSize(ref AdapterNode node, string prop, string val) @safe pure
{
    auto t = trimAscii(val);
    if (t == "Fill" || t == "Size::Fill")
    {
        node.setProp(prop, "100%", false);
        if (!node.hasProp("flex_grow"))
            node.setProp("flex_grow", "1", false);
    }
    else if (t == "Fit" || t == "Size::Fit")
    {
        node.setProp(prop, "auto", false);
    }
    else if (t.length > 7 && t[0 .. 6] == "Fixed(" && t[$ - 1] == ')')
    {
        node.setProp(prop, normalizeCssLength(t[6 .. $ - 1]), false);
    }
    else
    {
        node.setProp(prop, normalizeCssLength(t), false);
    }
}

private string mapMakepadTag(string t) @safe pure
{
    switch (t)
    {
    case "ScrollYView":
    case "ScrollXView":
    case "ScrollXYView":
        return "ScrollView";
    case "Label":
        return "Text";
    case "Button":
    case "ButtonIcon":
        return "Button";
    case "TextInput":
        return "TextField";
    case "CheckBox":
        return "CheckBox";
    case "Filler":
        return "Spacer";
    case "View":
    case "RoundedView":
    case "SolidView":
    case "RectShadowView":
    case "Window":
    default:
        return "Container";
    }
}

private string readMpAngleType(string s, ref size_t i) @safe pure nothrow
{
    if (i >= s.length || s[i] != '<')
        return null;
    i++;
    const start = i;
    while (i < s.length && s[i] != '>')
        i++;
    auto res = trimAscii(s[start .. i]);
    if (i < s.length && s[i] == '>')
        i++;
    return res;
}

private void skipMpWs(string s, ref size_t i) @safe pure nothrow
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

private string readMpIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    if (i >= s.length || !isIdentStart(s[i]))
        return null;
    i++;
    while (i < s.length && (isIdentChar(s[i]) || s[i] == ':'))
    {
        if (s[i] == ':' && !(i + 1 < s.length && s[i + 1] == ':'))
            break;
        if (s[i] == ':')
            i++;
        i++;
    }
    return s[start .. i];
}

private string readMpQuoted(string s, ref size_t i) @safe pure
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

private string trimNum(float v) @safe pure
{
    import std.conv : to;
    const iv = cast(int) v;
    if (cast(float) iv == v)
        return to!string(iv);
    return to!string(v);
}

/// Translate Makepad `live_design!` DSL into Dew CTFE markup.
string makepadToMarkup(string src) @safe pure
{
    auto node = parseMakepad(src);
    return emitMarkup(node);
}

/// CTFE: lower Makepad `live_design!` subset straight to Pure D DSL code.
template importMakepad(string src)
{
    enum importMakepad = compileMarkup(makepadToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;
    import dew.units : Length;

    enum mpSrc = `
        live_design! {
            use link::widgets::*;
            AppRoot = <View> {
                flow: Down,
                spacing: 10,
                padding: { left: 16, right: 16, top: 8, bottom: 8 },
                draw_bg: { color: #0f172a },
                title = <Label> {
                    text: "Makepad Ready",
                    draw_text: { color: #ffffff, text_style: { font_size: 20 } }
                }
                row = <View> {
                    flow: Right,
                    spacing: 6,
                    query = <TextInput> { width: Fill, empty_message: "Search..." }
                    go_btn = <Button> { text: "Go" }
                }
            }
        }
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importMakepad!mpSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].paddingX == 16);
    assert(app.ui.store[root.id].paddingY == 8);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x0f, 0x17, 0x2a, 255));
    bool sawLabel, sawInput, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Makepad Ready" && n.fontSize == 20)
            sawLabel = true;
        if (n.kind == NodeKind.TextField && n.placeholder == "Search...")
            sawInput = true;
        if (n.kind == NodeKind.Button && n.text == "Go")
            sawBtn = true;
    }
    assert(sawLabel && sawInput && sawBtn);
}
