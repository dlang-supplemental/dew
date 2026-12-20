/// Enaml indentation-sensitive declarative UI → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.enaml;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse an Enaml snippet into `AdapterNode`.
AdapterNode parseEnaml(string src) @safe pure
{
    struct StackEntry
    {
        int indent;
        AdapterNode node;
    }

    StackEntry[] stack;
    AdapterNode root;
    bool hasRoot;

    void flushTo(int indent) @safe pure
    {
        while (stack.length > 0 && stack[$ - 1].indent >= indent)
        {
            auto top = stack[$ - 1].node;
            stack.length--;
            if (stack.length > 0)
                stack[$ - 1].node.children ~= top;
            else if (!hasRoot)
            {
                root = top;
                hasRoot = true;
            }
        }
    }

    size_t pos = 0;
    while (pos < src.length)
    {
        size_t lineEnd = pos;
        while (lineEnd < src.length && src[lineEnd] != '\n')
            lineEnd++;
        auto rawLine = src[pos .. lineEnd];
        if (rawLine.length && rawLine[$ - 1] == '\r')
            rawLine = rawLine[0 .. $ - 1];
        pos = lineEnd < src.length ? lineEnd + 1 : lineEnd;

        int indent = 0;
        size_t k = 0;
        while (k < rawLine.length && (rawLine[k] == ' ' || rawLine[k] == '\t'))
        {
            indent += (rawLine[k] == '\t') ? 4 : 1;
            k++;
        }
        auto line = trimAscii(rawLine[k .. $]);
        if (!line.length || line[0] == '#')
            continue;
        if (startsWithWord(line, "from ") || startsWithWord(line, "import ")
            || startsWithWord(line, "attr ") || startsWithWord(line, "alias "))
            continue;

        // `enamldef Name(Base):`
        if (startsWithWord(line, "enamldef "))
        {
            flushTo(indent);
            auto rest = trimAscii(line[9 .. $]);
            auto baseTag = "VStack";
            auto paren = findCharIdx(rest, '(');
            auto closeParen = findCharIdx(rest, ')');
            auto name = paren >= 0 ? trimAscii(rest[0 .. paren]) : trimAscii(rest);
            if (name.length && name[$ - 1] == ':')
                name = trimAscii(name[0 .. $ - 1]);
            if (paren >= 0 && closeParen > paren)
                baseTag = mapEnamlTag(trimAscii(rest[paren + 1 .. closeParen]));
            AdapterNode defNode;
            defNode.tag = baseTag;
            if (name.length)
                defNode.setProp("anchor_id", name, true);
            stack ~= StackEntry(indent, defNode);
            continue;
        }

        // Widget declaration: `Label:` or `PushButton btn:`
        if (line[$ - 1] == ':')
        {
            auto head = trimAscii(line[0 .. $ - 1]);
            auto parts = splitWs(head);
            if (parts.length >= 1)
            {
                auto tagRaw = parts[0];
                // Ignore `constraints = [...]` or non-widget blocks
                if (isIdentStart(tagRaw[0]))
                {
                    flushTo(indent);
                    AdapterNode n;
                    n.tag = mapEnamlTag(tagRaw);
                    if (tagRaw == "MultilineField")
                        n.setProp("multiline", "true", false);
                    if (parts.length >= 2)
                        n.setProp("anchor_id", parts[1], true);
                    stack ~= StackEntry(indent, n);
                    continue;
                }
            }
        }

        // Property or event on current top widget
        if (stack.length == 0)
            continue;
        // Event: `clicked :: handler()`
        const doubleColon = findSeqIdx(line, "::");
        if (doubleColon > 0)
        {
            auto ev = trimAscii(line[0 .. doubleColon]);
            auto rhs = trimAscii(line[doubleColon + 2 .. $]);
            if (ev == "clicked")
            {
                auto fn = extractCallbackIdent(rhs);
                if (fn.length)
                    stack[$ - 1].node.setProp("on_click", fn, false, false, true);
            }
            continue;
        }
        // `constraints = [hbox(...)]` layout hint
        if (startsWithWord(line, "constraints"))
        {
            if (findSeqIdx(line, "hbox(") >= 0 && stack[$ - 1].node.tag == "VStack")
                stack[$ - 1].node.tag = "HStack";
            continue;
        }
        // Binding: `prop = val`, `prop << val`, `prop := val`
        size_t opPos = size_t.max;
        size_t opLen = 1;
        for (size_t c = 0; c < line.length; c++)
        {
            if (c + 1 < line.length && ((line[c] == '<' && line[c + 1] == '<')
                || (line[c] == ':' && line[c + 1] == '=')))
            {
                opPos = c;
                opLen = 2;
                break;
            }
            if (line[c] == '=' && (c + 1 >= line.length || line[c + 1] != '='))
            {
                opPos = c;
                opLen = 1;
                break;
            }
        }
        if (opPos != size_t.max && opPos > 0)
        {
            auto prop = trimAscii(line[0 .. opPos]);
            auto val = trimAscii(line[opPos + opLen .. $]);
            applyEnamlProp(stack[$ - 1].node, prop, val);
        }
    }

    flushTo(-1);
    if (!hasRoot)
        root.tag = "Container";
    return root;
}

