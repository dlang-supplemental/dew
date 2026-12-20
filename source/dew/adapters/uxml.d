/// Unity UI Toolkit UXML + USS subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.uxml;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a Unity USS stylesheet string into selector rules.
CssRule[] parseUss(string uss) @safe pure
{
    return parseCssRules(uss);
}

/// Parse a Unity UXML document (with optional USS stylesheet) into `AdapterNode`.
AdapterNode parseUxml(string src, string uss = null) @safe pure
{
    auto doc = parseXmlDocument(src, false);
    auto rules = uss.length ? parseCssRules(uss) : null;

    // Unwrap top-level `<ui:UXML>` / `<UXML>` container
    if (stripNs(doc.tag) == "UXML")
    {
        XmlNode[] realKids;
        foreach (ref ch; doc.children)
        {
            const local = stripNs(ch.tag);
            if (!ch.isText && local != "Style" && local != "Template")
                realKids ~= ch;
        }
        if (realKids.length == 1)
            return convertUxmlNode(realKids[0], rules);
        AdapterNode wrap;
        wrap.tag = "VStack";
        foreach (ref rk; realKids)
            wrap.children ~= convertUxmlNode(rk, rules);
        return wrap;
    }
    return convertUxmlNode(doc, rules);
}

private AdapterNode convertUxmlNode(const ref XmlNode x, const(CssRule)[] rules) @safe pure
{
    AdapterNode node;
    const rawLocal = stripNs(x.tag);
    node.tag = mapUxmlTag(rawLocal);

    string inlineStyle;
    foreach (ref a; x.attrs)
    {
        switch (a.name)
        {
        case "name":
            node.idAttr = a.value;
            node.setProp("anchor_id", a.value, true);
            break;
        case "class":
            node.addClasses(a.value);
            break;
        case "style":
            inlineStyle = a.value;
            break;
        case "text":
        case "label":
        case "unity-text":
            node.text = a.value;
            break;
        case "value":
            if (node.tag == "CheckBox")
                node.setProp("checked", toLowerAscii(a.value) == "true" ? "true" : "false", false);
            else
                node.text = a.value;
            break;
        case "placeholder-text":
        case "placeholder":
            node.setProp("placeholder", a.value, true);
            break;
        case "password":
            node.setProp("password", toLowerAscii(a.value) == "true" ? "true" : "false", false);
            break;
        case "multiline":
            node.setProp("multiline", toLowerAscii(a.value) == "true" ? "true" : "false", false);
            break;
        case "tooltip":
            break;
        default:
            break;
        }
    }

    applyCssToAdapterNode(node, rawLocal, rules, inlineStyle.length ? parseCssDecls(inlineStyle) : null);

    foreach (ref ch; x.children)
    {
        if (ch.isText)
            continue;
        const cl = stripNs(ch.tag);
        if (cl == "Style" || cl == "Template")
            continue;
        node.children ~= convertUxmlNode(ch, rules);
    }
    return node;
}

private string stripNs(string tag) @safe pure nothrow
{
    foreach (i, c; tag)
        if (c == ':')
            return tag[i + 1 .. $];
    return tag;
}

private string mapUxmlTag(string local) @safe pure
{
    switch (local)
    {
    case "ScrollView":
        return "ScrollView";
    case "Label":
        return "Text";
    case "Button":
        return "Button";
    case "TextField":
        return "TextField";
    case "Toggle":
        return "CheckBox";
    case "VisualElement":
    case "GroupBox":
    case "Box":
    default:
        return "Container";
    }
}

/// Translate Unity UXML (+ optional USS) into Dew CTFE markup.
string uxmlToMarkup(string src, string uss = null) @safe pure
{
    auto node = parseUxml(src, uss);
    return emitMarkup(node);
}

/// CTFE: lower Unity UXML (+ optional USS) straight to Pure D DSL code.
template importUxml(string src, string uss = null)
{
    enum importUxml = compileMarkup(uxmlToMarkup(src, uss));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    enum uxmlSrc = `
        <ui:UXML xmlns:ui="UnityEngine.UIElements">
            <Style src="panel.uss" />
            <ui:VisualElement name="root" class="panel">
                <ui:Label text="Unity Panel" class="heading" />
                <ui:Toggle label="Enabled" value="true" />
                <ui:Button name="go" text="Go" />
            </ui:VisualElement>
        </ui:UXML>
    `;
    enum ussSrc = `
        .panel { flex-direction: column; padding: 14px; background-color: #0f172a; }
        .heading { font-size: 19px; -unity-font-style: bold; color: #ffffff; }
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importUxml!(uxmlSrc, ussSrc));
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].padding == 14);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x0f, 0x17, 0x2a, 255));
    bool sawLbl, sawToggle, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Unity Panel" && n.bold && n.fontSize == 19)
            sawLbl = true;
        if (n.kind == NodeKind.CheckBox && n.text == "Enabled" && n.checked)
            sawToggle = true;
        if (n.kind == NodeKind.Button && n.text == "Go" && n.anchorId == "go")
            sawBtn = true;
    }
    assert(sawLbl && sawToggle && sawBtn);
}
