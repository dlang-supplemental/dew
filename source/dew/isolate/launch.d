/// Process roles for the thin window host and the renderer.
module dew.isolate.launch;

import dew.isolate.frame;

enum IsolateRole : ubyte
{
    standalone,
    host,
    renderer,
}

struct IsolateLaunch
{
    IsolateRole role = IsolateRole.standalone;
    string ipcName;
    string title = "dew";
    uint width = 1280;
    uint height = 820;
    bool hideRendererWindow = true;
}

IsolateLaunch parseIsolateLaunch(string[] args) @safe
{
    IsolateLaunch launch;
    foreach (i, arg; args)
    {
        if (arg == "--dew-role=host")
            launch.role = IsolateRole.host;
        else if (arg == "--dew-role=renderer")
            launch.role = IsolateRole.renderer;
        else if (arg.length > 10 && arg[0 .. 10] == "--dew-ipc=")
            launch.ipcName = arg[10 .. $];
        else if (arg.length > 12 && arg[0 .. 12] == "--dew-title=")
            launch.title = arg[12 .. $];
    }
    if (launch.ipcName.length == 0)
        launch.ipcName = "Local\\dew-isolate-default";
    return launch;
}

bool isolateHeadlessArg(string[] args) @safe
{
    foreach (arg; args)
    {
        if (arg == "--self-test" || arg == "--headless-test" || arg == "--headless"
            || arg == "--probe-test" || arg == "--version" || arg == "-V"
            || arg == "--bench" || arg == "--dump-tree" || arg == "--test-interactions")
            return true;
    }
    return false;
}

/// True when this process should own the visible HWND and spawn the renderer.
bool shouldRunWindowHost(string[] args) @safe
{
    auto launch = parseIsolateLaunch(args);
    if (launch.role == IsolateRole.renderer)
        return false;
    if (launch.role == IsolateRole.host)
        return true;
    if (isolateHeadlessArg(args))
        return false;
    version (Windows)
        return true;
    else
        return false;
}

version (Windows)
{
    import core.sys.windows.windows;
    import dew.isolate.host : runIsolateHost;
    import std.process : thisProcessID;
    import std.conv : to;

    /// If this process is the host, run the thin window loop and return its exit code.
    /// The renderer process returns `int.min` so the caller continues into the app.
    int maybeRunWindowHost(string[] args, string title, uint width, uint height)
    {
        auto launch = parseIsolateLaunch(args);
        launch.title = title;
        launch.width = width;
        launch.height = height;
        if (launch.role == IsolateRole.renderer)
        {
            if (launch.ipcName == "Local\\dew-isolate-default")
                launch.ipcName = "Local\\dew-isolate-" ~ to!string(thisProcessID);
            setActiveIsolateLaunch(launch);
            return int.min;
        }
        if (!shouldRunWindowHost(args) && launch.role != IsolateRole.host)
            return int.min;
        if (launch.ipcName == "Local\\dew-isolate-default")
            launch.ipcName = "Local\\dew-isolate-" ~ to!string(thisProcessID);
        setActiveIsolateLaunch(launch);
        return runIsolateHost(launch, args);
    }
}
else
{
    int maybeRunWindowHost(string[] args, string title, uint width, uint height)
    {
        cast(void) args;
        cast(void) title;
        cast(void) width;
        cast(void) height;
        return int.min;
    }
}

private IsolateLaunch gLaunch;
private bool gLaunchSet;

void setActiveIsolateLaunch(IsolateLaunch launch) @safe
{
    gLaunch = launch;
    gLaunchSet = true;
}

IsolateLaunch activeIsolateLaunch() @safe
{
    return gLaunch;
}

bool isolateRendererActive() @safe
{
    return gLaunchSet && gLaunch.role == IsolateRole.renderer;
}

bool isolateHostActive() @safe
{
    return gLaunchSet && gLaunch.role == IsolateRole.host;
}
