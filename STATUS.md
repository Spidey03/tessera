# Tessera — Status

## What's Done

### Core Engine (TesseraKit)
- **BSP tree** with `addWindow` (splits largest leaf), `removeWindow` (collapses parent), `getLayout` (in-order leaves)
- **Geometry-based split direction**: split the longer dimension of the target leaf (wider → vertical, taller → horizontal). Removed global V/H alternation.
- **Split direction toggle** (`⌘⌥Space`): flips the focused window's parent split and reflows its subtree.
- **Split weight resize** (`⌘⌥[` / `⌘⌥]`): nudges the focused bsp split's ratio (positive = grows the focused window) within `splitMinRatio`…`splitMaxRatio`; step `splitResizeStep`. Split weights **and orientation** are captured per split pair (leftmost/rightmost window-number identity) and survive window add/remove, split toggles and full re-tiles. Window order and split states are saved to `state.json` by title and restored on the first tile after a daemon restart. Splits that disappear on a rebuild fall back to default 50/50 + geometry-derived orientation; surviving pairs keep their weights.
- **Float position persistence**: floating windows' absolute frames and target display are stored per `"appName|title"` in `state.json`, and restored (instead of screen-centered) when the window is still visible on a live display at the next daemon launch; windows that left a display fall back to centering.
- **Layout presets** (`layoutMode`: `bsp` | `masterStack` | `columns`): master-stack gives the first window a `masterRatio` pane with the rest as rows; columns are equal-width. Modes are **independent per display** — `⌘⌥.` / menu **Cycle Layout** / IPC `cycleLayout` / `setLayout:<mode>` act on the focused display only — and each display's override persists to `~/.config/tessera/state.json` across restarts and reloads (pruned when a monitor unplugs).
- **Rearranging**: swap with a neighbour (`⌘⌥⇧H/L/I/M`), balance (`⌘⌥⇧B`), and mouse edge-drags mapped onto the bordering split (`Workspace.moveEdges`, `DragGesture`)
- **Gap system**: `gapSize/2` inset from each tile edge, `outerGap` inset from screen edges, configurable via config file
- **Spatial focus navigation**: `focusLeft/Right/Up/Down` pick the nearest window in that direction (by proximity + overlap); `cycleNext/Prev` for tab-order cycling; `focusedWindowID` tracks the focused leaf
- **Largest-leaf strategy**: `findLargestLeaf()` replaces `findFocusedLeaf()` for balanced BSP tree; ties go to left child

### macOS Layer (TesseraSystem)
- **MacWindow**: AXUIElement wrapper with `setPosition`, `setSize`, `setPosition`, `actualSize`, `role`/`subrole`, `bundleID`
- **WindowDiscovery**: enumerates running apps and their windows via AX
- **WindowObserver**: subscribes to `kAXWindowCreatedNotification` per app; debounced callback triggers auto-tile; drag-triggered re-tile on move/resize (0.25s drag debounce); AX destroy notification replaces old polling
- **Config loader** (`ConfigLoader.swift`): reads `~/.config/tessera/config.json` (gapSize, outerGap, layoutMode, masterRatio, newWindowFocus, animation, multiMonitor, appRules, hotkey overrides); writes example config on first run; malformed file falls back to defaults
- **ScreenManager**: per-display rect conversion (NSScreen bottom-left → AX top-left coords), window/point-to-display lookup, desktop-wallpaper detection (incl. windows spanning multiple displays)

