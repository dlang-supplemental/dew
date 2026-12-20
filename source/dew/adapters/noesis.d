/// NoesisGUI / WPF XAML subset → Dew IR / CTFE markup / Pure D DSL.
module dew.adapters.noesis;

import dew.adapters.common;
import dew.markup.ctfe;

/// Parse a NoesisGUI / WPF XAML snippet into `AdapterNode`.
AdapterNode parseNoesis(string src) @safe pure
{
    auto doc = parseXmlDocument(src, false);
    const rootLocal = stripNs(doc.tag);
    // Unwrap `<UserControl>`, `<Window>`, `<Page>`, `<ResourceDictionary>`
    if (rootLocal == "UserControl" || rootLocal == "Window" || rootLocal == "Page")
    {
        foreach (ref ch; doc.children)
        {
            if (ch.isText)
                continue;
            const cl = stripNs(ch.tag);
            if (isResourceTag(cl))
                continue;
            return convertXamlNode(ch);
        }
    }
    return convertXamlNode(doc);
}

private AdapterNode convertXamlNode(const ref XmlNode x) @safe pure
{
    AdapterNode node;
    const rawLocal = stripNs(x.tag);
    node.tag = mapXamlTag(rawLocal);
    if (rawLocal == "PasswordBox")
        node.setProp("password", "true", false);

    foreach (ref a; x.attrs)
    {
        const an = stripNs(a.name);
        switch (an)
        {
        case "Name":
            node.setProp("anchor_id", a.value, true);
            break;
        case "Orientation":
            if (node.tag == "VStack" || node.tag == "HStack")
                node.tag = toLowerAscii(a.value) == "horizontal" ? "HStack" : "VStack";
            break;
        case "Text":
        case "Content":
            node.text = a.value;
            break;
        case "Width":
            node.setProp("width", mapXamlLength(a.value), false);
            break;
        case "Height":
            node.setProp("height", mapXamlLength(a.value), false);
            break;
        case "MinWidth":
            node.setProp("min_width", mapXamlLength(a.value), false);
            break;
        case "MinHeight":
            node.setProp("min_height", mapXamlLength(a.value), false);
            break;
        case "Spacing":
            node.setProp("spacing", stripUnitForScalar(a.value), false);
            break;
        case "Padding":
        case "Margin":
            applyThickness(node, a.value);
            break;
        case "Background":
            auto hex = argbHexToRgbaHex(a.value);
            if (hex.length)
                node.setProp("background", hex, false);
            break;
        case "Foreground":
            auto hex = argbHexToRgbaHex(a.value);
            if (hex.length)
                node.setProp("color", hex, false);
            break;
        case "FontSize":
            node.setProp("font_size", stripUnitForScalar(a.value), false);
            break;
        case "FontWeight":
            auto lw = toLowerAscii(a.value);
            node.setProp("bold", (lw == "bold" || lw == "semibold" || lw == "demibold" || lw == "extrabold")
                ? "true" : "false", false);
            break;
        case "FontFamily":
            node.setProp("font_family", a.value, true);
            break;
        case "TextWrapping":
            auto lw = toLowerAscii(a.value);
            node.setProp("wrap", (lw == "wrap" || lw == "wrapwithoverflow") ? "true" : "false", false);
            break;
        case "IsChecked":
            node.setProp("checked", toLowerAscii(a.value) == "true" ? "true" : "false", false);
            break;
        case "AcceptsReturn":
            node.setProp("multiline", toLowerAscii(a.value) == "true" ? "true" : "false", false);
            break;
        case "HorizontalAlignment":
            auto ha = toLowerAscii(a.value);
            if (ha == "stretch") node.setProp("align_items", "stretch", false);
            else if (ha == "center") node.setProp("align_items", "center", false);
            else if (ha == "right") node.setProp("align_items", "end", false);
            else node.setProp("align_items", "start", false);
            break;
        case "VerticalAlignment":
            auto va = toLowerAscii(a.value);
            if (va == "center") node.setProp("justify_content", "center", false);
            else if (va == "bottom") node.setProp("justify_content", "end", false);
            else node.setProp("justify_content", "start", false);
            break;
        case "Click":
            auto fn = extractCallbackIdent(a.value);
            if (fn.length)
                node.setProp("on_click", fn, false, false, true);
            break;
        default:
            break;
        }
    }

    foreach (ref ch; x.children)
    {
        if (ch.isText)
        {
            if (node.tag == "Text" || node.tag == "Button" || node.tag == "CheckBox")
                node.text = node.text.length ? node.text ~ " " ~ ch.text : ch.text;
            continue;
        }
        const cl = stripNs(ch.tag);
        if (isResourceTag(cl))
            continue;
        node.children ~= convertXamlNode(ch);
    }
    return node;
}

