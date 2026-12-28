# Tessera User Guide

Tessera is a keyboard-driven tiling window manager for macOS. It arranges your
windows in a binary space-partitioning (BSP) tree on a virtual workspace — no
delays, no macOS Space animations.

Tessera runs as two pieces:

| Piece | What it is | Where it is |
|-------|-----------|-------------|
| **Menu bar app** (`TesseraMenu`) | The status-item control point. Shows a square-split icon in the menu bar and drives/controls the daemon: start/stop, reload config, settings, updates. | Menu bar icon (green dot = daemon running, gray = stopped) |
| **Tiling daemon** (`TesseraDaemon`) | The tiling engine. Enumerates your windows, tiles them, listens for hotkeys and window changes. | A background process |

Both start automatically at login (see below). You control everything from the
menu icon or the keyboard.

---

## Install

Choose one of these. The Homebrew formula is the recommended path; all three
produce the same result afterwards.

### Option A — Homebrew formula (recommended)

```bash
brew tap Spidey03/tessera https://github.com/Spidey03/tessera
brew install Spidey03/tessera/tessera
```

This installs three commands:

- `tessera` — the daemon binary
- `tessera-install` — wires up the login items + prints the one-time grant steps
- `tessera-uninstall` — removes everything

Then wire up the login items once:

```bash
tessera-install
```

> ⚠️ **Do NOT run `brew services start tessera`.** On macOS 15+ the system
> denies Accessibility and Input Monitoring grants to launchd-spawned
> processes, so the daemon must be started through a granted terminal instead.
> `tessera-install` sets that up for you.

### Option B — Homebrew cask / DMG (unsigned builds)

```bash
brew tap Spidey03/tessera https://github.com/Spidey03/tessera
brew install --cask Spidey03/tessera/tessera
```

This installs `Tessera.app` into `/Applications`. The current release is
unsigned/ad-hoc signed, so macOS Gatekeeper blocks the first launch. Open the app
once, then go to System Settings → Privacy & Security, click **Open Anyway**, and
open it again. Do this before the next step. (A signed, notarized build that skips this
step is a declared next release.)

Then wire up the login items:

```bash
tessera-install --app /Applications/Tessera.app
```

