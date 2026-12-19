/// Multi-transport Protobuf UI test probe bridge for `dew.App`.
module dew.probe;

import dew.app;
import dew.input;
import dew.inspect;
import dew.node;
import std.conv : to;
import std.string : strip;

public import protorpc.probe : probeAnchor, AssertTestableUi, uiTestProbeEnabled,
    uiRemoteControlEnabled, UiRect, UiNodeSnapshot, UiLayoutIssueMsg, UiSnapshot,
    UiCommandKind, UiCommand, UiCommandResult, ProbePingResponse, AuditLayoutResponse,
    UiProbeService, UiProbeClient;

/// Recursively snapshot a `NodeStore` subtree into Protobuf-serializable `UiNodeSnapshot`.
UiNodeSnapshot snapshotNode(ref NodeStore store, NodeId id, NodeId focused = NodeId.init) @safe
{
    UiNodeSnapshot outNode;
    if (!id.valid || id.index >= store.length)
        return outNode;

    ref Node n = store[id];
    outNode.id = id.index;
    outNode.kind = to!string(n.kind);
    outNode.anchorId = n.anchorId.length ? n.anchorId.idup : (n.focusKey.length ? n.focusKey.idup : "");
    outNode.text = n.text.length ? n.text.idup : "";
    outNode.rect = UiRect(n.x, n.y, n.w, n.h);
    outNode.visible = (n.w > 0 && n.h > 0);
    outNode.focused = (id == focused);
    outNode.checked = n.checked;

    for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        outNode.children ~= snapshotNode(store, c, focused);
    return outNode;
}

/// Convert `dew.inspect.LayoutIssue` entries into Protobuf `UiLayoutIssueMsg`.
UiLayoutIssueMsg[] snapshotLayoutIssues(const(LayoutIssue)[] issues) @safe
{
    UiLayoutIssueMsg[] res;
    res.reserve(issues.length);
    foreach (ref iss; issues)
    {
        UiLayoutIssueMsg m;
        m.kind = to!string(iss.kind);
        m.nodeId = iss.node.index;
        m.nodeKind = to!string(iss.nodeKind);
        m.text = iss.text;
        m.rect = UiRect(iss.x, iss.y, iss.w, iss.h);
        m.overflowPx = iss.overflowPx;
        m.detail = iss.detail;
        res ~= m;
    }
    return res;
}

/// Capture a complete `UiSnapshot` including live `auditLayout` findings from a `dew.App`.
UiSnapshot snapshotDewApp(ref App app, ulong frameSeq = 0, string themeMode = "") @safe
{
    UiSnapshot snap;
    snap.appTitle = app.title;
    snap.appVersion = app.versionLabel.strip;
    snap.themeMode = themeMode;
    snap.viewportW = app.width;
    snap.viewportH = app.height;
    snap.contentScale = app.effectiveScale.x;
    snap.frameSeq = frameSeq;
    snap.root = snapshotNode(app.ui.store, app.root, app.focused);
    snap.issues = snapshotLayoutIssues(auditLayout(app.ui.store, app.root, app.list));
    return snap;
}

/// Locate a node by exact `anchorId`, falling back to `focusKey`.
NodeId findNodeByAnchor(ref NodeStore store, NodeId root, string anchorId) @safe
{
    if (!anchorId.length || !root.valid || root.index >= store.length)
        return NodeId.init;

    NodeId walkExact(NodeId id) @safe
    {
        if (!id.valid || id.index >= store.length)
            return NodeId.init;
        ref Node n = store[id];
        if (n.anchorId == anchorId)
            return id;
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        {
            auto found = walkExact(c);
            if (found.valid)
                return found;
        }
        return NodeId.init;
    }

    auto exact = walkExact(root);
    if (exact.valid)
        return exact;

    NodeId walkFocusKey(NodeId id) @safe
    {
        if (!id.valid || id.index >= store.length)
            return NodeId.init;
        ref Node n = store[id];
        if (n.focusKey == anchorId)
            return id;
        for (auto c = n.firstChild; c.valid; c = store[c].nextSibling)
        {
            auto found = walkFocusKey(c);
            if (found.valid)
                return found;
        }
        return NodeId.init;
    }

    return walkFocusKey(root);
}

private KeyEvent decodeProbeKeyEvent(const UiCommand cmd) @safe pure nothrow
{
    KeyEvent ev;
    ev.key = cmd.text;
    ev.phase = KeyPhase.Down;
    ev.shift = (cmd.modifiers & 1u) != 0;
    ev.ctrl = (cmd.modifiers & 2u) != 0;
    ev.alt = (cmd.modifiers & 4u) != 0;
    ev.meta = (cmd.modifiers & 8u) != 0;
    return ev;
}

