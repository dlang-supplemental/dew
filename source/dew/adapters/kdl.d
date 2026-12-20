/// KDL v1/v2 layout documents → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.kdl;

import dew.adapters.common;
import dew.markup.ctfe;

/**
 * Parse a KDL UI document into `AdapterNode`:
 * ---
 * VStack spacing=12 padding=16 {
 *   Text "Hello" bold=#true font_size=18
 *   Button text="Save" on_click="saveProfile"
 * }
 * ---
 */
AdapterNode parseKdl(string src) @safe pure
{
    size_t i = 0;
    AdapterNode[] roots;
    while (i < src.length)
    {
        skipKdlWsAndComments(src, i);
        if (i >= src.length)
            break;
        if (src[i] == ';')
        {
            i++;
            continue;
        }
        // Slashdash comment `/- <node>`
        if (i + 1 < src.length && src[i] == '/' && src[i + 1] == '-')
        {
            i += 2;
            parseKdlNode(src, i);
            continue;
        }
        auto n = parseKdlNode(src, i);
        if (n.tag.length)
            roots ~= n;
    }
    if (roots.length == 1)
        return roots[0];
    AdapterNode wrap;
    wrap.tag = "VStack";
    wrap.children = roots;
    return wrap;
}

private AdapterNode parseKdlNode(string s, ref size_t i) @safe pure
{
    skipKdlWsAndComments(s, i);
    AdapterNode node;
    auto tag = readKdlIdentOrString(s, i);
    if (!tag.length)
    {
        if (i < s.length)
            i++;
        return node;
    }
    node.tag = mapKdlTag(tag);

    while (i < s.length)
    {
        skipKdlInlineWs(s, i);
        if (i >= s.length)
            break;
        const c = s[i];
        if (c == '\n' || c == '\r' || c == ';' || c == '}')
        {
            if (c == ';' || c == '\n' || c == '\r')
                i++;
            break;
        }
        // Child block `{ ... }`
        if (c == '{')
        {
            auto body_ = scanBalancedBraces(s, i);
            size_t j = 0;
            while (j < body_.length)
            {
                skipKdlWsAndComments(body_, j);
                if (j >= body_.length)
                    break;
                if (body_[j] == ';')
                {
                    j++;
                    continue;
                }
                if (j + 1 < body_.length && body_[j] == '/' && body_[j + 1] == '-')
                {
                    j += 2;
                    parseKdlNode(body_, j);
                    continue;
                }
                auto ch = parseKdlNode(body_, j);
                if (ch.tag.length)
                    node.children ~= ch;
            }
            // Advance past optional line terminator after `}`
            skipKdlInlineWs(s, i);
            if (i < s.length && (s[i] == ';' || s[i] == '\n' || s[i] == '\r'))
                i++;
            break;
        }
        // Line comment terminates node
        if (c == '/' && i + 1 < s.length && s[i + 1] == '/')
        {
            i += 2;
            while (i < s.length && s[i] != '\n')
                i++;
            break;
        }
        // Slashdash property/arg `/- ...`
        if (c == '/' && i + 1 < s.length && s[i + 1] == '-')
        {
            i += 2;
            skipKdlInlineWs(s, i);
            readKdlToken(s, i);
            continue;
        }
        // Inline block comment
        if (c == '/' && i + 1 < s.length && s[i + 1] == '*')
        {
            skipNestedBlockComment(s, i);
            continue;
        }
        // Backslash line continuation
        if (c == '\\')
        {
            i++;
            while (i < s.length && s[i] != '\n')
                i++;
            if (i < s.length)
                i++;
            continue;
        }

        // Positional string arg OR `prop=value`
        if (c == '"' || (c == '#' && i + 1 < s.length && s[i + 1] == '"'))
        {
            auto sarg = readKdlString(s, i);
            if (!node.text.length)
                node.text = sarg;
            continue;
        }

        const save = i;
        auto tok = readKdlIdent(s, i);
        if (!tok.length)
        {
            // Skip stray char
            i = save + 1;
            continue;
        }
        skipKdlInlineWs(s, i);
        if (i < s.length && s[i] == '=')
        {
            i++;
            skipKdlInlineWs(s, i);
            bool isStr;
            auto val = readKdlValue(s, i, isStr);
            applyKdlProp(node, tok, val, isStr);
        }
        else if (!node.text.length && (node.tag == "Text" || node.tag == "Button" || node.tag == "CheckBox"))
        {
            node.text = tok;
        }
    }
    return node;
}

