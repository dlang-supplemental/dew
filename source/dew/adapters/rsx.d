/// Dioxus RSX / Leptos-style brace tags → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.rsx;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a Dioxus RSX snippet into `AdapterNode`.
AdapterNode parseRsx(string src) @safe pure
{
    size_t i = 0;
    string body_ = src;
    skipRsxWs(src, i);
    const save = i;
    auto kw = readRsxIdent(src, i);
    skipRsxWs(src, i);
    if (kw == "rsx" && i < src.length && src[i] == '!')
    {
        i++;
        skipRsxWs(src, i);
        if (i < src.length && src[i] == '{')
            body_ = scanBalancedBraces(src, i);
    }
    else
        i = save;

    size_t j = 0;
    skipRsxWs(body_, j);
    auto tag = readRsxIdent(body_, j);
    if (!tag.length)
    {
        AdapterNode empty;
        empty.tag = "Container";
        return empty;
    }
    skipRsxWs(body_, j);
    string inner;
    if (j < body_.length && body_[j] == '{')
        inner = scanBalancedBraces(body_, j);
    return parseRsxElement(tag, inner);
}

private AdapterNode parseRsxElement(string rawTag, string body_) @safe pure
{
    AdapterNode node;
    node.tag = mapRsxTag(rawTag);
    applyHeadingDefaults(node, rawTag);
    if (rawTag == "textarea")
        node.setProp("multiline", "true", false);

    string inputType;
    size_t i = 0;
    while (i < body_.length)
    {
        skipRsxWs(body_, i);
        if (i >= body_.length)
            break;
        if (body_[i] == ',')
        {
            i++;
            continue;
        }
        // Bare string literal child: `p { "Hello" }`, `button { "Save" }`
        if (body_[i] == '"')
        {
            auto txt = readRsxQuoted(body_, i);
            if (node.tag == "Text" || node.tag == "Button" || node.tag == "CheckBox")
                node.text = node.text.length ? node.text ~ " " ~ txt : txt;
            else
            {
                AdapterNode tn;
                tn.tag = "Text";
                tn.text = txt;
                node.children ~= tn;
            }
            continue;
        }
        // Inline D splice `{expr}`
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
        auto id = readRsxIdent(body_, i);
        if (!id.length)
        {
            i++;
            continue;
        }
        skipRsxWs(body_, i);
        // Nested child element: `tag { ... }`
        if (i < body_.length && body_[i] == '{')
        {
            auto sub = scanBalancedBraces(body_, i);
            node.children ~= parseRsxElement(id, sub);
            continue;
        }
        // Attribute: `name: value,`
        if (i < body_.length && body_[i] == ':')
        {
            i++;
            skipRsxWs(body_, i);
            string val;
            if (i < body_.length && body_[i] == '"')
            {
                val = readRsxQuoted(body_, i);
            }
            else if (i < body_.length && body_[i] == '{')
            {
                val = scanBalancedBraces(body_, i);
            }
            else
            {
                const vs = i;
                int parens = 0;
                while (i < body_.length)
                {
                    if (body_[i] == '(') parens++;
                    else if (body_[i] == ')' && parens > 0) parens--;
                    else if (body_[i] == ',' && parens == 0) break;
                    else if (body_[i] == '\n' && parens == 0) break;
                    i++;
                }
                val = trimAscii(body_[vs .. i]);
            }
            if (i < body_.length && body_[i] == ',')
                i++;
            if (id == "r#type" || id == "type")
                inputType = toLowerAscii(val);
            else
                applyRsxProp(node, id, val);
            continue;
        }
        if (i == save)
            i++;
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
    return node;
}

private void applyRsxProp(ref AdapterNode node, string name, string val) @safe pure
{
    switch (name)
    {
    case "class":
        // Heuristic: Tailwind-like flex utilities on div
        if (node.tag == "Container")
        {
            if (hasWord(val, "flex-col")) node.tag = "VStack";
            else if (hasWord(val, "flex-row")) node.tag = "HStack";
        }
        node.addClasses(val);
        break;
    case "style":
        auto decls = parseCssDecls(val);
        foreach (ref d; decls)
            applySingleCssDecl(node, d.prop, d.value);
        break;
    case "id":
        node.setProp("anchor_id", val, true);
        break;
    case "text":
    case "value":
        node.text = val;
        break;
    case "placeholder":
        node.setProp("placeholder", val, true);
        break;
    case "checked":
        node.setProp("checked", toLowerAscii(val) == "true" ? "true" : "false", false);
        break;
    case "onclick":
    case "on_click":
        auto fn = extractCallbackIdent(val);
        if (fn.length)
            node.setProp("on_click", fn, false, false, true);
        break;
    default:
        applySingleCssDecl(node, name, val);
        break;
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

private string mapRsxTag(string tag) @safe pure
{
    switch (tag)
    {
    case "VStack":
    case "Column":
        return "VStack";
    case "HStack":
    case "Row":
        return "HStack";
    case "FlowBox":
        return "FlowBox";
    case "ScrollView":
        return "ScrollView";
    case "Canvas":
        return "Canvas";
    case "Spacer":
        return "Spacer";
    case "p":
    case "span":
    case "label":
    case "h1":
    case "h2":
    case "h3":
    case "h4":
    case "h5":
    case "h6":
    case "Text":
        return "Text";
    case "button":
    case "Button":
        return "Button";
    case "input":
    case "textarea":
    case "TextField":
        return "TextField";
    case "CheckBox":
        return "CheckBox";
    case "div":
    case "section":
    case "main":
    case "header":
    case "footer":
    case "article":
    case "nav":
    case "Container":
    default:
        return "Container";
    }
}

private bool hasWord(string s, string w) @safe @nogc pure nothrow
{
    size_t i = 0;
    while (i < s.length)
    {
        while (i < s.length && isWs(s[i])) i++;
        const start = i;
        while (i < s.length && !isWs(s[i])) i++;
        if (s[start .. i] == w)
            return true;
    }
    return false;
}

private void skipRsxWs(string s, ref size_t i) @safe pure nothrow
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

private string readRsxIdent(string s, ref size_t i) @safe pure nothrow
{
    const start = i;
    if (i >= s.length || !isIdentStart(s[i]))
        return null;
    i++;
    while (i < s.length && (isIdentChar(s[i]) || s[i] == '_' || s[i] == '#'))
        i++;
    return s[start .. i];
}

private string readRsxQuoted(string s, ref size_t i) @safe pure
{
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

/// Translate Dioxus RSX into Dew CTFE markup.
string rsxToMarkup(string src) @safe pure
{
    auto node = parseRsx(src);
    return emitMarkup(node);
}

/// CTFE: lower Dioxus RSX subset straight to Pure D DSL code.
template importRsx(string src)
{
    enum importRsx = compileMarkup(rsxToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.dsl;
    import dew.node : NodeKind;

    void onSave() @safe {}

    enum rsxSrc = `
        rsx! {
            div {
                flex_direction: "column",
                gap: "8px",
                padding: "12px",
                h2 { "Dioxus Panel" }
                input { r#type: "password", placeholder: "Secret" }
                input { r#type: "checkbox", checked: true }
                button { onclick: move |_| onSave(), "Save" }
            }
        }
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importRsx!rsxSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(400, 300);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].spacing == 8);
    bool sawH2, sawPwd, sawChk, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Dioxus Panel" && n.bold && n.fontSize == 20)
            sawH2 = true;
        if (n.kind == NodeKind.TextField && n.password && n.placeholder == "Secret")
            sawPwd = true;
        if (n.kind == NodeKind.CheckBox && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Save")
            sawBtn = true;
    }
    assert(sawH2 && sawPwd && sawChk && sawBtn);
}
