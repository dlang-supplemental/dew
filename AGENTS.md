# Agent notes — dew

Project facts for agents. Workstation/env facts live only in `$CODE_ROOT/MEMORIES.md`.

- DUB package name is `dew`; GitHub repo is `dlang-supplemental/dew`
- Former name: `rmgui` (DUB package **removed** from code.dlang.org; use `dew` only)
- Tagline: **Dew it!** (not “Just Dew it” — avoid Nike slogan parody in product chrome)
- Pure D typed DSL is canonical; CTFE markup and format adapters lower into it
- Companion app-kit: `dlang-supplemental/dui` (depends on `dew`)
- GPU: `-c gpu` requires registry `vello-d ~>0.1.4`; local co-development can override it in `dub.selections.json`.
- Default/headless configs set `DewHeadless` so CI does not run the Vello Rust pre-build
- Pointer: `App.pointers` (`PointerRouter`) captures contacts; button `onClick` fires on **Up**
- Hit testing: overlays absorb hits with `HitTestMode.block` (default for `overlayLastChild` last child). Custom zones use `.onHitTest`. Decorative layers use `.ignoreHitTest`.
- 3D embeds: `MeshView` + `Wgpu3dViewport.embedPixels` composited via `DrawOp.ImageBlit`; shared wgpu device with Vello is still open
- DPI / content scale: `dew.scale` (`ScaleFactor`, `App.contentScale` / `syncFromFramebuffer`); layout+pointers logical, display list scaled to physical
- Fonts: `setUiFont` / system default via `dew.backend.font` for Vello `drawText`
- DUB versions: keep `version` in `dub.sdl` in sync with `VERSION` / `DEW_VERSION` / tag `vX.Y.Z`
- Registry metadata in `assets/`; categories: `library.gui`, `library.graphics`, `library.nogc`
- Version source of truth: `VERSION` + git tag `vX.Y.Z` (also keep `DEW_VERSION` in sync for `import`)
- Agent usage guide (modern MCP alternatives): `skills/dew/SKILL.md` and `docs/agent-guide.adoc`
- Layered backgrounds (`dew.background`): `Background` / `BackgroundLayer` with per-layer and group `opacity`, `brightness`, and EV `exposure`
- Cross-platform GPU resize: `vello-d ~>0.1.8` uses 256px-bucketed render targets + 1:1 blit on DX12, Vulkan, and Metal
