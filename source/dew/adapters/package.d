/// Foreign layout adapters → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters;

public import dew.adapters.common;
public import dew.adapters.slint;
public import dew.adapters.qml;
public import dew.adapters.makepad;
public import dew.adapters.enaml;
public import dew.adapters.rsx;
public import dew.adapters.jsx;
public import dew.adapters.rmlui;
public import dew.adapters.uxml;
public import dew.adapters.godot;
public import dew.adapters.noesis;
public import dew.adapters.kdl;
public import dew.adapters.ron;
public import dew.adapters.json;

import dew.dsl : Widget;
import dew.input : ClickHandler;
import dew.markup.ctfe : compileMarkup;

/// All supported native & foreign layout/data formats.
enum AdapterFormat : ubyte
{
    dewMarkup,
    slint,
    qml,
    makepad,
    enaml,
    rsx,
    jsx,
    rmlui,
    uxml,
    godot,
    noesis,
    kdl,
    ron,
    json,
}

/// Parse any supported foreign format into the shared `AdapterNode` IR.
AdapterNode parseAdapterTree(AdapterFormat fmt, string src, string styleSrc = null) @safe pure
{
    final switch (fmt)
    {
    case AdapterFormat.dewMarkup:
        AdapterNode n;
        n.tag = "Container";
        return n;
    case AdapterFormat.slint:
        return parseSlint(src);
    case AdapterFormat.qml:
        return parseQml(src);
    case AdapterFormat.makepad:
        return parseMakepad(src);
    case AdapterFormat.enaml:
        return parseEnaml(src);
    case AdapterFormat.rsx:
        return parseRsx(src);
    case AdapterFormat.jsx:
        return parseJsx(src);
    case AdapterFormat.rmlui:
        return parseRmlui(src, styleSrc);
    case AdapterFormat.uxml:
        return parseUxml(src, styleSrc);
    case AdapterFormat.godot:
        return parseGodot(src);
    case AdapterFormat.noesis:
        return parseNoesis(src);
    case AdapterFormat.kdl:
        return parseKdl(src);
    case AdapterFormat.ron:
        return parseRon(src);
    case AdapterFormat.json:
        return parseJson(src);
    }
}

/// Translate any supported format into canonical Dew CTFE markup.
string translateToMarkup(AdapterFormat fmt, string src, string styleSrc = null) @safe pure
{
    final switch (fmt)
    {
    case AdapterFormat.dewMarkup:
        return src;
    case AdapterFormat.slint:
        return slintToMarkup(src);
    case AdapterFormat.qml:
        return qmlToMarkup(src);
    case AdapterFormat.makepad:
        return makepadToMarkup(src);
    case AdapterFormat.enaml:
        return enamlToMarkup(src);
    case AdapterFormat.rsx:
        return rsxToMarkup(src);
    case AdapterFormat.jsx:
        return jsxToMarkup(src);
    case AdapterFormat.rmlui:
        return rmluiToMarkup(src, styleSrc);
    case AdapterFormat.uxml:
        return uxmlToMarkup(src, styleSrc);
    case AdapterFormat.godot:
        return godotToMarkup(src);
    case AdapterFormat.noesis:
        return noesisToMarkup(src);
    case AdapterFormat.kdl:
        return kdlToMarkup(src);
    case AdapterFormat.ron:
        return ronToMarkup(src);
    case AdapterFormat.json:
        return jsonToMarkup(src);
    }
}

/// Unified CTFE entry point: lower any format straight into Pure D DSL code.
template importUi(AdapterFormat fmt, string src, string styleSrc = null)
{
    enum importUi = compileMarkup(translateToMarkup(fmt, src, styleSrc));
}

/// Runtime entry point: ingest any foreign format into a `Widget` tree using the active `beginUi` builder.
Widget buildFromAdapter(AdapterFormat fmt, string src, string styleSrc = null,
    const(ClickHandler[string]) handlers = null) @safe
{
    auto ir = parseAdapterTree(fmt, src, styleSrc);
    return buildAdapterTree(ir, handlers);
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.dsl;
    import dew.node : NodeKind;

    App app;
    beginUi(app.ui);
    scope (exit) endUi();

    auto w1 = mixin(importUi!(AdapterFormat.qml, `Column { spacing: 4; Text { text: "Q"; } }`));
    auto w2 = mixin(importUi!(AdapterFormat.makepad, `<View> { flow: Down, <Label> { text: "M" } }`));
    auto w3 = mixin(importUi!(AdapterFormat.enaml, "VBox:\n    Label:\n        text = \"E\"\n"));
    auto w4 = mixin(importUi!(AdapterFormat.rmlui, `<rml><body><p>R</p></body></rml>`));
    auto w5 = mixin(importUi!(AdapterFormat.noesis, `<StackPanel><TextBlock Text="N"/></StackPanel>`));
    auto w6 = mixin(importUi!(AdapterFormat.kdl, `VStack { Text "K" }`));
    auto w7 = mixin(importUi!(AdapterFormat.ron, `VStack(children: [Text("O")])`));
    auto w8 = mixin(importUi!(AdapterFormat.json, `{"type":"VStack","children":[{"type":"Text","text":"J"}]}`));

    auto rt = buildFromAdapter(AdapterFormat.json, `{"type":"HStack","children":[{"type":"Text","text":"RT"}]}`);

    app.setRoot(VStack(w1, w2, w3, w4, w5, w6, w7, w8, rt));
    app.backend = new SoftwareBackend(400, 300);
    app.frame();
    assert(app.ui.store.length >= 18);
}