The cask of 0.4.1 does not include `tessera-install`. With that version, run:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Spidey03/tessera/v0.4.1/scripts/tessera-install.sh) --app /Applications/Tessera.app
```

### Option C — From source (developers)

```bash
git clone https://github.com/Spidey03/tessera.git
cd tessera
./scripts/install_menu.sh
```

This builds the app and wires up everything for you. The repo also exposes the
shared scripts directly (`scripts/tessera-install.sh`, `scripts/tessera-uninstall.sh`).

### One-time permissions (all install methods)

macOS requires two privacy grants for tiling to work:

```
System Settings → Privacy & Security → Accessibility
System Settings → Privacy & Security → Input Monitoring
```

- **Unsigned / ad-hoc build (current):** macOS only honors these grants for an
  app that carries Apple's TeamIdentifier. Tessera isn't signed yet, so you
  grant your **terminal** (Terminal.app, kitty, iTerm, etc.). The daemon is
  launched *through* your terminal and inherits its grants — that's why a
  **Terminal window may appear briefly at login**. This is expected.
- **Developer-ID signed build (future):** you would grant **Tessera itself**
  (add the app in both panes) and login is fully silent — no Terminal popup.

The menu bar's **Grant Permissions** ▸ *Accessibility… / Input Monitoring…*
submenu opens these two panes for you at any time.

### Verify the install

```bash
tessera-install --check
```

It reports whether the daemon and menu bar app are running, both login agents
are loaded, and the Accessibility grant is detected.

---

## What "install" does to your system

So you know exactly what a install changes:

| Path | Purpose |
|------|---------|
| `~/Library/Application Support/Tessera/Tessera.app` | The installed app bundle (menu + daemon) |
| `~/Library/LaunchAgents/com.tessera.menu.plist` | Login agent: starts the menu bar app at login (`RunAtLoad`, no auto-relaunch) |
| `~/Library/LaunchAgents/com.tessera.tiling.plist` | Login agent: starts the tiling daemon at login (via your granted terminal, on unsigned builds) |
| `~/Library/Logs/Tessera/` | Daemon logs (`daemon.log`, `daemon.err.log`) |
| `~/Library/Application Support/Tessera/` | Menu/tiling agent logs, `daemon.pid`, the app bundle, `auth_start.zsh` launcher |
| `~/.config/tessera/` | Your configuration (`config.json`) — **not** tied to the app install, and preserved across reinstalls |

---

## Uninstall

```bash
tessera-uninstall            # keeps ~/.config/tessera (your settings)
tessera-uninstall --purge    # removes your configuration too
```

If you installed via Homebrew, also remove the formula itself:

```bash
brew uninstall Spidey03/tessera/tessera
```

From a source checkout, the equivalent is `./scripts/uninstall.sh` (plus
`--purge` for the config).

`tessera-uninstall`:

- stops the daemon and menu bar app,
- unloads and deletes both login agents (`com.tessera.menu`, `com.tessera.tiling`),
- deletes the app bundle, launcher, PID file, and logs,
- keeps `~/.config/tessera` unless you pass `--purge`.

---

## Start & stop

### Automatically at login

Both the menu bar app and the tiling daemon start automatically when you log in
(via the two launch agents). The **Start at Login** item in the menu toggles
both agents on/off — it's checked when both are installed.

### From the menu bar icon

Open the status-item menu:

| Menu item | What it does |
|-----------|-------------|
| **Tile Windows Now** | Re-tile everything now |
| **Reload Config** | Re-read `config.json` — live, no restart |
| **Cycle Layout** | Cycle layout mode on the focused display (bsp → master-stack → columns) |
| **Start Daemon** / **Stop Daemon** | Toggle the tiling daemon (menu label matches the current state) |
| **Start at Login** | Toggle auto-start of both login agents |
| **Grant Permissions** ▸ | Open the Accessibility / Input Monitoring panes |
| **Check for Updates…** | Ask GitHub for a newer release now |
| **Automatically Check for Updates** | Auto-check shortly after launch (default on) |
| **Settings…** (`⌘,`) | Open the settings window (edits config, live-reloads) |
| **Keyboard Shortcuts…** | Open the settings window on the Shortcuts tab |
| **Open Config File…** | Open `~/.config/tessera/config.json` in your editor |
| **Open Logs Folder** | Reveal the logs folder in Finder |
| **Quit Tessera** (`⌘Q`) | Quit the menu bar app only (daemon keeps running) |

The status icon's dot is **green** while the daemon is running and **gray** when
it is stopped.

### Keyboard / terminal control

- **Quit the daemon** with your quit hotkey (`⌘⌥⇧Q` by default). The daemon is
  **not** auto-relaunched after quitting — it stays stopped until you start it
  again.
- **Start the daemon** from a terminal (must be run from a granted terminal so
  it inherits the grants):

  ```bash
  open -a Terminal "$HOME/Library/Application Support/Tessera/auth_start.zsh"
  ```

  (from a source checkout: `./scripts/auth_start.zsh`)

- **Stop the daemon** (works on every build): the menu's **Stop Daemon**, or in
  a terminal:

  ```bash
  kill "$(cat "$HOME/Library/Application Support/Tessera/daemon.pid")"
  # or: pkill -f TesseraDaemon
  ```

  The daemon stays stopped until you start it again (no auto-relaunch).

- **Restart the daemon** = stop, then start again (any build):

  ```bash
  kill "$(cat "$HOME/Library/Application Support/Tessera/daemon.pid")"
  open -a Terminal "$HOME/Library/Application Support/Tessera/auth_start.zsh"
  ```

> ⚠️ **`launchctl` and the unsigned build.** On the current unsigned build the
> `com.tessera.tiling` agent only runs `/usr/bin/open -gj -a Terminal
> auth_start.zsh` (the `-gj` opens Terminal in the background, so no window
> appears at login), which exits immediately — launchd never supervises the
> daemon itself. So `launchctl bootout / kickstart -k / bootstrap` of that
> agent **cannot stop, restart, or reach the daemon**; it only removes/creates
> the login-item registration. Use the pidfile `kill` above to stop, and
> `tessera-install` to re-wire login items. The `launchctl` job commands below
> are only meaningful once a **Developer-ID signed** build exists (where launchd
> runs `TesseraDaemon` directly):

  ```bash
  launchctl kickstart -k                                  gui/$(id -u)/com.tessera.tiling   # signed builds: restart
  launchctl bootout   gui/$(id -u)/com.tessera.tiling                                       # signed builds: stop
  launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.tessera.tiling.plist          # signed builds: start
  ```

### Updating

The menu includes a built-in updater. **Check for Updates…** queries the latest
GitHub release; when a newer one is available it offers **Install & Restart**,
which downloads the new bundle into `~/Library/Application Support/Tessera` and
restarts both the daemon and the menu bar app from the new version. When
**Automatically Check for Updates** is on, the same check runs shortly after
launch.

### Logs

| Log | Path |
|-----|------|
| Daemon stdout | `~/Library/Logs/Tessera/daemon.log` |
| Daemon stderr | `~/Library/Logs/Tessera/daemon.err.log` |
| Menu agent | `~/Library/Application Support/Tessera/menu.log` / `menu.err.log` |
| Tiling agent | `~/Library/Application Support/Tessera/tiling.log` / `tiling.err.log` |

---

## Configure

### The settings window

**Settings…** (`⌘,`) in the menu opens a window where you edit the shared
`config.json` keys: gaps, animation, focus-on-new-window, per-app tiling rules,
and shortcuts. Saving reloads the running daemon live. Keys the UI does not edit
(`excludedSubroles`, `multiMonitor`, etc.) are preserved
when you save.

### The config file

The daemon reads `~/.config/tessera/config.json`. The file is created for you on
first run with a commented example config. If you edit it by hand, reload it
live with the menu's **Reload Config** (or restart the daemon).

(`~/.config/tessera/state.json` is runtime state — per-display layout modes,
floating window frames, split weights. It is managed by the daemon; don't
hand-edit it.)

### Key reference

| Key | Default | Meaning |
|-----|---------|---------|
| `gapSize` | `8` | Pixels between windows |
| `outerGap` | `4` | Pixels of outer margin around the tiled area |
| `layoutMode` | `"bsp"` | Default layout: `"bsp"`, `"masterStack"`, or `"columns"` (per-display overrides cycle with `⌘⌥.` and persist in `state.json`) |
| `masterRatio` | `0.6` | Fraction of the screen the master pane gets in `masterStack` mode |
| `splitResizeStep` | `0.10` | How much one `⌘⌥[`/`⌘⌥]` press moves the focused split ratio |
| `splitMinRatio` / `splitMaxRatio` | `0.2` / `0.8` | Range split ratios are clamped to |
| `newWindowFocus` | `false` | `true` = move focus to a newly tiled window |
| `appRules` | `{}` | Per-app rules: `{ "com.bundle.id": "normal" }` — see below |
| `floatingApps` | `[]` | Legacy key; auto-migrated into `appRules` as `"float"` |
| `excludedSubroles` | built-in set | Window subroles never tiled (if present, **replaces** the built-in set entirely) |
| `animationEnabled` | `true` | Glide windows to their new place and size. Off when Reduce Motion is on in System Settings. Switching workspaces is always instant |
| `animationDuration` | `0.15` | Seconds a window takes. `0.2`–`0.25` is softer |
| `animationCurve` | `"easeOutQuad"` | `"easeOutQuad"`, `"easeOut"`, `"easeInEaseOut"`, `"linear"` or `"spring"` |
| `animationStagger` | `0` | Seconds each window starts after the one to its left (at most `0.05` in Settings) |
| `multiMonitor` | `{ "focusMode": "withinDisplay" }` | How focus navigation behaves across displays |
| `hotkeyPreset` | `"tessera"` | Default keys: `"tessera"` (`⌘⌥`) or `"aerospace"` (`⌥`) |
| `hotkeys` | preset | Keys per action: `"focusLeft": "alt-h"`, a list for several, `[]` for none. The older `{ "keyCode": <int>, "flags": ["cmd", "opt"] }` form adds a combo to the defaults |
| `modes` | preset | Same, for the keys inside a mode: `{ "resize": { "resizeWider": "right" }, "service": { … } }` |

### Per-app rules

`appRules` maps an app's bundle ID to one of:

| Rule | Behavior |
|------|----------|
| `normal` | Tiled (default) |
| `float` | Excluded from the BSP tree; keeps its own position/size |
| `ignore` | Completely untouched and invisible to the tiler |
| `sticky` | Tiled, but keeps its tile slot across re-tiles |

### Default hotkeys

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

To change them, open **Settings…** → **Shortcuts**: click a combo and press the
new keys (`⌫` removes it), `+` adds another combo, Reset restores the preset.
The **Preset** menu switches all defaults between Tessera (`⌘⌥`) and AeroSpace
(`⌥`, with `⌥HJKL` to focus and `⌥⇧HJKL` to swap). With the AeroSpace preset,
those `⌥` combos no longer type special characters.

In `config.json`, combos are written like `"alt-shift-h"`. Modifiers are `cmd`,
`alt`, `ctrl`, `shift` and `fn`; keys are letters, digits, `f1`–`f12`, `left`,
`right`, `up`, `down`, `enter`, `tab`, `space`, `esc`, `backspace`, `minus`,
`equal`, `comma`, `period`, `slash`, `semicolon`, `quote`, `backslash`,
`backtick`, `leftSquareBracket`, `rightSquareBracket`.

### Modes

A mode lets you use plain keys for a while. The menu bar shows which one is
active, and `Esc` always leaves it. Keys the mode does not use still reach the
app in front.

- **Resize mode** stays on, so you can press or hold `H` `J` `K` `L` until the
  size is right (bsp mode only).
- **Service mode** ends after one command.

### Workspaces

Workspace numbers follow your macOS Spaces: with three Spaces, `⌘⌥1`–`⌘⌥3` go to
those, in Mission Control order. Tessera uses macOS's own shortcuts for that
(System Settings → Keyboard → Keyboard Shortcuts → Mission Control). Turn on
"Switch to Desktop N" to jump straight to a Space; otherwise Tessera steps left
or right, which needs "Move left/right a space" to be on.

The remaining numbers, up to 9, are Tessera's own workspaces. They appear on the
Space you are on. While one is hidden, its windows sit in a corner of the
screen, where a sliver of them stays visible.

- **Moving windows:** `⌘⌥⇧5` sends the focused window to workspace 5 if that is
  one of Tessera's own. macOS does not let apps move windows between Spaces, so
  for those you hear a beep; use Mission Control.
- **Like AeroSpace:** keep a single Space, and workspaces 2–9 are all Tessera's
  own: instant, and you can move windows to any of them.
- `⌘Tab` or a Dock click to a hidden window shows its workspace.
- Each workspace remembers its window order, split sizes and focused window
  until the daemon quits. The layout mode is per display.
- Quitting the daemon brings all hidden windows back.
- Apps with the `ignore` rule stay visible on Tessera's own workspaces.
- Switching between windows of one app with `` ⌘` `` can focus a hidden window
  without showing it. Use `⌘Tab` or the workspace keys.