private void applyKdlProp(ref AdapterNode node, string key, string val, bool isStr) @safe pure
{
    auto norm = normalizeKdlKey(key);
    switch (norm)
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
    case "focus_key":
        node.setProp("focus_key", val, true);
        break;
    case "on_click":
        auto fn = extractCallbackIdent(val);
        if (fn.length)
            node.setProp("on_click", fn, false, false, true);
        break;
    case "width":
    case "height":
    case "min_width":
    case "min_height":
        node.setProp(norm, normalizeCssLength(val), false);
        break;
    case "background":
    case "background_color":
    case "color":
        auto hex = normalizeColorToHex(val);
        if (hex.length)
            node.setProp(norm == "background_color" ? "background" : norm, hex, false);
        break;
    case "bold":
    case "wrap":
    case "checked":
    case "password":
    case "multiline":
    case "clip_content":
    case "focusable":
    case "show_grid":
        const lv = toLowerAscii(val);
        node.setProp(norm, (lv == "true" || lv == "#true") ? "true" : "false", false);
        break;
    case "spacing":
    case "padding":
    case "padding_x":
    case "padding_y":
    case "flex_grow":
    case "font_size":
        node.setProp(norm, stripUnitForScalar(val), false);
        break;
    case "align_items":
    case "justify_content":
    case "flex_wrap":
    case "overflow":
    case "cursor":
        node.setProp(norm, normalizeEnumToken(val), false);
        break;
    default:
        node.setProp(norm, val, isStr);
        break;
    }
}

private string mapKdlTag(string tag) @safe pure
{
    switch (tag)
    {
    case "Column":
    case "vstack":
        return "VStack";
    case "Row":
    case "hstack":
        return "HStack";
    case "flow":
    case "flowbox":
        return "FlowBox";
    case "box":
    case "container":
        return "Container";
    case "scroll":
        return "ScrollView";
    case "text":
    case "label":
    case "Label":
        return "Text";
    case "button":
        return "Button";
    case "textfield":
    case "input":
        return "TextField";
    case "checkbox":
        return "CheckBox";
    case "spacer":
        return "Spacer";
    default:
        return tag;
    }
}

private string normalizeKdlKey(string k) @safe pure
{
    char[] buf;
    bool changed;
    foreach (idx, c; k)
    {
        if (c == '-')
        {
            if (!changed) { buf = k.dup; changed = true; }
            buf[idx] = '_';
        }
    }
    return changed ? buf.idup : k;
}

private void skipKdlInlineWs(string s, ref size_t i) @safe pure nothrow
{
    while (i < s.length && (s[i] == ' ' || s[i] == '\t'))
        i++;
}

private void skipKdlWsAndComments(string s, ref size_t i) @safe pure nothrow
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
            skipNestedBlockComment(s, i);
            continue;
        }
        break;
    }
}

private void skipNestedBlockComment(string s, ref size_t i) @safe pure nothrow
{
    i += 2;
    int depth = 1;
    while (i + 1 < s.length && depth > 0)
    {
        if (s[i] == '/' && s[i + 1] == '*')
        {
            depth++;
            i += 2;
        }
        else if (s[i] == '*' && s[i + 1] == '/')
        {
            depth--;
            i += 2;
        }
        else
            i++;
    }
}