/// Dispatch a Protobuf `UiCommand` against a `dew.App` and advance `frameSeq` on accepted actions.
UiCommandResult dispatchDewCommand(ref App app, const UiCommand cmd, ref ulong frameSeq) @safe
{
    UiCommandResult res;

    final switch (cmd.kind)
    {
    case UiCommandKind.clickAnchor:
        auto id = findNodeByAnchor(app.ui.store, app.root, cmd.anchorId);
        if (!id.valid)
        {
            res.accepted = false;
            res.message = "Anchor not found: " ~ cmd.anchorId;
            res.frameSeq = frameSeq;
            return res;
        }
        const n = app.ui.store[id];
        const cx = n.x + n.w * 0.5f;
        const cy = n.y + n.h * 0.5f;
        app.pointer(mouseDown(cx, cy));
        app.pointer(mouseUp(cx, cy));
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "clicked " ~ cmd.anchorId;
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.clickPoint:
        app.pointer(mouseDown(cmd.x, cmd.y));
        app.pointer(mouseUp(cmd.x, cmd.y));
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "clicked point";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.typeText:
        if (cmd.anchorId.length)
        {
            auto id = findNodeByAnchor(app.ui.store, app.root, cmd.anchorId);
            if (!id.valid)
            {
                res.accepted = false;
                res.message = "Anchor not found: " ~ cmd.anchorId;
                res.frameSeq = frameSeq;
                return res;
            }
            const n = app.ui.store[id];
            const cx = n.x + n.w * 0.5f;
            const cy = n.y + n.h * 0.5f;
            app.pointer(mouseDown(cx, cy));
            app.pointer(mouseUp(cx, cy));
            app.focus(id);
        }
        app.textInput(textInput(cmd.text));
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "typed text";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.pressKey:
        app.key(decodeProbeKeyEvent(cmd));
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "pressed key " ~ cmd.text;
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.setViewport:
        if (cmd.x <= 0 || cmd.y <= 0)
        {
            res.accepted = false;
            res.message = "Viewport dimensions must be positive";
            res.frameSeq = frameSeq;
            return res;
        }
        app.resize(cmd.x, cmd.y);
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "viewport resized";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.requestFrame:
        app.frame();
        frameSeq++;
        res.accepted = true;
        res.message = "frame rendered";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.setTheme:
        res.accepted = false;
        res.message = "setTheme is handled by app kits (e.g. dui.probe)";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.setInspector:
        res.accepted = false;
        res.message = "setInspector is handled by app kits (e.g. dui.probe)";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.navigate:
        res.accepted = false;
        res.message = "navigate is not bound on bare dew.App";
        res.frameSeq = frameSeq;
        return res;

    case UiCommandKind.unspecified:
        res.accepted = false;
        res.message = "Unspecified UiCommandKind";
        res.frameSeq = frameSeq;
        return res;
    }
}

/// Bindable probe adapter wrapping a `dew.App` pointer for `protorpc.probe.UiProbeService`.
struct DewProbeBridge
{
    App* app;
    ulong frameSeq;
    string themeMode;

    UiSnapshot probeSnapshot() @safe
    {
        if (app is null)
            return UiSnapshot.init;
        return snapshotDewApp(*app, frameSeq, themeMode);
    }

    UiCommandResult probeDispatch(const UiCommand cmd) @safe
    {
        if (app is null)
            return UiCommandResult(false, "No dew.App attached", frameSeq);
        return dispatchDewCommand(*app, cmd, frameSeq);
    }

    UiProbeService makeService() @safe
    {
        const title = app !is null ? app.title : "dew";
        const ver = app !is null ? app.versionLabel.strip : "";
        return new UiProbeService(title, ver, &probeSnapshot, &probeDispatch);
    }

    mixin AssertTestableUi!DewProbeBridge;
}

unittest
{
    import dew.dsl;
    import protorpc.envelope : RpcDispatcher;
    import protorpc.router : connect;
    import protorpc.transport : registerMemEndpoint, unregisterMemEndpoint;

    App app;
    app.title = "dew-probe-test";
    beginUi(app.ui);
    scope (exit)
        endUi();

    int clicks = 0;
    string typed;

    auto field = TextField("").anchorId("demo.input").width(180).height(30);
    app.ui.store[field.id].onTextInput = (TextInputEvent ev) @safe { typed ~= ev.text; };

    auto root = VStack(
        Button("Press Me").anchorId("demo.btn").paddingXY(10, 6).onClick(() @safe { clicks++; }),
        Button("Way Too Long For Tiny Width").anchorId("demo.overflow").width(32).height(24),
        field
    ).spacing(8).padding(12).width(320).height(200);
    app.setRoot(root);
    app.resize(320, 200);
    app.frame();

    DewProbeBridge bridge;
    bridge.app = &app;
    bridge.themeMode = "light";

    auto dispatcher = new RpcDispatcher();
    bridge.makeService().bind(dispatcher);

    enum ep = "dew-probe-ut";
    registerMemEndpoint(ep, dispatcher);
    scope (exit)
        unregisterMemEndpoint(ep);

    auto client = new UiProbeClient(connect("mem://" ~ ep));

    ProbePingResponse pingResp;
    assert(client.ping(pingResp).isOk);
    assert(pingResp.appTitle == "dew-probe-test");
    static if (uiTestProbeEnabled)
        assert(pingResp.testProbeEnabled);

    UiSnapshot snap;
    assert(client.getSnapshot(snap).isOk);
    assert(snap.root.children.length == 3);
    assert(snap.root.children[0].anchorId == "demo.btn");
    assert(snap.issues.length >= 1);

    UiCommandResult clickRes;
    assert(client.clickAnchor("demo.btn", clickRes).isOk);
    assert(clickRes.accepted);
    assert(clickRes.frameSeq == 1);
    assert(clicks == 1);

    UiCommandResult typeRes;
    assert(client.typeText("demo.input", "hello", typeRes).isOk);
    assert(typeRes.accepted);
    assert(typed == "hello");

    AuditLayoutResponse auditResp;
    assert(client.auditLayout(auditResp).isOk);
    assert(auditResp.issues.length >= 1);
}
