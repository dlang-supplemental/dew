/// Godot `.tscn` Control scene files → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.godot;

import dew.adapters.common;
import dew.markup.ctfe;
import std.conv : to;

/// Parse a Godot `.tscn` scene into a reconstructed `AdapterNode` tree.
AdapterNode parseGodot(string src) @safe pure
{
    struct SceneNode
    {
        string path;
        string parentPath;
        AdapterNode ir;
    }

    SceneNode[] nodes;
    int curIdx = -1;

    struct Conn
    {
        string signal;
        string fromPath;
        string method;
    }
    Conn[] conns;

    size_t pos = 0;
    while (pos < src.length)
    {
        size_t lineEnd = pos;
        while (lineEnd < src.length && src[lineEnd] != '\n')
            lineEnd++;
        auto line = trimAscii(src[pos .. lineEnd]);
        pos = lineEnd < src.length ? lineEnd + 1 : lineEnd;
        if (!line.length || line[0] == ';')
            continue;

        if (line[0] == '[' && line[$ - 1] == ']')
        {
            auto inner = trimAscii(line[1 .. $ - 1]);
            curIdx = -1;
            if (startsWithPrefix(inner, "node "))
            {
                auto name = extractHeaderAttr(inner, "name");
                auto type = extractHeaderAttr(inner, "type");
                auto parent = extractHeaderAttr(inner, "parent");
                string path;
                if (!parent.length)
                    path = ".";
                else if (parent == ".")
                    path = name;
                else
                    path = parent ~ "/" ~ name;

                AdapterNode ir;
                ir.tag = mapGodotTag(type);
                if (type == "TextEdit")
                    ir.setProp("multiline", "true", false);
                if (name.length)
                    ir.setProp("anchor_id", name, true);
                nodes ~= SceneNode(path, parent, ir);
                curIdx = cast(int)(nodes.length - 1);
            }
            else if (startsWithPrefix(inner, "connection "))
            {
                auto sig = extractHeaderAttr(inner, "signal");
                auto from = extractHeaderAttr(inner, "from");
                auto method = extractHeaderAttr(inner, "method");
                if (sig.length && from.length && method.length)
                    conns ~= Conn(sig, from, method);
            }
            continue;
        }

        if (curIdx >= 0)
        {
            const eq = findEq(line);
            if (eq > 0)
            {
                auto key = trimAscii(line[0 .. eq]);
                auto val = trimAscii(line[eq + 1 .. $]);
                applyGodotProp(nodes[curIdx].ir, key, val);
            }
        }
    }

    if (!nodes.length)
    {
        AdapterNode empty;
        empty.tag = "Container";
        return empty;
    }

    // Wire `[connection signal="pressed" ...]` onto target nodes
    foreach (ref c; conns)
    {
        if (c.signal == "pressed")
        {
            foreach (ref sn; nodes)
            {
                if (sn.path == c.fromPath || sn.ir.getProp("anchor_id") == c.fromPath)
                {
                    sn.ir.setProp("on_click", extractCallbackIdent(c.method), false, false, true);
                    break;
                }
            }
        }
    }

    // Build tree bottom-up so child mutations are preserved in parent structs
    for (ptrdiff_t idx = cast(ptrdiff_t) nodes.length - 1; idx >= 1; idx--)
    {
        auto parentPath = nodes[idx].parentPath;
        bool attached = false;
        for (ptrdiff_t p = idx - 1; p >= 0; p--)
        {
            if (nodes[p].path == parentPath || (parentPath == "." && p == 0))
            {
                nodes[p].ir.children ~= nodes[idx].ir;
                attached = true;
                break;
            }
        }
        if (!attached)
            nodes[0].ir.children ~= nodes[idx].ir;
    }

    // Reverse appended children on every node to restore source order
    reverseChildrenRec(nodes[0].ir);
    return nodes[0].ir;
}

private void reverseChildrenRec(ref AdapterNode n) @safe pure
{
    if (n.children.length > 1)
    {
        size_t lo = 0, hi = n.children.length - 1;
        while (lo < hi)
        {
            auto tmp = n.children[lo];
            n.children[lo] = n.children[hi];
            n.children[hi] = tmp;
            lo++;
            hi--;
        }
    }
    foreach (ref ch; n.children)
        reverseChildrenRec(ch);
}

