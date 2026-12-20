<a id="readme-top"></a>
<div align="center">
<a href="https://code.dlang.org/packages/dew"><img src="https://img.shields.io/dub/v/dew.svg?style=for-the-badge" alt="Dub version"></a>
<a href="https://github.com/dlang-supplemental/dew/graphs/contributors"><img src="https://img.shields.io/github/contributors/dlang-supplemental/dew.svg?style=for-the-badge" alt="Contributors"></a>
<a href="https://github.com/dlang-supplemental/dew/network/members"><img src="https://img.shields.io/github/forks/dlang-supplemental/dew.svg?style=for-the-badge" alt="Forks"></a>
<a href="https://github.com/dlang-supplemental/dew/stargazers"><img src="https://img.shields.io/github/stars/dlang-supplemental/dew.svg?style=for-the-badge" alt="Stars"></a>
<a href="https://github.com/dlang-supplemental/dew/issues"><img src="https://img.shields.io/github/issues/dlang-supplemental/dew.svg?style=for-the-badge" alt="Issues"></a>
<a href="https://github.com/dlang-supplemental/dew/blob/main/LICENSE"><img src="https://img.shields.io/github/license/dlang-supplemental/dew.svg?style=for-the-badge" alt="License"></a>
<br />
<h3 align="center">dew</h3>
<p align="center">
<strong>Dew it!</strong> — Modern retained-mode GUI engine for D.<br />
Typed DSL + CTFE markup, flex layout, Vello 2D GPU and wgpu 3D embeds, <code>tgc</code>-friendly.
<br />
<a href="https://github.com/dlang-supplemental/dew/issues">Report Bug</a>
&middot;
<a href="https://github.com/dlang-supplemental/dew/issues">Request Feature</a>
&middot;
<a href="https://dlang-supplemental.github.io/docs/">Explore the docs »</a>
</p>
</div>


Package name on DUB: `dew`. App-kit companion: [`dui`](https://github.com/dlang-supplemental/dui).

**Pointer note:** button `onClick` fires on pointer **Up** (within slop, and not after a drag). Hosts should forward Move/Up/Cancel, not only Down.

## Migration from `rmgui`

The legacy DUB package **`rmgui` was removed** from https://code.dlang.org/[code.dlang.org]. Use **`dew`** only:

```powershell
dub add dew
```

The GitHub repo was renamed to [`dlang-supplemental/dew`](https://github.com/dlang-supplemental/dew) (old `…/rmgui` URLs redirect). Import module `dew`, not `rmgui`.

## About

`dew` is the retained-mode UI *engine*:

* Pure D typed DSL (Compose/SwiftUI-style) backed by `@nogc` arenas (`ArenaUi`) as the canonical AST
* Slint/QML-style CTFE markup (`uiMarkup!`, `uiMarkupStyled!`) with bidirectional Pure D nesting (`@{ ... }` splices and named `Slot` placeholders)
* Translation adapters (`dew.adapters`, `importUi!`, `buildFromAdapter`) for Slint, QML, Makepad, Enaml, Dioxus RSX, JSX/TSX, RmlUi (RML+RCSS), Unity UXML/USS, Godot `.tscn`, NoesisGUI XAML, KDL, RON, and JSON
* Flex layout over contiguous POD nodes / arenas
* **2D GPU:** [`vello-d`](https://code.dlang.org/packages/vello-d) (registry)
* **3D embeds:** [`bindbc-wgpu`](https://code.dlang.org/packages/bindbc-wgpu)
* **`tgc`:** thread-local GC so domain threads do not stop-the-world the UI loop

Higher-level state / app sugar lives in **`dui`** (depends on `dew`).

## Configurations

| Config | Use |
| --- | --- |
| `library` / `headless` | Software paint + stubs; CI (no Rust/MSVC link) |
| `gpu` | Registry `vello-d` + `bindbc-wgpu` for real GPU hosts |

```powershell
dub add dew
dub build -c gpu
dub test -c headless
```

Windowed Vello (GLFW + `VelloRenderBackend`): `examples/vello-window` — needs MSVC `link.exe` and Rust/`cargo` (see that example's README). Headless gallery: `examples/gallery`. `tgc` UI responsiveness stress: `examples/tgc-stress` (see its README for PASS/FAIL threshold).

## Quick start

```d
import dew;

void main()
{
    UiBuilder b;
    beginUi(b);
    scope(exit) endUi();

    auto root = VStack(
        Text("Hello").fontSize(18).bold(),
        Button("OK").onClick(() {})
    ).spacing(8);

    App app;
    app.ui = b;
    app.setRoot(root);
    app.backend = new SoftwareBackend(800, 600);
    app.frame();
}
```


## DPI / content scale

Whole-UI DPI scaling is a **normal** part of a Vello-based toolkit (the scene is in physical pixels; UI speaks logical units) and a **reusable** dew core concern — not ad-hoc per app.

* Module: `dew.scale` — `ScaleFactor`, `logicalToPhysical` / `physicalToLogical`, `contentScaleFromDpi`, `contentScaleFromGlfw`, `ContentScaleSource` (+ stub / fixed / GLFW probes).
* `App.contentScale` defaults to **1×**. Layout and pointer hit-testing stay in **logical** units; `frame()` scales the display list before `present`.
* Hosts sync with `app.syncFromFramebuffer(fbW, fbH, scale)` (see `examples/vello-window`) or set `app.scaleSource`.
* Windows: Per-Monitor V2 / `WM_DPICHANGED` → feed DPI via `contentScaleFromDpi(GetDpiForWindow(hwnd))`. GLFW: `glfwGetWindowContentScale`.

Apps using dew get logical layout + scale for free once the window host supplies the factor.

## Roadmap

Unfinished work and near-term priorities: [ROADMAP.adoc](ROADMAP.adoc).

## Changelog

See [CHANGELOG.adoc](CHANGELOG.adoc).

## License

BSL-1.0 — see [LICENSE](LICENSE).