### Daemon
- **CGEventTap** captures keyDown events; matched bindings dispatched via `CFRunLoopPerformBlock`
- **Per-display BSP workspaces**: each display gets its own stateful `Workspace` + `WindowMapper`; windows are grouped to their containing display and tiled there
- **WindowMapper**: bridges pure `Window` ↔ `MacWindow`; `computeLayout` maps BSP rects to windows and detects misfits; sorts by (y, x, appName, title) for deterministic BSP
- **Vim-style hotkeys**: H/K = focus left/previous, J/L = focus right/next; arrows cycle; remove (⌘⌥W); toggle float (⌘⌥⇧F); move to next display (⌘⌥⇧N); fullscreen (⌘⌥F); toggle split (⌘⌥Space); resize split (⌘⌥[ / ⌘⌥]); cycle layout on focused display (⌘⌥.); quit (⌘⌥⇧Q)
- **Coordinate fix**: per-display rect conversion in top-left coordinates matching AX — eliminates menu-bar induced overlap in horizontal splits
- **`floatingApps` config** (`floatingAppIDs: [String]`): floating apps stay out of the BSP tree and are screen-centered; legacy key auto-migrated into `appRules` as `.float`
- **Per-app tiling rules** (`appRules` config, `AppTilingRule`): `normal` (tiled), `float` (out of BSP, keeps position), `ignore` (completely untouched/invisible to tiler), `sticky` (tiled but keeps its tile slot across re-tiles via order-preserving rebuild)
- **Auto-float**: windows whose actual size overflows their tile by >50px are automatically screen-centered (catches minimum-size windows); floated windows removed from BSP and remaining windows re-tiled (cascade, ≤3 iterations)
- **AX role/subrole filtering**: `Tiler.filterWindows` keeps only `AXWindow` role and excludes non-standard subroles (dialog, sheet, floating, status, help, popover); the excluded set is config-overridable via `excludedSubroles` in `config.json`; zero-size windows are skipped
- **Animations** (`WindowMotion` math, `WindowAnimator` in TesseraSystem): position and size glide together at the display's refresh rate for every layout change except the first tile and workspace switches. One queue per app, always sending the newest frame, so a slow app drops frames instead of delaying the rest. A glide redirected mid-way keeps its speed. Windows that refuse their tile's size are found when they land, then floated; skip no-op auto-tiles via tileable-window fingerprints
- **Fullscreen toggle** (`⌘⌥F`): resizes focused window to fill its display; exiting restores its tile position
- **Spaces and native fullscreen**: only windows on screen are tiled (window-server on-screen list), so windows on other Spaces and of hidden apps leave no empty tiles; native fullscreen windows (`AXFullScreen`) are never resized. Switching Spaces and hiding/unhiding apps trigger a re-tile; a new window gets a second check 0.5s after creation in case it was not on screen yet. Window order and split sizes are remembered per Space while the daemon runs.

- **Mouse drags**: re-tiling waits for the button to be released; dropping a tiled window on another swaps them, dragging an edge resizes the split
- **Per-window float**: `⌘⌥⇧F` / `⌘⌥W` float one window for the session (`Tiler.floatOverrides`). Auto-floated windows are remembered (`Tiler.autoFloated`) and not retried on every pass, which used to re-tile forever; re-tiles started by the cooldown check are capped at 3 in a row
- **Hotkey presets and modes**: `hotkeyPreset` (`tessera` | `aerospace`), text combos (`"alt-shift-h"`, `HotkeySpec`/`HotkeyOverride`), resize and service modes (`HotkeyDispatcher`)
- **Numbered workspaces**: 1…n are the display's macOS Spaces (`SpaceManager`, reached with macOS's own shortcuts), the rest up to 9 are virtual. `VirtualWorkspaces` (pure) tracks parked windows; `Daemon+Workspaces.swift` parks them at a screen corner, follows `⌘Tab`, and puts them back on quit. Their frames are also saved in `state.json`, so the next run recovers them after a crash
- **CLI**: `tessera send <action>` posts to the same IPC channel as the menu app
- **Log privacy**: key events are never logged; `daemon.log` is mode 0600 and emptied at startup past 5 MB