### Mouse

- **Swap:** drag a tiled window by its title bar and drop it on another one.
- **Resize:** drag the edge between two tiled windows (bsp mode).
- **Change display:** drop a window on another display and it is tiled there.

Tessera waits until you release the mouse button before it re-tiles.

### Scripting

`tessera send <action>` tells the running daemon to do something, for example
`tessera send swapLeft` or `tessera send setLayout:columns`. Run
`tessera --help` for all actions. Without Homebrew, the binary is
`~/Library/Application Support/Tessera/Tessera.app/Contents/MacOS/TesseraDaemon`.

### Spaces and fullscreen apps

Tessera tiles only the windows on the Space you are looking at, on each display.

- **Switching Spaces.** Windows on other Spaces are left alone. When you
  switch to a Space, Tessera tiles the windows shown there.
- **Native fullscreen apps** (the green button, or `⌃⌘F`). The fullscreen
  window gets its own Space and Tessera never moves or resizes it. When you
  leave fullscreen, the window comes back to its normal Space and Tessera
  tiles it again.
- **Hidden apps** (`⌘H`). Their windows leave the layout and the others take
  the space. Unhiding the app tiles its windows again.
- **`⌘⌥F` is not native fullscreen.** It makes the focused window fill its
  display on the current Space. The window stays on the same Space.

