/// RmlUi RML + RCSS subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.rmlui;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse an RCSS stylesheet string into selector rules.
CssRule[] parseRcss(string rcss) @safe pure
{
    return parseCssRules(rcss);
}

/// Parse an RmlUi RML document (with embedded `<style>` and optional external RCSS) into `AdapterNode`.
AdapterNode parseRmlui(string rml, string rcss = null) @safe pure
{
    auto doc = parseXmlDocument(rml, false);
    string combinedCss = rcss ? rcss ~ "\n" : "";
    XmlNode bodyNode = doc;
    bool foundBody;

    if (toLowerAscii(doc.tag) == "rml")
    {
        foreach (ref ch; doc.children)
        {
            const lt = toLowerAscii(ch.tag);
            if (lt == "head")
            {
                foreach (ref hch; ch.children)
                {
                    if (toLowerAscii(hch.tag) == "style")
                    {
                        foreach (ref sc; hch.children)
                            if (sc.isText)
                                combinedCss ~= sc.text ~ "\n";
                    }
                }
            }
            else if (lt == "body")
            {
                bodyNode = ch;
                foundBody = true;
            }
        }
        if (!foundBody && doc.children.length)
            bodyNode = doc.children[0];
    }

    auto rules = parseCssRules(combinedCss);
    return convertRmlNode(bodyNode, rules);
}

private AdapterNode convertRmlNode(const ref XmlNode x, const(CssRule)[] rules) @safe pure
{
    AdapterNode node;
    if (x.isText)
    {
        node.tag = "Text";
        node.text = x.text;
        return node;
    }

    const rawTag = toLowerAscii(x.tag);
    node.tag = mapRmlTag(rawTag);
    if (rawTag == "textarea")
        node.setProp("multiline", "true", false);
    applyHeadingDefaults(node, rawTag);

    string inputType;
    string inlineStyle;
    foreach (ref a; x.attrs)
    {
        const an = toLowerAscii(a.name);
        if (an == "id")
        {
            node.idAttr = a.value;
            node.setProp("anchor_id", a.value, true);
        }
        else if (an == "class")
        {
            node.addClasses(a.value);
        }
        else if (an == "style")
        {
            inlineStyle = a.value;
        }
        else if (an == "type")
        {
            inputType = toLowerAscii(a.value);
        }
        else if (an == "value")
        {
            node.text = a.value;
        }
        else if (an == "placeholder")
        {
            node.setProp("placeholder", a.value, true);
        }
        else if (an == "checked")
        {
            node.setProp("checked", "true", false);
        }
        else if (an == "onclick")
        {
            auto fn = extractCallbackIdent(a.value);
            if (fn.length)
                node.setProp("on_click", fn, false, false, true);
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

    // Apply RCSS rules + inline style
    applyCssToAdapterNode(node, rawTag, rules, inlineStyle.length ? parseCssDecls(inlineStyle) : null);

    foreach (ref ch; x.children)
    {
        const lt = toLowerAscii(ch.tag);
        if (lt == "style" || lt == "script" || lt == "link")
            continue;
        if (ch.isText && (node.tag == "Text" || node.tag == "Button" || node.tag == "CheckBox"))
            node.text = node.text.length ? node.text ~ " " ~ ch.text : ch.text;
        else
            node.children ~= convertRmlNode(ch, rules);
    }
    return node;
}

private void applyHeadingDefaults(ref AdapterNode node, string rawTag) @safe pure
{
    switch (rawTag)
    {
    case "h1": node.setProp("font_size", "24", false); node.setProp("bold", "true", false); break;
    case "h2": node.setProp("font_size", "20", false); node.setProp("bold", "true", false); break;
    case "h3": node.setProp("font_size", "17", false); node.setProp("bold", "true", false); break;
    default: break;
    }
}

private string mapRmlTag(string tag) @safe pure
{
    switch (tag)
    {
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
    case "button":
        return "Button";
    case "input":
    case "textarea":
        return "TextField";
    case "body":
    case "div":
    case "panel":
    case "handle":
    case "tabset":
    default:
        return "Container";
    }
}

/// Translate RmlUi RML (+ optional RCSS) into Dew CTFE markup.
string rmluiToMarkup(string rml, string rcss = null) @safe pure
{
    auto node = parseRmlui(rml, rcss);
    return emitMarkup(node);
}

/// CTFE: lower RmlUi RML (+ optional RCSS) straight to Pure D DSL code.
template importRmlui(string rml, string rcss = null)
{
    enum importRmlui = compileMarkup(rmluiToMarkup(rml, rcss));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    void onPlay() @safe {}

    enum rmlSrc = `
        <rml>
            <head>
                <style>
                    body { flex-direction: column; gap: 10px; padding: 12px; background-color: #111827; }
                    .toolbar { flex-direction: row; gap: 6px; }
                    #play-btn { background-color: #2563eb; }
                </style>
            </head>
            <body>
                <h1>RmlUi HUD</h1>
                <div class="toolbar">
                    <input type="text" placeholder="Nick" />
                    <button id="play-btn" onclick="onPlay()">Play</button>
                </div>
            </body>
        </rml>
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importRmlui!rmlSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].spacing == 10);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x11, 0x18, 0x27, 255));
    bool sawH1, sawToolbar, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "RmlUi HUD" && n.bold && n.fontSize == 24)
            sawH1 = true;
        if (n.kind == NodeKind.HStack && n.spacing == 6)
            sawToolbar = true;
        if (n.kind == NodeKind.Button && n.anchorId == "play-btn" && n.text == "Play")
            sawBtn = true;
    }
    assert(sawH1 && sawToolbar && sawBtn);
}
