---
name: dew
description: >-
  Use when building, inspecting, testing, or styling D UI applications with
  `dlang-supplemental/dew` (pure-D DSL, flex layout, responsive `.dewstyle`,
  layered `Background` tone controls, Vello GPU / CPU raster backends, and
  headless `SoftwareBackend` + `auditLayout` + `protorpc` UI probe CLI).
---

# Dew Agent Guide (CLI + Skill, No Local Wrapper MCP)

Use **Dew** directly through D code, `dub test`, headless `SoftwareBackend`, and the built-in `protorpc` UI probe (`--json` CLI) rather than registering a local MCP wrapper daemon.

## Architecture Quick Reference

- **Retained scene graph:** `dew.node` (`Node`, `NodeStore`, `OverscrollPolicy`, `HitTestMode`)
- **Hit testing:** overlays use `.blockHitTest()` so empty padding does not fall through. Custom math uses `.onHitTest`. Decorative layers use `.ignoreHitTest`. `overlayLastChild` last child blocks by default.
- **Pure-D DSL:** `dew.dsl` (`VStack`, `HStack`, `Container`, `ScrollView`, `Text`, `Button`, `TextField`, `CheckBox`, `Icon`, `Canvas`, `MeshView`)
- **Zero-GC rebuilds:** `ArenaUi` + `App.useArena` (`dew.arena`)
- **Responsive stylesheets:** `dew.style` (`.dewstyle` KDL-like syntax, CTFE or runtime, `background-opacity`, `background-brightness`, `background-exposure`)
- **Layered backgrounds:** `dew.background` (`Background` + `BackgroundLayer`: `.solid`, `.gradient`, `.image`, with `.withOpacity`, `.withBrightness`, `.withExposure` per-layer and grouped)
- **GPU & CPU backends:** `-c gpu` links `vello-d` (Windows native DX12 `IDXGISwapChain3` with `DXGI_SCALING_NONE`, Linux Vulkan, macOS Metal — all with 256px-bucketed render targets, 1:1 `textureLoad` blit, and GPU-resident `override_image` caching). Default/headless configs use `DewHeadless`.
- **Format adapters:** `dew.adapters` (13 CTFE parsers including Slint, QML, RSX, JSX, UXML, Godot `.tscn`, KDL, RON, JSON, Makepad, Enaml, RmlUI, Noesis XAML).

## Layered Background Pattern

Avoid placing semi-transparent black rectangles on top of bright images. Use photographic tone directly:

```d
auto card = Container(content)
    .background(
        Background(
            BackgroundLayer.solid(cardBg),
            BackgroundLayer.image(texRgba, 256, 128, ImageFit.tile)
                .withBrightness(0.2f)
                .withOpacity(0.55f),
        ).withExposure(0.0f)
    );
```

Tone-mapped image slices are cached in an LRU table, so GPU `override_image` and CPU `memcpy` upload once per tone tuple.

## Agent Verification Workflow (No MCP Needed)

1. **Unit & layout tests:** Run `dub test --compiler=ldc2` with `SoftwareBackend`.
2. **Layout auditing:** Call `auditLayout(app.ui.store, app.root, app.list)` (`dew.inspect`) to catch `childOverflowParent`, `textOverflowBottom`, and clipping regressions deterministically.
3. **UI Probe CLI (`protorpc`):** Compile with `-c test-probe` (or `DewTestProbe` + `UiTestProbe`) and drive anchors (`@probeAnchor`) over `pipe://` / `unix://` / `mem://` using one-shot CLI invocations (`--json`), or pair with a static UTCP manual when exposing an HTTP endpoint.
4. **Visual screenshots:** Capture PNGs via `ScreenshotBackend` / `--dump-shots=<dir>` and inspect with an image reader.

## Key Constraints

- Buttons trigger `onClick` on pointer **Up** (`PointerPhase.Up`).
- Keep `dub.sdl` `version`, `VERSION`, `DEW_VERSION`, and git tag `vX.Y.Z` in sync.
- Do not depend on removed legacy package `rmgui`.
