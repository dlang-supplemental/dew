/// Runtime A2UI JSON surface/component/data-model interpreter with responsive `dew.style` support.
module dew.a2ui;

import dew.dsl;
import dew.node;
import dew.responsive;
import dew.style;
import dew.units;
import std.json;
import std.string : indexOf;

struct A2UiComponent
{
    string id;
    string type; /// Column, Row, FlowBox, Card, Text, Button, TextField, CheckBox
    string styleClass;
    string text;
    string placeholder;
    string actionId;
    bool checked;
    bool wrap;
    string[] children;
}

struct A2UiSurface
{
    string surfaceId;
    string rootId;
    A2UiComponent[string] components;
    string[string] dataModel;
}

/// Parse an A2UI-style JSON surface definition into `A2UiSurface`.
/// Supports either flat `{ surfaceId, root, components: [...], dataModel: {...} }`
/// or nested tree `{ id, type, children: [...] }`.
A2UiSurface parseA2UiJson(string jsonText) @trusted
{
    A2UiSurface surf;
    auto root = parseJSON(jsonText);
    if (root.type != JSONType.object)
        return surf;

    if (auto p = "surfaceId" in root.object)
        if (p.type == JSONType.string)
            surf.surfaceId = p.str;

    if (auto dm = "dataModel" in root.object)
    {
        if (dm.type == JSONType.object)
        {
            foreach (k, v; dm.object)
            {
                if (v.type == JSONType.string)
                    surf.dataModel[k] = v.str;
                else
                    surf.dataModel[k] = v.toString();
            }
        }
    }

    if (auto comps = "components" in root.object)
    {
        if (comps.type == JSONType.array)
        {
            foreach (item; comps.array)
            {
                if (item.type != JSONType.object)
                    continue;
                auto c = parseComponentObj(item, surf);
                if (c.id.length)
                    surf.components[c.id] = c;
            }
        }
        if (auto rid = "root" in root.object)
            if (rid.type == JSONType.string)
                surf.rootId = rid.str;
    }
    else if ("type" in root.object)
    {
        auto c = parseComponentObj(root, surf);
        if (!c.id.length)
            c.id = "root";
        surf.components[c.id] = c;
        surf.rootId = c.id;
    }

    return surf;
}

private A2UiComponent parseComponentObj(JSONValue obj, ref A2UiSurface surf) @trusted
{
    A2UiComponent c;
    if (auto p = "id" in obj.object)
        if (p.type == JSONType.string) c.id = p.str;
    if (auto p = "type" in obj.object)
        if (p.type == JSONType.string) c.type = p.str;
    if (auto p = "styleClass" in obj.object)
        if (p.type == JSONType.string) c.styleClass = p.str;
    if (auto p = "class" in obj.object)
        if (p.type == JSONType.string && !c.styleClass.length) c.styleClass = p.str;
    if (auto p = "text" in obj.object)
        if (p.type == JSONType.string) c.text = p.str;
    if (auto p = "label" in obj.object)
        if (p.type == JSONType.string && !c.text.length) c.text = p.str;
    if (auto p = "placeholder" in obj.object)
        if (p.type == JSONType.string) c.placeholder = p.str;
    if (auto p = "action" in obj.object)
        if (p.type == JSONType.string) c.actionId = p.str;
    if (auto p = "checked" in obj.object)
        c.checked = (p.type == JSONType.true_);
    if (auto p = "wrap" in obj.object)
        c.wrap = (p.type == JSONType.true_);

    if (auto kids = "children" in obj.object)
    {
        if (kids.type == JSONType.array)
        {
            foreach (idx, kv; kids.array)
            {
                if (kv.type == JSONType.string)
                {
                    c.children ~= kv.str;
                }
                else if (kv.type == JSONType.object)
                {
                    auto child = parseComponentObj(kv, surf);
                    if (!child.id.length)
                    {
                        import std.conv : to;
                        child.id = (c.id.length ? c.id : "node") ~ "_" ~ to!string(idx);
                    }
                    surf.components[child.id] = child;
                    c.children ~= child.id;
                }
            }
        }
    }
    return c;
}

/// Replace `{{key}}` tokens using `dataModel`.
string interpolateDataModel(string tpl, const(string[string]) dataModel) @safe pure
{
    if (!tpl.length || dataModel is null)
        return tpl;
    string outStr;
    size_t pos = 0;
    while (pos < tpl.length)
    {
        const openRel = tpl[pos .. $].indexOf("{{");
        if (openRel < 0)
        {
            outStr ~= tpl[pos .. $];
            break;
        }
        const openIdx = pos + cast(size_t) openRel;
        outStr ~= tpl[pos .. openIdx];
        const closeRel = tpl[openIdx + 2 .. $].indexOf("}}");
        if (closeRel < 0)
        {
            outStr ~= tpl[openIdx .. $];
            break;
        }
        const key = tpl[openIdx + 2 .. openIdx + 2 + cast(size_t) closeRel];
        if (auto vp = key in dataModel)
            outStr ~= *vp;
        else
            outStr ~= tpl[openIdx .. openIdx + 2 + cast(size_t) closeRel + 2];
        pos = openIdx + 2 + cast(size_t) closeRel + 2;
    }
    return outStr;
}