private void applyThickness(ref AdapterNode node, string val) @safe pure
{
    auto parts = splitChar(val, ',');
    if (parts.length == 1)
    {
        node.setProp("padding", stripUnitForScalar(parts[0]), false);
    }
    else if (parts.length == 2)
    {
        node.setProp("padding_x", stripUnitForScalar(parts[0]), false);
        node.setProp("padding_y", stripUnitForScalar(parts[1]), false);
    }
    else if (parts.length >= 4)
    {
        node.setProp("padding_x", stripUnitForScalar(parts[0]), false);
        node.setProp("padding_y", stripUnitForScalar(parts[1]), false);
    }
}

private string mapXamlLength(string val) @safe pure
{
    auto t = toLowerAscii(trimAscii(val));
    if (t == "auto" || t == "*")
        return "auto";
    return normalizeCssLength(val);
}

private string mapXamlTag(string local) @safe pure
{
    switch (local)
    {
    case "StackPanel":
        return "VStack";
    case "WrapPanel":
        return "FlowBox";
    case "ScrollViewer":
        return "ScrollView";
    case "Canvas":
        return "Canvas";
    case "TextBlock":
    case "Label":
        return "Text";
    case "Button":
    case "RepeatButton":
        return "Button";
    case "TextBox":
    case "PasswordBox":
        return "TextField";
    case "CheckBox":
    case "RadioButton":
        return "CheckBox";
    case "Grid":
    case "DockPanel":
    case "Border":
    case "UniformGrid":
    default:
        return "Container";
    }
}

private bool isResourceTag(string local) @safe pure nothrow
{
    if (local == "Style" || local == "ControlTemplate" || local == "DataTemplate"
        || local == "ResourceDictionary")
        return true;
    // Property elements like `Window.Resources`
    foreach (i, c; local)
        if (c == '.')
            return true;
    return false;
}

private string stripNs(string name) @safe pure nothrow
{
    foreach (i, c; name)
        if (c == ':')
            return name[i + 1 .. $];
    return name;
}

/// Translate NoesisGUI / WPF XAML into Dew CTFE markup.
string noesisToMarkup(string src) @safe pure
{
    auto node = parseNoesis(src);
    return emitMarkup(node);
}

/// CTFE: lower NoesisGUI / WPF XAML subset straight to Pure D DSL code.
template importNoesis(string src)
{
    enum importNoesis = compileMarkup(noesisToMarkup(src));
}

unittest
{
    import dew.app : App;
    import dew.backend.software : SoftwareBackend;
    import dew.display_list : ColorRgba;
    import dew.dsl;
    import dew.node : NodeKind;

    void onApply() @safe {}

    enum xamlSrc = `
        <UserControl xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                     xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
            <UserControl.Resources>
                <Style TargetType="Button" />
            </UserControl.Resources>
            <StackPanel Orientation="Vertical" Spacing="8" Margin="12,8" Background="#FF0F172A">
                <TextBlock Text="Noesis Ready" FontSize="18" FontWeight="Bold" Foreground="#FFFFFFFF" />
                <StackPanel Orientation="Horizontal" Spacing="6">
                    <CheckBox Content="Sync" IsChecked="True" />
                    <Button x:Name="applyBtn" Content="Apply" Click="onApply" />
                </StackPanel>
            </StackPanel>
        </UserControl>
    `;
    App app;
    beginUi(app.ui);
    scope (exit) endUi();
    auto root = mixin(importNoesis!xamlSrc);
    app.setRoot(root);
    app.backend = new SoftwareBackend(480, 320);
    app.frame();

    assert(app.ui.store[root.id].kind == NodeKind.VStack);
    assert(app.ui.store[root.id].paddingX == 12);
    assert(app.ui.store[root.id].paddingY == 8);
    assert(app.ui.store[root.id].bgColor == ColorRgba(0x0f, 0x17, 0x2a, 255));
    bool sawTxt, sawRow, sawChk, sawBtn;
    foreach (ref n; app.ui.store.nodes)
    {
        if (n.kind == NodeKind.Text && n.text == "Noesis Ready" && n.bold && n.fontSize == 18)
            sawTxt = true;
        if (n.kind == NodeKind.HStack && n.spacing == 6)
            sawRow = true;
        if (n.kind == NodeKind.CheckBox && n.text == "Sync" && n.checked)
            sawChk = true;
        if (n.kind == NodeKind.Button && n.text == "Apply" && n.anchorId == "applyBtn")
            sawBtn = true;
    }
    assert(sawTxt && sawRow && sawChk && sawBtn);
}