Limitations:

- Tessera does not move windows between Spaces. Use Mission Control for that.
- Supported only with **Displays have separate Spaces** turned on (the macOS
  default), in System Settings → Desktop & Dock.

---

## Troubleshooting

- **Status dot is gray / windows aren't tiling.** The daemon isn't running.
  Open the menu → **Start Daemon**, then re-tile with `⌘⌥⏎`. If it won't stay
  up, run `tessera-install --check` and read the offending lines.
- **`tessera-install --check` reports "Accessibility grant not detected".**
  Add your terminal under System Settings → Privacy & Security →
  Accessibility and Input Monitoring. The daemon must be started from that
  granted terminal (the login flow / `auth_start.zsh` handle this).
- **Gatekeeper blocks the app** (cask install). Go to System Settings → Privacy &
  Security, click **Open Anyway**, then open `Tessera.app` again. This is expected for the unsigned release.
- **A Terminal window flashes at login.** Expected on unsigned builds — that's
  the daemon launching through your granted terminal (silent login needs a
  Developer-ID-signed build).
- **You quit the daemon but it starts again.** The menu's **Start at Login** is
  on (agents load at login). Toggle it off if you don't want auto-start, or stop
  only the daemon via **Stop Daemon**.
- **A hotkey doesn't respond.** Check it under **Settings…** → Shortcuts — another
  action may have claimed that key combination, or a mode may be active (the
  menu bar icon shows it; `Esc` leaves it).