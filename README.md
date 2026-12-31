# Personal KOReader Patches & Plugins

A lightweight collection of KOReader user patches and plugins, designed to be pulled directly on the e-reader over Wi-Fi using **`patchsync.koplugin`** (no USB cable needed after the first install).

## Branches

- **`stable`** *(default)* — Tested patches and plugins for daily reading.
- **`testing`** — New patches and tweaks to try out before promoting to `stable`.

Switch between `stable` and `testing` anytime from inside KOReader (**Tools → More tools → Patch sync → Branch**).

## What's Included

### Plugins (`plugins/`)

| Plugin | Path | What it does |
|---|---|---|
| **Patch sync** | [`plugins/patchsync.koplugin/`](plugins/patchsync.koplugin/) | Adds a **Patch sync** menu in KOReader (**Tools → More tools → Patch sync**) and a gesture action (**Patch sync: pull now**) to pull `patches/`, `plugins/`, and external release-zip plugins listed in [`plugins/bundles.json`](plugins/bundles.json) (SHA-256 verified, atomically extracted) from any GitHub repo and branch over Wi-Fi. Syntax-checks Lua files before writing, preserves `.lua.disabled` state, and never touches unrelated local patches or plugins. |
| **LiveLight** *(vendored, `v1.2.0`)* | [`plugins/livelight.koplugin/`](plugins/livelight.koplugin/) | Vendored from [ironicsans/livelight.koplugin](https://github.com/ironicsans/livelight.koplugin) (AGPL-3.0). Turns left/right edge vertical drags into continuous real-time brightness and warmth sliders instead of KOReader's lift-to-apply swipes. Configurable per edge under **Settings → Taps and gestures → LiveLight**. |
| **ZenOS** *(release bundle, `v4.4.2`)* | [`plugins/bundles.json`](plugins/bundles.json) | Clean, minimal UI overhaul from [xZenLabs/zen-os](https://github.com/xZenLabs/zen-os) — dedicated Home screen, revamped Library, pull-down Quick Controls panel, unified settings (Zen Mode), and reader upgrades. Pulled directly from the official GitHub Release zip (SHA-256 verified) via `patchsync` without bloating this repo. |

### User Patches (`patches/`)

| Patch | Path | What it does |
|---|---|---|
| **Exact dictionary match first** | [`patches/2-dict-exact-match-first.lua`](patches/2-dict-exact-match-first.lua) | Fixes a quirk in KOReader's dictionary engine (`sdcv`) where looking up a word like *"tantalizing"* shows *"tantalize"* first just because it sorts earlier alphabetically. Promotes exact headword matches first within each dictionary while keeping your dictionary priority order intact. |
| **Sleep-screen reading progress bar** | [`patches/2-screensaver-progress-bar.lua`](patches/2-screensaver-progress-bar.lua) | Adds a super-thin edge-to-edge reading progress bar below the book cover on KOReader's sleep screen (dark-gray unread track, light-gray fill, no border or ticks). Shrinks the cover height by a few pixels so the bar never overlaps the cover artwork. |
| **Custom settings** | [`patches/2-custom-settings.lua`](patches/2-custom-settings.lua) | Applies personal hidden/advanced KOReader settings on startup from a simple Lua table (currently raises the on-disk EPUB layout cache `cre_disk_cache_max_size` from 64 MB to 1 GB / 1024 MB). |
| **Top-left bookmark dogear** | [`patches/2-dogear-top-left.lua`](patches/2-dogear-top-left.lua) | Moves KOReader's mini folded-corner bookmark icon from the top-right corner to the top-left corner (rotated 90° to hug the left edge and sized against the left margin) — useful when your bookmark tap gesture is on the top-left corner. |
| **Smaller drag threshold** | [`patches/2-pan-threshold.lua`](patches/2-pan-threshold.lua) | Lowers KOReader's drag detection distance (`PAN_THRESHOLD`) from `35 dp` (~5.5 mm) to `8 dp` (~1.3 mm, matching Android `touchSlop`) so slow drags (like LiveLight edge slides) register cleanly even with a short hold interval (e.g. `200 ms`). |
| **Compact Knuth justification menu** | [`patches/2-knuth-compact-menu.lua`](patches/2-knuth-compact-menu.lua) | Collapses the 9 Knuth / page-level justification rows in the `Aa` bottom bar into a single `Justification  [ greedy \| page-level \| ⋮ ]` row. Dims and disables `⋮` in `greedy` mode; tapping `⋮` in `page-level` mode opens a bottom sub-panel with full-width stacked toggle switches and live value readouts for the 6 editable settings (1-tap presets, hold label for help, hold preset for default, `⋮` for custom numeric spinboxes). Safe no-op on stock KOReader. |
| **Adjustable top status bar margin** | [`patches/2-zen-topbar-top-margin.lua`](patches/2-zen-topbar-top-margin.lua) | Adds a **Top margin** spinner (`0`–`50`, default `2`) under **Zen Settings → Reader → Appearance → Top status bar** so you can adjust how far the reader top status bar sits from the top bezel. Updates both bar rendering and reserved top page margin live without restarting. Safe no-op when ZenOS isn't installed. |

## First-Time Install (only needed once)

1. Copy `plugins/patchsync.koplugin/` into `koreader/plugins/` on your device.
2. Restart KOReader.
3. Open **Tools → More tools → Patch sync → Pull now (stable)** and restart when prompted.

From then on, all future patches, vendored 3rd-party plugins, and updates to `patchsync.koplugin` itself pull directly on your e-reader in one tap.

## Configuration

`patchsync.koplugin` stores its settings in **`koreader/settings/patchsync.lua`** (editable in KOReader under **Patch sync → Settings**, or directly on disk):

```lua
return {
    ["repo"] = "allvpv/koreader-patches",
    ["branches"] = { "stable", "testing" },
    ["branch"] = "stable",
}
```

Anyone forking this repo can point `repo` and `branches` at their own GitHub repository and branch names.

*(Sync state is stored separately in `koreader/settings/patchsync_state.lua` so your config stays clean and is never overwritten during self-updates.)*

## Running Tests

```sh
luajit tests/test_patchsync.lua
luajit tests/test_dict_exact_match_first.lua
luajit tests/test_screensaver_progress_bar.lua
luajit tests/test_custom_settings.lua
luajit tests/test_dogear_top_left.lua
luajit tests/test_pan_threshold.lua
luajit tests/test_knuth_compact_menu.lua
luajit tests/test_zen_topbar_top_margin.lua
```