private string readKdlIdentOrString(string s, ref size_t i) @safe pure
{
    if (i < s.length && (s[i] == '"' || (s[i] == '#' && i + 1 < s.length && s[i + 1] == '"')))
        return readKdlString(s, i);
    return readKdlIdent(s, i);
}

private string readKdlIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    while (i < s.length)
    {
        const c = s[i];
        if (isWs(c) || c == '=' || c == ';' || c == '{' || c == '}' || c == '(' || c == ')' || c == '"')
            break;
        if (c == '/' && i + 1 < s.length && (s[i + 1] == '/' || s[i + 1] == '*' || s[i + 1] == '-'))
            break;
        i++;
    }
    return s[start .. i];
}

private string readKdlValue(string s, ref size_t i, out bool isStr) @safe pure
{
    if (i < s.length && (s[i] == '"' || (s[i] == '#' && i + 1 < s.length && s[i + 1] == '"')))
    {
        isStr = true;
        return readKdlString(s, i);
    }
    isStr = false;
    auto tok = readKdlIdent(s, i);
    if (tok == "#true") return "true";
    if (tok == "#false") return "false";
    if (tok == "#null") return "";
    return tok;
}

private void readKdlToken(string s, ref size_t i) @safe pure
{
    bool dummy;
    readKdlValue(s, i, dummy);
    skipKdlInlineWs(s, i);
    if (i < s.length && s[i] == '=')
    {
        i++;
        skipKdlInlineWs(s, i);
        readKdlValue(s, i, dummy);
    }
}

private string readKdlString(string s, ref size_t i) @safe pure
{
    // Raw string `#"..."#`
    if (s[i] == '#')
    {
        size_t hashes = 0;
        while (i < s.length && s[i] == '#') { hashes++; i++; }
        if (i < s.length && s[i] == '"')
        {
            i++;
            const start = i;
            while (i < s.length)
            {
                if (s[i] == '"')
                {
                    size_t endH = 0;
                    size_t j = i + 1;
                    while (j < s.length && s[j] == '#' && endH < hashes) { endH++; j++; }
                    if (endH == hashes)
                    {
                        auto res = s[start .. i];
                        i = j;
                        return res;
                    }
                }
                i++;
            }
            return s[start .. i];
        }
    }
    i++; // "
    string out_;
    while (i < s.length && s[i] != '"')
    {
        if (s[i] == '\\' && i + 1 < s.length)
        {
            i++;
            if (s[i] == 'n') out_ ~= '\n';
            else if (s[i] == 't') out_ ~= '\t';
            else if (s[i] == 'r') out_ ~= '\r';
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

/// Translate KDL UI document into Dew CTFE markup.
string kdlToMarkup(string src) @safe pure
{
    auto node = parseKdl(src);
    return emitMarkup(node);
}

/// CTFE: lower KDL UI document straight to Pure D DSL code.
template importKdl(string src)
{
    enum importKdl = compileMarkup(kdlToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    void saveProfile() @safe {}

    enum kdlSrc = `
        // Root layout with props before child block
        VStack spacing=12 padding=16 background="#0f172a" {
            /- Text "CommentedOut"
            Text "KDL Ready" bold=#true font_size=18
            HStack spacing=8 {
                TextField placeholder="Email"
                CheckBox "Agree" checked=#true
                Button text="Save" on_click="saveProfile"
            }
        }
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importKdl!kdlSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].spacing == 12);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x0f, 0x17, 0x2a, 255));
    bool sawTxt, sawField, sawChk, sawBtn, sawCommented;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.text == "CommentedOut") sawCommented = true;
        if (n.kind == NodeKind.Text && n.text == "KDL Ready" && n.bold && n.fontSize == 18)
            sawTxt = true;
        if (n.kind == NodeKind.TextField && n.placeholder == "Email")
            sawField = true;
        if (n.kind == NodeKind.CheckBox && n.text == "Agree" && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Save")
            sawBtn = true;
    }
    assert(!sawCommented && sawTxt && sawField && sawChk && sawBtn);
}