private void applyEnamlProp(ref AdapterNode node, string name, string val) @safe pure
{
    auto clean = stripQuotes(val);
    switch (name)
    {
    case "name":
        node.setProp("anchor_id", clean, true);
        break;
    case "text":
        node.text = clean;
        break;
    case "placeholder":
        node.setProp("placeholder", clean, true);
        break;
    case "checked":
        node.setProp("checked", toLowerAscii(clean) == "true" ? "true" : "false", false);
        break;
    case "echo_mode":
        if (toLowerAscii(clean) == "password")
            node.setProp("password", "true", false);
        break;
    case "background":
        auto hex = normalizeColorToHex(clean);
        if (hex.length)
            node.setProp("background", hex, false);
        break;
    case "foreground":
    case "color":
        auto hex = normalizeColorToHex(clean);
        if (hex.length)
            node.setProp("color", hex, false);
        break;
    case "padding":
        node.setProp("padding", stripUnitForScalar(clean), false);
        break;
    case "spacing":
        node.setProp("spacing", stripUnitForScalar(clean), false);
        break;
    case "font":
        // e.g. 'bold 16px sans-serif'
        auto toks = splitWs(clean);
        string fam;
        foreach (tok; toks)
        {
            auto lt = toLowerAscii(tok);
            if (lt == "bold")
                node.setProp("bold", "true", false);
            else if (tok.length && tok[0] >= '0' && tok[0] <= '9')
                node.setProp("font_size", stripUnitForScalar(tok), false);
            else if (lt != "italic" && lt != "normal")
                fam = fam.length ? fam ~ " " ~ tok : tok;
        }
        if (fam.length)
            node.setProp("font_family", fam, true);
        break;
    case "minimum_size":
        // e.g. (200, 40)
        if (val.length >= 2 && val[0] == '(' && val[$ - 1] == ')')
        {
            auto parts = splitChar(val[1 .. $ - 1], ',');
            if (parts.length >= 1)
                node.setProp("min_width", normalizeCssLength(parts[0]), false);
            if (parts.length >= 2)
                node.setProp("min_height", normalizeCssLength(parts[1]), false);
        }
        break;
    case "hug_width":
    case "hug_height":
        break;
    default:
        break;
    }
}

private string mapEnamlTag(string tag) @safe pure
{
    switch (tag)
    {
    case "Window":
    case "MainWindow":
    case "Container":
    case "VBox":
        return "VStack";
    case "HBox":
        return "HStack";
    case "ScrollArea":
        return "ScrollView";
    case "Label":
        return "Text";
    case "PushButton":
    case "ToolButton":
        return "Button";
    case "Field":
    case "MultilineField":
        return "TextField";
    case "CheckBox":
        return "CheckBox";
    case "Spacer":
        return "Spacer";
    default:
        return tag;
    }
}

private bool startsWithWord(string s, string p) @safe @nogc pure nothrow
{
    return s.length >= p.length && s[0 .. p.length] == p;
}

private sizediff_t findCharIdx(string s, char ch) @safe @nogc pure nothrow
{
    foreach (i, c; s)
        if (c == ch)
            return cast(sizediff_t) i;
    return -1;
}

private sizediff_t findSeqIdx(string s, string needle) @safe @nogc pure nothrow
{
    if (!needle.length || needle.length > s.length)
        return -1;
    foreach (i; 0 .. s.length - needle.length + 1)
        if (s[i .. i + needle.length] == needle)
            return cast(sizediff_t) i;
    return -1;
}

/// Translate Enaml markup into Dew CTFE markup.
string enamlToMarkup(string src) @safe pure
{
    auto node = parseEnaml(src);
    return emitMarkup(node);
}

/// CTFE: lower Enaml subset straight to Pure D DSL code.
template importEnaml(string src)
{
    enum importEnaml = compileMarkup(enamlToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.dsl;
    import dew.node : NodeKind;

    void onSubmit() @safe {}

    enum enamlSrc = `
from enaml.widgets.api import Window, Container, Label, Field, PushButton

enamldef Main(Window):
    padding = 12
    spacing = 8
    Label:
        text = "Enaml Form"
        font = 'bold 18px Inter'
    Field:
        placeholder = "Enter token"
        echo_mode = 'password'
    CheckBox:
        text = "Remember"
        checked = True
    PushButton:
        text = "Submit"
        clicked :: onSubmit()
`;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importEnaml!enamlSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(400, 300);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].padding == 12);
    bool sawLbl, sawPwd, sawChk, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Enaml Form" && n.bold && n.fontSize == 18)
            sawLbl = true;
        if (n.kind == NodeKind.TextField && n.placeholder == "Enter token" && n.password)
            sawPwd = true;
        if (n.kind == NodeKind.CheckBox && n.text == "Remember" && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Submit")
            sawBtn = true;
    }
    assert(sawLbl && sawPwd && sawChk && sawBtn);
}