private void applyGodotProp(ref AdapterNode node, string key, string val) @safe pure
{
    switch (key)
    {
    case "text":
        node.text = stripQuotes(val);
        break;
    case "placeholder_text":
        node.setProp("placeholder", stripQuotes(val), true);
        break;
    case "button_pressed":
        node.setProp("checked", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "secret":
        node.setProp("password", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "autowrap_mode":
        node.setProp("wrap", parseIntSafe(val) > 0 ? "true" : "false", false);
        break;
    case "custom_minimum_size":
        // Vector2(200, 40)
        float w, h;
        if (parseVector2(val, w, h))
        {
            if (w > 0) node.setProp("min_width", fmtNum(w) ~ "px", false);
            if (h > 0) node.setProp("min_height", fmtNum(h) ~ "px", false);
        }
        break;
    case "color":
        auto hex = parseGodotColor(val);
        if (hex.length)
            node.setProp("background", hex, false);
        break;
    case "theme_override_constants/separation":
        node.setProp("spacing", stripUnitForScalar(val), false);
        break;
    case "theme_override_constants/margin_left":
    case "theme_override_constants/margin_right":
        node.setProp("padding_x", stripUnitForScalar(val), false);
        break;
    case "theme_override_constants/margin_top":
    case "theme_override_constants/margin_bottom":
        node.setProp("padding_y", stripUnitForScalar(val), false);
        break;
    case "theme_override_font_sizes/font_size":
        node.setProp("font_size", stripUnitForScalar(val), false);
        break;
    case "theme_override_colors/font_color":
        auto hex = parseGodotColor(val);
        if (hex.length)
            node.setProp("color", hex, false);
        break;
    case "size_flags_stretch_ratio":
        node.setProp("flex_grow", stripUnitForScalar(val), false);
        break;
    default:
        break;
    }
}

private bool parseVector2(string val, out float x, out float y) @safe pure
{
    auto t = trimAscii(val);
    if (t.length < 9 || t[0 .. 8] != "Vector2(" || t[$ - 1] != ')')
        return false;
    auto parts = splitChar(t[8 .. $ - 1], ',');
    if (parts.length < 2)
        return false;
    x = parseFloatSafe(parts[0]);
    y = parseFloatSafe(parts[1]);
    return true;
}

private string parseGodotColor(string val) @safe pure
{
    auto t = trimAscii(val);
    if (t.length >= 7 && t[0 .. 6] == "Color(" && t[$ - 1] == ')')
    {
        auto inner = t[6 .. $ - 1];
        if (inner.length && (inner[0] == '"' || inner[0] == '\''))
            return normalizeColorToHex(stripQuotes(inner));
        auto parts = splitChar(inner, ',');
        if (parts.length >= 3)
        {
            const r = toHexByte(parseFloatSafe(parts[0]));
            const g = toHexByte(parseFloatSafe(parts[1]));
            const b = toHexByte(parseFloatSafe(parts[2]));
            const a = parts.length >= 4 ? toHexByte(parseFloatSafe(parts[3])) : "ff";
            return "#" ~ r ~ g ~ b ~ a;
        }
    }
    return normalizeColorToHex(t);
}

private string toHexByte(float f) @safe pure
{
    int v = cast(int)(f * 255.0f + 0.5f);
    if (v < 0) v = 0;
    if (v > 255) v = 255;
    static immutable char[16] digits = "0123456789abcdef";
    char[2] b = [digits[v >> 4], digits[v & 0xF]];
    return b[].idup;
}

private string fmtNum(float v) @safe pure
{
    const iv = cast(int) v;
    if (cast(float) iv == v)
        return to!string(iv);
    return to!string(v);
}

private string mapGodotTag(string type) @safe pure
{
    switch (type)
    {
    case "VBoxContainer":
        return "VStack";
    case "HBoxContainer":
        return "HStack";
    case "HFlowContainer":
    case "FlowContainer":
        return "FlowBox";
    case "ScrollContainer":
        return "ScrollView";
    case "Label":
    case "RichTextLabel":
        return "Text";
    case "Button":
        return "Button";
    case "LineEdit":
    case "TextEdit":
        return "TextField";
    case "CheckBox":
    case "CheckButton":
        return "CheckBox";
    case "PanelContainer":
    case "MarginContainer":
    case "Control":
    case "ColorRect":
    case "CenterContainer":
    default:
        return "Container";
    }
}

private string extractHeaderAttr(string header, string key) @safe pure
{
    auto pat = key ~ "=\"";
    for (size_t i = 0; i + pat.length <= header.length; i++)
    {
        if (header[i .. i + pat.length] == pat)
        {
            const vs = i + pat.length;
            size_t j = vs;
            while (j < header.length && header[j] != '"')
                j++;
            return header[vs .. j];
        }
    }
    return null;
}

private bool startsWithPrefix(string s, string p) @safe @nogc pure nothrow
{
    return s.length >= p.length && s[0 .. p.length] == p;
}

private ptrdiff_t findEq(string s) @safe @nogc pure nothrow
{
    foreach (i, c; s)
        if (c == '=')
            return cast(ptrdiff_t) i;
    return -1;
}

/// Translate Godot `.tscn` scene into Dew CTFE markup.
string godotToMarkup(string src) @safe pure
{
    auto node = parseGodot(src);
    return emitMarkup(node);
}

/// CTFE: lower Godot `.tscn` subset straight to Pure D DSL code.
template importGodot(string src)
{
    enum importGodot = compileMarkup(godotToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.dsl;
    import dew.node : NodeKind;

    void onPlay() @safe {}

    enum tscnSrc = `
[gd_scene format=3]

[node name="Root" type="VBoxContainer"]
theme_override_constants/separation = 10

[node name="Title" type="Label" parent="."]
text = "Godot Scene"
theme_override_font_sizes/font_size = 20

[node name="Row" type="HBoxContainer" parent="."]
theme_override_constants/separation = 6

[node name="Input" type="LineEdit" parent="Row"]
placeholder_text = "Name"

[node name="PlayBtn" type="Button" parent="Row"]
text = "Play"

[connection signal="pressed" from="Row/PlayBtn" to="." method="onPlay"]
`;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importGodot!tscnSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].spacing == 10);
    bool sawTitle, sawRow, sawInput, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Godot Scene" && n.fontSize == 20)
            sawTitle = true;
        if (n.kind == NodeKind.HStack && n.spacing == 6)
            sawRow = true;
        if (n.kind == NodeKind.TextField && n.placeholder == "Name")
            sawInput = true;
        if (n.kind == NodeKind.Button && n.text == "Play")
            sawBtn = true;
    }
    assert(sawTitle && sawRow && sawInput && sawBtn);
}
