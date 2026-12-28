# Tessera

![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)
![Swift 6.0+](https://img.shields.io/badge/swift-6.0+-F05138?logo=swift)
![macOS 14.0+](https://img.shields.io/badge/macOS-14.0+-000000?logo=apple)
[![PRs Welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](https://github.com/Spidey03/tessera/pulls)

**Tessera** is a lightning-fast tiling window manager for macOS powered by a Binary Space Partitioning (BSP) tree with per-display workspaces. Windows glide to their tiles in a fraction of a second, or jump there if you turn motion off.

---

## Why Tessera?

**Per-Display Workspaces** — Each display has its own BSP tree and layout mode. Tessera tiles the windows on each display independently.

**Fast Relayouts** — macOS applies a 300-500ms animation every time you switch Spaces. Tessera's own workspaces don't use Spaces. Switching between them is instant.

**Fluid Motion** — Swap, resize, split or close a window and the others glide to their new place and size together, at your display's refresh rate. Press the next key before they arrive and they change course without stopping. Duration, curve and stagger are configurable; Reduce Motion in System Settings turns it off.

**Keyboard-Driven Focus** — Navigate windows with vector math, not tab order. Focus left, right, up, or down relative to your current position in the BSP tree. Every movement is deterministic and instant.

**Pure Math at the Core** — The layout engine is an OS-agnostic BSP tree. Split, remove, and balance leaves with simple arithmetic.

---

## Architecture: Brain vs Body

Tessera separates the "what" from the "how".

| Layer | Role | Description |
|-------|------|-------------|
| **Brain** | Layout Engine | Pure BSP tree math. Zero OS dependencies. Implemented in Swift as `TesseraKit/Core`. Calculates split positions, focus paths, and gap insets. |
| **Body** | macOS Bridge | Accessibility API (AXUIElement) calls. Enumerates windows, sets positions and sizes, subscribes to window-create notifications. Lives in `TesseraSystem` and `TesseraDaemon`. |

This split means the entire tiling algorithm can be unit-tested without a display server. The Body is a thin translation layer — convert pure `Rect` values to `CGRect`, hand them to AX, done.

```
┌─────────────────────────────────────────┐
│              Daemon (Swift)             │
│  ┌──────────┐    ┌───────────────────┐  │
│  │  Tiler   │───→│  WindowMapper     │  │
│  │          │    │  (pure → AX)      │  │
│  └──────────┘    └───────────────────┘  │
│  ┌───────┴----------------------------┐ │ 
│  │         Workspace (BSP)            │ │
│  │        Brain: no OS deps           │ │
│  └────────────────────────────---─────┘ │
└─────────────────────────────────────────┘
```

---

## Installation & Quick Start

> 📖 **End-user manual**: for plain install/uninstall, start/stop, and config
> instructions, see **[docs/user-guide.md](docs/user-guide.md)**. This section
> is the developer-oriented quick start.

**Run the Swift daemon from source**

```bash
git clone https://github.com/Spidey03/tessera.git
cd tessera/TesseraKit
swift run TesseraDaemon
```

> ⚠️ **Requirements**: The Swift daemon needs macOS **Accessibility** and **Input Monitoring** permissions. On macOS 15 and later, TCC *only* honors those grants for processes born under a **granted GUI app** — a launchd child (LaunchAgent/LaunchDaemon/Login item) is **always denied**, no matter which entries you add in System Settings. Local/ad-hoc signed binaries also can't satisfy it (they carry no Apple-issued `TeamIdentifier`).
>
> So: grant your **terminal**, and let the daemon ride that terminal's lineage:
> ```
> System Settings → Privacy & Security → Accessibility → add Terminal.app (and your terminal)
> System Settings → Privacy & Security → Input Monitoring → add Terminal.app (and your terminal)
> ```
> Running `swift run TesseraDaemon` from your terminal — or `scripts/auth_start.zsh` (spawns it backgrounded via `nohup`, guarded by the PID file) — produces a daemon that can actually tile windows.

**Auto-start on login (installed by `scripts/install_menu.sh` / `tessera-install`)**

The menu bar app is bundled as `Tessera.app` (`com.spidey.tessera`) and launched at login by the `com.tessera.menu` LaunchAgent via `/usr/bin/open` (LaunchServices, so it runs as a proper GUI app). The *tiling daemon* is started by the `com.tessera.tiling` LaunchAgent, whose launch style depends on how the bundle is signed (see `tessera-install.sh`):

- **Developer ID signed** → launchd runs `TesseraDaemon` directly. The Apple-issued `TeamIdentifier` is what macOS TCC honors, so grants apply to Tessera itself and login is **silent** — no Terminal window (#13).
- **unsigned/ad-hoc (currently)** → opens Terminal backgrounded (`/usr/bin/open -gj -a Terminal <app support>/auth_start.zsh`): the daemon is born as a descendant of the granted `Terminal.app` and therefore gets real Accessibility + Input Monitoring, at the cost of a briefly-appearing Terminal window at login.

The menu's **Start at Login** toggle installs/removes *both* agents together (the script is bundled in the app, so it works independently of the repo location). All wiring lives in one shared script, `scripts/tessera-install.sh` (used both by the repo and by Homebrew). `tessera-install --check` reports which launch style is active.

```bash
# Install: build Tessera.app, write both LaunchAgent plists, load them
./scripts/install_menu.sh

# Verify the running install (daemon, menu, both agents, grants)
./scripts/tessera-install.sh --check

# Remove: unload both agents, stop daemon/menu, delete app + logs
# (keeps ~/.config/tessera unless you pass --purge)
./scripts/uninstall.sh
# ./scripts/uninstall.sh --purge   # also remove your config
```

Notes:
- The daemon quit hotkey is honored (no `KeepAlive` relaunch). Restart it any time with:
  ```bash
  open -a Terminal "$HOME/Projects/tessera/scripts/auth_start.zsh"
  ```
- Logs go to `~/Library/Logs/Tessera/daemon.log` (stderr → `daemon.err.log`); menu/tiling agent output to `~/Library/Application Support/Tessera/menu.log` / `tiling.log`.
- Grants are tied to your terminal app and survive reinstall (the daemon install path can change).

**Menu bar companion (default)**

A menu bar status item that shows whether the daemon is running and can drive it without the terminal: tile now, reload config, open the config file / log folder, start/stop the daemon, and toggle start-at-login. `Settings…` (`⌘,`) edits the common `config.json` keys (gaps, animation, focus, per-app tiling rules, shortcuts) and live-reloads the running daemon — keys the UI doesn't edit (`excludedSubroles`, `multiMonitor`) are preserved on save.

- The menu app communicates with the daemon via a DistributedNotificationCenter channel (`TesseraDaemonCommand`) plus a PID file; no elevated permissions needed.
- The status dot turns green when the daemon is running (gray when stopped).
- The menu auto-starts a daemon *only* when the menu itself runs under a granted parent (e.g. launched from a permissioned Terminal); otherwise the `com.tessera.tiling` agent handles it at login.

**Homebrew (recommended for developers)**

```bash
# Tap this repository as a formula tap, then install
brew tap Spidey03/tessera https://github.com/Spidey03/tessera
brew install Spidey03/tessera/tessera
```

The formula builds a release `Tessera.app` (menu bar app + daemon + launcher) and installs three commands:

- `tessera` — the tiling daemon binary (`tessera --version`)
- `tessera-install` — wires up the login items (LaunchAgents) + prints the one-time grant steps
- `tessera-uninstall` — removes everything (keeps `~/.config/tessera` unless `--purge`)

After installing, run:

```bash
tessera-install            # login items + grant instructions
tessera-install --check    # verify daemon, menu, agents, grants
```

> ⚠️ **Do NOT use `brew services start tessera`.** macOS 15+ refuses
> Accessibility/Input Monitoring to launchd-spawned processes, so the daemon
> must be launched through a granted terminal (which `tessera-install` sets up).
>
> The first time, grant your terminal under
> System Settings → Privacy & Security → **Accessibility** and **Input Monitoring**.
> The daemon inherits those grants; a Terminal window briefly opens at login.

**Homebrew Cask / DMG (unsigned builds)**

```bash
brew install --cask Spidey03/tessera/tessera
```

Installs `Tessera.app` into `/Applications` from the released DMG. The current
release is **unsigned and ad-hoc signed**, so Gatekeeper blocks the first launch.
Open the app once, then go to System Settings → Privacy & Security, click
**Open Anyway**, and open it again. After that, wire up the login items:

```bash
tessera-install --app /Applications/Tessera.app
tessera-install --check
```

The cask of 0.4.1 does not include `tessera-install`. With that version, run
`bash <(curl -fsSL https://raw.githubusercontent.com/Spidey03/tessera/v0.4.1/scripts/tessera-install.sh) --app /Applications/Tessera.app`.

The formula and the cask both point at the same released app, so use
whichever you prefer, but not both: they install the same commands. A fully **signed, notarized** DMG
(no Gatekeeper step, one-click grant for `Tessera` itself) is the next release
priority (#20); the pipeline in `scripts/build_release.sh` already produces it
once Apple credentials are configured.

**Building the formula from a local checkout** (contributors, no GitHub release needed):

Run from the repo root. All output goes to the git-ignored `dist/` directory;
`VERSION` is read from the root `VERSION` file, so nothing needs editing:

```bash
VERSION="$(tr -d '[:space:]' < VERSION)"
mkdir -p dist
git archive --format=tar.gz -o "dist/tessera-$VERSION.tar.gz" HEAD
SHA="$(shasum -a 256 "dist/tessera-$VERSION.tar.gz" | awk '{print $1}')"
sed -e "s|^  url .*|  url \"file://$PWD/dist/tessera-$VERSION.tar.gz\"|" \
    -e "s|^  sha256 .*|  sha256 \"$SHA\"|" \
    Formula/tessera.rb > dist/Tessera.rb
brew install --build-from-source "$PWD/dist/Tessera.rb"
```

**Release ritual** (when cutting a new version). Run from the repo root:

**Release ritual** (when cutting a new version). Run from the repo root.

Pushing a `v*` tag runs `.github/workflows/release.yml`, which builds the release artifacts, creates a **draft** GitHub release if it is missing, and uploads `dist/*` (the DMG, `-dist.zip`, `appcast.json`, and the source archive the formula pins). Do not run `gh release create` or `scripts/build_release.sh` by hand for a release.

1. Set the new version in the root `VERSION` file (the single source of truth; `scripts/build_app.sh` and `scripts/build_release.sh` read it). Then update the checked copies to match: `let version` in `TesseraKit/Sources/TesseraDaemon/main.swift`, `let tesseraMenuVersion` in `TesseraKit/Sources/TesseraMenu/main.swift`, and `version`/`url` in `Formula/tessera.rb` and `Casks/tessera.rb`. Run `scripts/check_version.sh` until it passes (CI runs it too); commit and push to `main`.
2. Tag and push. The release workflow builds the artifacts and creates the GitHub release with them:
   ```bash
   VERSION="$(tr -d '[:space:]' < VERSION)"; git tag "v$VERSION" && git push origin "v$VERSION"
   ```
3. Wait for the Release workflow to finish (Actions tab, or `gh run watch`). Then sign and publish the draft with `scripts/sign_release.sh "$(cat VERSION)"` (needs the update key, see `docs/signing.md`). Then get the sha256 of the source archive from the release. The formula pins this release asset rather than the tag tarball, because GitHub's cache serves tag-recreated tarballs stale; asset URLs are deterministic and byte-verified:
   ```bash
   VERSION="$(tr -d '[:space:]' < VERSION)"
   curl -Ls "https://github.com/Spidey03/tessera/releases/download/v$VERSION/tessera-$VERSION.tar.gz" | shasum -a 256
   ```
   The workflow runs `scripts/build_release.sh`. Without Developer ID or notary credentials it produces an **unsigned** build and prints warnings; see its header for the `TESSERA_*` variables.
4. Set that `sha256` in `Formula/tessera.rb` (keep the release-asset `url`) and the DMG's in `Casks/tessera.rb`, commit, and push. Homebrew installs fail from step 1 until this is done:
   ```bash
   VERSION="$(tr -d '[:space:]' < VERSION)"
   SHA="$(curl -Ls "https://github.com/Spidey03/tessera/releases/download/v$VERSION/tessera-$VERSION.tar.gz" | shasum -a 256 | awk '{print $1}')"
   sed -i '' "s|^  sha256 .*|  sha256 \"$SHA\"|" Formula/tessera.rb
   DMG_SHA="$(curl -Ls "https://github.com/Spidey03/tessera/releases/download/v$VERSION/tessera-$VERSION.dmg" | shasum -a 256 | awk '{print $1}')"
   sed -i '' "s|^  sha256 .*|  sha256 \"$DMG_SHA\"|" Casks/tessera.rb
   ```
5. Reinstall via the tap to confirm the released artifact builds and runs:
   ```bash
   brew update && brew reinstall Spidey03/tessera/tessera && tessera --version
   ```

### Updates

The menu bar app includes a built-in updater: **Check for Updates…** (under the
menu icon) queries the latest GitHub release and, when newer, offers
**Install & Restart**; **Automatically Check for Updates** (default on) does the
same shortly after launch. The updater reads the release's `appcast.json` asset
(version, download URL, sha256, size), verifies its Ed25519 signature
(`appcast.json.sig`) against a public key built into the app, downloads
`tessera-<version>-dist.zip`, checks its size and sha256 against the appcast,
extracts it into `~/Library/Application Support/Tessera`, and restarts the
daemon + menu from the new bundle. Both artifacts are produced unconditionally
by `scripts/build_release.sh`; the release workflow attaches
them to a draft release alongside the archive and DMG when a version tag is
pushed, and `scripts/sign_release.sh` adds `appcast.json.sig` and publishes it.

### Hotkeys

| Shortcut | Action |
|----------|--------|
| `⌘⌥⏎` | Tile all windows |
| `⌘⌥H` / `⌘⌥K` | Focus left / previous |
| `⌘⌥J` / `⌘⌥L` | Focus right / next |
| `⌘⌥I` / `⌘⌥M` | Focus up / down |
| `⌘⌥↓` / `⌘⌥↑` | Focus next / previous window in layout order |
| `⌘⌥⇧H` / `⌘⌥⇧L` / `⌘⌥⇧I` / `⌘⌥⇧M` | Swap the focused window left / right / up / down |
| `⌘⌥⇧F` | Float the focused window, or tile it again |
| `⌘⌥⇧B` | Balance: give windows equal sizes (bsp mode) |
| `⌘⌥⇧N` | Move the focused window to the next display |
| `⌘⌥W` | Take the focused window out of the layout (`⌘⌥⇧F` puts it back) |
| `⌘⌥F` | Toggle fullscreen |
| `⌘⌥Space` | Toggle split direction (bsp mode) |
| `⌘⌥[` / `⌘⌥]` | Shrink / grow the focused split (bsp mode) |
| `⌘⌥.` | Cycle layout on the focused display: bsp → master-stack → columns |
| `⌘⌥1` … `⌘⌥9` | Go to workspace 1–9 (your macOS Spaces come first) |
| `⌘⌥⇧1` … `⌘⌥⇧9` | Move the focused window to workspace 1–9 |
| `⌘⌥⇥` | Back to the previous workspace |
| `⌘⌥R` | Resize mode: `H`/`L` narrower/wider, `K`/`J` shorter/taller, `B` balance, `Esc` or `⏎` to leave |
| `⌘⌥;` | Service mode: one command on a plain key, then back (`T` tile, `R` balance, `F` float, `S` split, `L` layout, `N` next display, `C` reload, `Q` quit) |
| `⌘⌥⇧Q` | Quit daemon |

**AeroSpace keys.** Set the preset to AeroSpace in Settings → Shortcuts, or `"hotkeyPreset": "aerospace"` in `config.json`, to use `⌥` instead of `⌘⌥`: `⌥HJKL` focus, `⌥⇧HJKL` swap, `⌥1`–`⌥9` workspaces, `⌥⇧1`–`⌥⇧9` move window, `⌥⇥` previous workspace, `⌥-` / `⌥=` resize, `⌥/` split direction, `⌥,` cycle layout, `⌥R` resize mode, `⌥⇧;` service mode. Those `⌥` combos then no longer type special characters.

**Changing keys.** Settings → **Shortcuts** (`⌘,`) lists every action. Click a combo to replace or remove it, `+` to add another, Reset to go back to the preset. In `config.json`:

```json
{
  "hotkeyPreset": "tessera",
  "hotkeys": {
    "focusLeft": "alt-h",
    "swapUp": ["alt-shift-k", "alt-shift-up"],
    "quit": []
  },
  "modes": {
    "resize": { "resizeWider": ["l", "right"] }
  }
}
```

A string or list replaces the action's keys, and `[]` unbinds it. The older `{"keyCode": 4, "flags": ["cmd", "opt"]}` form still works and adds a combo to the defaults. A combo you assign is taken from whichever action had it. Modifiers must match exactly, so a key can do different things with and without `⇧`.

**Workspaces.** Workspace 1 is your first macOS Space, 2 the second, and so on. Numbers beyond your last Space, up to 9, are Tessera's own: their windows are moved to a screen corner while hidden, so switching has no animation. macOS does not let apps move windows between Spaces, so `⌘⌥⇧1`–`9` only sends windows to Tessera's own workspaces. For the instant, animation-free behavior of AeroSpace on every number, keep a single Space. The menu bar icon shows the current number and the active mode.

### Command line

`tessera send <action>` drives the running daemon from a shell, script, or launcher such as Raycast. `tessera --help` lists the actions: every hotkey action, plus `reload` and `setLayout:<mode>`. From a source checkout, use `swift run TesseraDaemon send <action>`.

```bash
tessera send swapLeft
tessera send setLayout:columns
```

### Layout Behavior

- **Layout presets** (`layoutMode` in `~/.config/tessera/config.json`, default `bsp`):
  - **bsp** — binary space partition tree (default, split-direction toggle per node)
  - **masterStack** — first window as a fixed-ratio master pane, the rest stacked as rows in the remaining column
  - **columns** — all windows as equal-width columns
  `⌘⌥.` cycles the **focused display**'s mode (menu **Cycle Layout** and IPC `cycleLayout` / `setLayout:<mode>` do the same). Modes are **independent per monitor**: an override only changes that display, the rest keep their own mode. Overrides persist across restarts/reloads in `~/.config/tessera/state.json` and clear for displays no longer connected.
- **Split direction** is geometry-based: split the longer dimension of the target leaf (wider → vertical, taller → horizontal).
- **Split weights**: `⌘⌥[` / `⌘⌥]` nudge the focused bsp split's ratio toward the focused window. Step and clamp range are configurable:
  `splitResizeStep` (0.10), `splitMinRatio` (0.2), `splitMaxRatio` (0.8) in `config.json`. Weights (and split orientation) are remembered per split pair, and survive window add/remove, split-direction toggles, and full re-tiles (`⌘⌥⏎` / layout switch) and, together with window order, a daemon restart (matched by app and window title). Windows that appear later rejoin the re-shaped tree but surviving pairs keep their weights.
- **Floating windows** stay where you put them: their absolute frame is remembered in `state.json` and restored on the daemon's next launch (a saved frame restores if it still fits on a connected display; otherwise the window falls back to screen-centered). Rule-based floaters that were open at shutdown for short stretches keep their positions.
- **Mouse**: drop a tiled window on another to swap them, or on another display to tile it there. In bsp mode, dragging a window's edge resizes the split beside it. Nothing re-tiles while the button is down.
- **New window** splits the largest leaf by area for balanced tile sizes.
- **Focus** stays on the existing window after a split (configurable via `~/.config/tessera/config.json`).
- **Gaps**: 8px between windows, 4px outer margin (configurable).
- **Auto-float**: a tiled window that extends more than `autoFloatOverflowThreshold` px (default `5`, range `0`–`500`) past the screen edge floats instead, and each float is logged with its overflow and threshold. It stays floating until you tile with `⌘⌥⏎`, change the layout, or press `⌘⌥⇧F` on it.

---

## Development

### Swift Tests

```bash
cd TesseraKit
swift run TesseraTests
```

### Debug Window Discovery

```bash
cd TesseraKit
swift run WindowDiscover
```

---

## Project Structure

```
tessera/
├── scripts/                  # LaunchAgent install/uninstall (daemon + menu bar app)
├── TesseraKit/               # Swift production code
│   ├── Package.swift
│   └── Sources/
│       ├── TesseraKit/Core/    # Pure Swift BSP engine
│       ├── TesseraSystem/      # macOS AX layer
│       ├── TesseraDaemon/      # Orchestrator + event loop
│       ├── TesseraMenu/        # Menu bar status/control app
│       ├── TesseraTests/       # Swift tests
│       └── WindowDiscover/     # AX enumeration CLI
└── README.md
```

---

## Roadmap

**Phase 1** ✅ — Core BSP layout engine (Swift)
- [x] Rect split/gap arithmetic
- [x] BSP tree (add, remove, find largest leaf)
- [x] Geometry-based split direction
- [x] Focus navigation by vector position

**Phase 2** 🚧 — macOS Accessibility hooks (current)
- [x] AX window discovery and enumeration
- [x] Window move/resize via AXUIElement
- [x] CGEventTap global hotkey daemon
- [x] WindowObserver for auto-tile on create
- [x] Config file support (`~/.config/tessera/config.json`)
- [x] Poll-based window destroy detection
- [x] Fullscreen toggle (`⌘⌥F`)

**Phase 3** — Multi-monitor, hotkey customization, per-app rules
- [x] Per-monitor BSP workspaces
- [x] Split direction toggle (`⌘⌥Space`)
- [x] Split weight resize (`⌘⌥[` / `⌘⌥]`)
- [x] Per-app tiling rules (float, ignore, sticky, normal) — sticky keeps its tile slot across re-tiles
- [x] launchd agent integration (`scripts/install_daemon.sh`)
- [x] Window role/subrole filtering refinements (config-overridable `excludedSubroles`)

**Phase 4** — Polish, packaging, community
- [x] Homebrew formula (`Formula/tessera.rb`, tag-based install)
- [x] Menu bar app (`TesseraMenu`, `scripts/install_menu.sh`)
- [x] Configuration UI (in-app settings window; saves `config.json` + live reload)

---

## Contributing

PRs are welcome. The project is small and the architecture is deliberately simple.

- Brain changes (BSP math) go in `TesseraKit/Sources/TesseraKit/Core/`.
- Body changes (macOS) go in `TesseraSystem/` or `TesseraDaemon/`.
- Test coverage must be maintained. Run `swift run --package-path TesseraKit TesseraTests` before opening a PR.

For bugs or feature requests, open an issue at [github.com/Spidey03/tessera/issues](https://github.com/Spidey03/tessera/issues).

---

## License

MIT. See [LICENSE](LICENSE) for details.