### Menu bar companion (TesseraMenu)
- **DistributedNotificationCenter IPC**: daemon listens on `TesseraDaemonCommand` (tile, focus*, remove, fullscreen, toggleSplit, reload, quit); posts `TesseraDaemonDidStart`/`DidQuit` and writes a PID file so the menu app detects liveness even if it launched after the daemon
- **Centralized dispatch**: hotkeys and IPC commands both funnel through `Daemon.handleAction(_:)`; `Daemon.reloadConfig()` swaps tiler/config/bindings live then re-tiles
- **NSStatusItem app** (`TesseraMenu`): SF-Symbol tile icon, green (running) / gray (stopped) dot, "Start at Login" toggle managing the `com.tessera.menu` and `com.tessera.tiling` LaunchAgents together; start/stop daemon, tile now, reload config, open config file / logs folder
- **App bundle**: menu packaged as `Tessera.app` (`com.spidey.tessera`, LSUIElement), launched at login via `/usr/bin/open` so it runs as a real LaunchServices GUI app
- **Granted-lineage startup (macOS 26)**: TCC denies Accessibility/Input Monitoring to launchd descendants and to any locally/ad-hoc signed binary (no Apple `TeamIdentifier`). The `com.tessera.tiling` LaunchAgent opens Terminal once (`/usr/bin/open -a Terminal <app support>/auth_start.zsh`) — the daemon spawns as a descendant of the *granted* Terminal, giving real event taps + tiling at login. Grants belong to your terminal app, not "Tessera". The menu auto-starts a daemon only when it itself runs under a granted parent.
- **Settings window** (`⌘,` or menu): edits `config.json` gaps, animation curve/duration/stagger, new-window-focus, per-app tiling rules **and shortcuts** (preset, search, several combos per action, unbinding, mode keys); merges into the existing file (unedited keys preserved) and live-reloads the daemon over IPC. Hotkey overrides share the daemon's `HotkeyBindings` model (aliases persist, a claimed key is freed from its previous holder) — new `HotkeySpec`/`HotkeyBinding` in TesseraKit cover the merge/normalize/display logic.
- **Graceful shutdown**: SIGTERM (launchctl stop) handler posts `DidQuit` and removes the PID file
- **Built-in updater**: "Check for Updates…" (manual) + "Automatically Check for Updates" (default on) query the latest GitHub release's `appcast.json`, and on Install & Restart download the `tessera-<version>-dist.zip`, extract it, swap the bundle in `~/Library/Application Support/Tessera`, and restart the daemon + menu from a detached helper. `scripts/build_release.sh` now always emits the dist zip + `appcast.json` (sha256, size) alongside the DMG. Pure model logic (`ReleaseVersion` compare, `UpdateAppcast.parse`) lives in TesseraKit and is unit-tested.

### Testing
- Swift tests (TesseraTests): BSP tree ops, spatial focus, split toggle, split-state capture/apply (ratio + orientation, surviving-pair stability, restart faithfulness), layout presets, hotkey model (defaults, flag normalization, override merge/freeing, combo display), keybinding matching, ScreenManager rect/wallpaper logic, slot-preserving order, subrole filtering, LayoutState round-trip/legacy decode, float-rect persistence, update model (version compare, appcast parse/decision)

## What's Left

### Phase 3 — Customization / daily-driver
- [x] Per-monitor BSP workspaces
- [x] Split direction toggle (`⌘⌥Space`)
- [x] Per-app tiling rules (normal, ignore, float, sticky)
- [x] `sticky` app rule (window keeps its tile slot across re-tiles)
- [x] launchd agent integration (auto-start on login) — menu via `com.tessera.menu`; tiling daemon via granted-termininal lineage (`com.tessera.tiling` → `auth_start.zsh`)
- [x] Window role/subrole filtering refinements (config-overridable `excludedSubroles`)

### Phase 4 — Polish & packaging
- [x] Homebrew formula (tag-based `v0.4.0`, MIT, verified via local `brew install --build-from-source`; installs `Tessera.app` + `tessera`/`tessera-install`/`tessera-uninstall`)
- [x] Shared install wiring: `scripts/tessera-install.sh` / `scripts/tessera-uninstall.sh` (used by both the repo scripts and the Homebrew formula) incl. `--check` health verification
- [x] Menu bar app (`TesseraMenu` — status dot, tile/reload/start-stop, start-at-login)
- [x] Configuration UI (in-app settings: gaps, animation, focus, per-app rules; saves `config.json` preserving unedited keys and live-reloads via IPC)
- [x] Built-in updater (menu "Check for Updates…" + auto-check; GitHub-release appcast.json + dist zip; install-and-restart swap)