/// Instantiate a dynamic A2UI surface using responsive `StyleSheet` rules and logical `ViewportMetrics`.
Widget buildA2UiWidget(const A2UiSurface surface, const StyleSheet styles,
    const ViewportMetrics vp, void delegate(string actionId) @safe onAction = null) @safe
{
    if (!surface.rootId.length)
        return Container();
    string[] visiting;
    return buildComp(surface.rootId, surface, styles, vp, onAction, visiting);
}

private Widget buildComp(string id, const ref A2UiSurface surface, const ref StyleSheet styles,
    const ref ViewportMetrics vp, void delegate(string actionId) @safe onAction,
    ref string[] visiting) @safe
{
    auto cp = id in surface.components;
    if (cp is null)
        return Container();
    foreach (v; visiting)
        if (v == id)
            return Container(); // cycle guard
    visiting ~= id;
    scope (exit)
        if (visiting.length) visiting.length--;

    const c = *cp;
    const ResolvedStyle st = c.styleClass.length
        ? styles.resolve(c.styleClass, vp)
        : ResolvedStyle.init;

    Widget[] kids;
    foreach (cid; c.children)
        kids ~= buildComp(cid, surface, styles, vp, onAction, visiting);

    const txt = interpolateDataModel(c.text, surface.dataModel);
    Widget w;
    switch (c.type)
    {
    case "Row":
        w = HStack(kids);
        break;
    case "FlowBox":
        w = FlowBox(kids);
        break;
    case "Card":
        w = VStack(kids).padding(12).spacing(8).width(Length.percent(100));
        break;
    case "Text":
        w = Text(txt).wrap(c.wrap);
        break;
    case "Button":
        {
            const aid = c.actionId;
            w = Button(txt).onClick(() @safe {
                if (onAction !is null && aid.length)
                    onAction(aid);
            });
        }
        break;
    case "TextField":
        w = TextField(txt).placeholder(c.placeholder);
        break;
    case "CheckBox":
        w = CheckBox(txt, c.checked);
        break;
    case "Column":
    default:
        w = (st.hasDirection && st.direction == Axis.Horizontal)
            ? HStack(kids)
            : VStack(kids);
        break;
    }

    if (c.styleClass.length)
        w = w.applyStyle(st);
    return w;
}

unittest
{
    import dew.layout : layoutTree;

    enum css = `
        class "shell" {
            padding 12px;
            spacing 8px;
            width 100%;
            case "mobile" {
                direction column;
                padding 6px;
            }
            case "desktop" {
                direction row;
                padding 16px;
            }
            case "uhd" {
                direction row;
                padding 32px;
                spacing 24px;
            }
        }
    `;
    enum sheet = compileStyleSheet(css);
    enum json = `{
      "surfaceId": "demo",
      "root": "r",
      "dataModel": { "user": "Ryan" },
      "components": [
        { "id": "r", "type": "Column", "styleClass": "shell", "children": ["t1", "b1"] },
        { "id": "t1", "type": "Text", "text": "Hello {{user}}" },
        { "id": "b1", "type": "Button", "text": "Save", "action": "save" }
      ]
    }`;
    auto surf = parseA2UiJson(json);
    assert(surf.rootId == "r");

    UiBuilder ui;
    beginUi(ui);
    scope (exit) endUi();

    // Mobile -> VStack, padding 6
    auto mobVp = ViewportMetrics.fromLogical(390, 844);
    auto mobW = buildA2UiWidget(surf, sheet, mobVp);
    layoutTree(ui.store, mobW.id, 390, 844);
    assert(ui.store[mobW.id].padding == 6f);
    assert(ui.store[mobW.id].kind == NodeKind.VStack);

    // Desktop -> HStack, padding 16
    ui.beginFrame();
    auto dskVp = ViewportMetrics.fromLogical(1280, 720);
    string fired;
    auto dskW = buildA2UiWidget(surf, sheet, dskVp, (string a) @safe { fired = a; });
    layoutTree(ui.store, dskW.id, 1280, 720);
    assert(ui.store[dskW.id].padding == 16f);
    assert(ui.store[dskW.id].kind == NodeKind.HStack);
    bool foundHello;
    foreach (ref n; ui.store.nodes)
        if (n.kind == NodeKind.Text && n.text == "Hello Ryan")
            foundHello = true;
    assert(foundHello);

    // UHD -> HStack, padding 32, spacing 24
    ui.beginFrame();
    auto uhdVp = ViewportMetrics.fromDpi(3840, 2160, 96);
    auto uhdW = buildA2UiWidget(surf, sheet, uhdVp);
    layoutTree(ui.store, uhdW.id, 3840, 2160);
    assert(ui.store[uhdW.id].padding == 32f && ui.store[uhdW.id].spacing == 24f);
}
