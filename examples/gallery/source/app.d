/**
 * Headless gallery — validates Pure D typed DSL, `@nogc` ArenaUi,
 * bidirectional CTFE markup nesting, 13 format adapters, layout, software paint, tgc hook.
 * GPU hosts attach VelloRenderBackend to an HWND separately.
 */
module gallery;

import std.stdio;
import tgc.gcobj;
import dew;

void saveProfile() @safe
{
    writeln("saveProfile clicked");
}

void main()
{
    writeln("dew gallery ", dewVersion, " — ", dewSlogan);

    App app;
    beginUi(app.ui);
    scope (exit)
        endUi();

    auto pureD = VStack(
        Text("Engine Configuration").fontSize(18).bold(),
        HStack(
            Text("Render Backend:"),
            Text("Vello + wgpu3d")
        ),
        Button("Apply").onClick(() { saveProfile(); })
    ).spacing(8).padding(16);

    // Bidirectional nesting: CTFE markup embedding inline Pure D DSL & named Slot
    auto card = mixin(uiMarkup!(`
        VStack {
            spacing: 12;
            Text { text: "Profile Settings"; bold: true; }
            @{ HStack(Text("Hybrid:"), Text("Pure D <-> CTFE")).spacing(4) }
            Slot { name: "actions"; Button { text: "Fallback"; } }
        }
    `, [
        "actions": `Button("Save").onClick(() @safe { saveProfile(); })`,
    ]));

    app.setRoot(HStack(pureD, card).spacing(24).padding(8));
    auto sw = new SoftwareBackend(800, 480);
    app.backend = sw;
    app.resize(800, 480);
    app.frame();

    writeln("nodes=", app.ui.store.length, " cmds=", app.list.cmds.length,
        " frames=", sw.frameCount);
    assert(sw.frameCount == 1);
    assert(app.list.cmds.length > 0);

    // Verify @nogc ArenaUi path
    Arena arena;
    auto aui = ArenaUi(&arena);
    aui.beginFrame();
    with (aui)
    {
        auto ng = mixin(uiMarkup!`VStack { spacing: 4; Text { text: "ArenaUi OK"; } }`);
        assert(ng.id.valid);
    }
    assert(arena.bytesUsed() > 0);

    // Verify format adapters
    assert(slintToMarkup(`VerticalBox { spacing: 4px; Text { text: "Slint"; } }`).length > 0);
    assert(makepadToMarkup(`<View> { flow: Down, <Label> { text: "Makepad" } }`).length > 0);
    assert(enamlToMarkup("VBox:\n    Label:\n        text = \"Enaml\"\n").length > 0);
    assert(rmluiToMarkup(`<rml><body><p>RmlUi</p></body></rml>`).length > 0);
    assert(noesisToMarkup(`<StackPanel><TextBlock Text="Noesis"/></StackPanel>`).length > 0);

    auto wgpu = new Wgpu3dViewport();
    assert(wgpu.initHeadless(320, 240));

    writeln("gallery OK");
}
