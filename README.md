# HyprMac

Hyprland-style workspaces for macOS. HyprMac is a small menu bar app that groups your windows into workspaces. Only the windows in the current workspace are visible, and switching is instant, with no animation and no macOS Spaces involved.

- ⌘Tab only cycles through the windows of the current workspace
- Hold-and-release workspace switcher, in most-recently-used order
- Named workspaces that are created and deleted as you go
- Move windows between workspaces from the keyboard
- Custom ⌥ shortcuts to launch apps or open a new window of them
- Workspaces are saved and restored across restarts and reboots
- No SIP changes and no scripting addition: everything goes through the Accessibility API

## Requirements

- macOS 13 Ventura or later. Developed on macOS 26.
- Swift 5.9 or later: Xcode, or the Command Line Tools (`xcode-select --install`)
- Permission to control other apps' windows. HyprMac asks for it on first launch. On macOS 27.3 and later it's called **System & App Protection Override**; on earlier versions it's **Accessibility**.

## Keys

| Keys | Action |
|---|---|
| ⌘Tab / ⌘⇧Tab | Window switcher: cycles through the windows of the **current workspace** in most-recently-used order. Hold ⌘ and release it to pick. ← → also move, Esc cancels. |
| ⌥Tab / ⌥⇧Tab | Workspace switcher: workspace names in most-recently-used order, like ⌘Tab. Hold ⌥ and press Tab to step (↑ ↓ also work), then release to switch. Esc cancels. A quick tap goes back to the previous workspace. |
| ⌥, | Rename the current workspace. Enter saves and Esc cancels. Leaving the name empty resets it to its number. |
| ⌥L / ⌥H | The same switcher. L steps forward through recent workspaces and H steps back (a quick ⌥H jumps to the least recently used). |
| ⌥⇧L / ⌥⇧H | The same switcher in “Move window to” mode. Pick a workspace and release ⌥; the focused window moves there and you go with it. |
| ⌥N | New empty workspace |
| ⌥⇧N | New workspace that takes the focused window with it |

- A workspace is deleted as soon as you leave it while it is empty. Only the active workspace can ever be empty.
- New windows open in the active workspace.
- **Hidden apps leave their workspace.** When an app is hidden, its windows are taken out of their workspace. That happens with ⌘H, and also when apps such as Beeper or Discord hide themselves on ⌘W. When the app comes back, its windows open in the workspace you're on.
- If something else focuses a window in another workspace, HyprMac switches to that workspace. That includes a Dock click, a notification or `open`. You can turn this off with **Follow focus** in the menu.
- Workspaces are named `1`, `2`, … by position until you rename them.
- **The Dock is hidden while HyprMac runs.** HyprMac turns on Dock auto-hide with a very long delay, so the Dock never appears, and restores your own Dock settings when you quit. You can turn this off with **Hide Dock while HyprMac runs** in the menu.
- The menu bar shows the current workspace's name. Click it to see every workspace and its apps, to jump to one, or to rename the current one.

## Persistence

Workspaces are saved to `~/Library/Application Support/HyprMac/session.json`: their names, their order, which windows each one holds, and which workspace is current. When HyprMac starts, it puts windows back in three steps:

1. **Exact match.** Windows that are still open go back to their workspace by window ID. That's the case when you quit or rebuild HyprMac while your apps keep running.
2. **Best guess.** For saved windows that weren't found, HyprMac looks among the remaining windows for one from the same app. It prefers the same document, then the same title, then any window of that app. This covers apps you relaunched and reboots.
3. **Leftovers.** Windows that match nothing go into one new workspace with no name.

For the first minute after launch, windows that appear late are matched the same way, for example apps that are still opening at login. During that minute, a new window from an app that had a window saved in another workspace goes to that workspace instead of the current one.

Windows on another macOS Space or in a fullscreen app are only seen once you visit that Space.

## App shortcuts

Open **App Shortcuts…** from the menu bar to bind apps to your own keys:

- **Add App…** lets you pick any app. Click its shortcut field and press the keys. Every shortcut has to include ⌥, and ⌃, ⇧ and ⌘ are optional. HyprMac's own keys (⌥Tab, ⌥N, ⌥H, ⌥L, ⌥,) can't be used.
- With **New window / relaunch** off, the shortcut opens or focuses the app the same way clicking it in the Dock does.
- With it on:
  - If the app has a menu item that opens a new window, HyprMac uses it, so a fresh window opens in the current workspace. That covers *New Window* and its translations, and items like Finder's *New Finder Window*. Private or incognito windows are only used if nothing else matches.
  - Otherwise, HyprMac closes the app's windows and reopens it in the current workspace. The app isn't quit.

Shortcuts are saved and kept between launches.

## Install

```bash
git clone https://github.com/Aobies59/hyprmac.git
cd hyprmac
./build.sh
open /Applications/HyprMac.app
```

`build.sh` installs the app into `/Applications`. If HyprMac is already running, it quits it first and starts the new copy afterwards, so rebuilding is a single command. To install somewhere else, set `INSTALL_DIR`. To only build into `build/`, set it empty: `INSTALL_DIR= ./build.sh`.

HyprMac adds itself as a login item, so it starts automatically when you log in. Turn this off with **Launch at login** in its menu. The login item points to the app where it was when it registered. If you move the app, open it once from its new location.

The first launch asks for permission to control other apps' windows. HyprMac starts managing windows as soon as you grant it.

- **macOS 27.3 and later:** System Settings → Privacy & Security → **System & App Protection Override**. Allow HyprMac for all apps. If you limit it to chosen apps, windows of the other apps stay visible in every workspace. The plain Accessibility list is now only for assistive apps that Apple has approved, so HyprMac can't use it.
- **Earlier macOS:** System Settings → Privacy & Security → **Accessibility**.

**The blue menu bar indicator (macOS 27.3 and later).** macOS shows an indicator while an app uses System & App Protection Override, and HyprMac uses it all the time to move windows. To hide it for HyprMac, open System Settings → Privacy & Security → System & App Protection Override, click ⓘ next to HyprMac and turn off **Live Activities**. macOS asks for an administrator password. The indicator can still appear because of other apps.

> `build.sh` signs the app with your Apple Development (or Developer ID) certificate when you have one. macOS then keeps the permission across rebuilds. Without a certificate the build is ad-hoc signed, and you have to remove HyprMac from the permission list and add it again after every rebuild. To pick a specific certificate, set `SIGN_IDENTITY`.

## Uninstall / reset

1. Quit HyprMac from its menu. That puts every window back on screen and restores the Dock and ⌘Tab.
2. Turn off **Launch at login** in the menu before you quit, or remove HyprMac in System Settings → General → Login Items.
3. Delete `/Applications/HyprMac.app`.
4. Optionally remove its data:

```bash
rm -rf ~/Library/Application\ Support/HyprMac
defaults delete local.hyprmac
```

## Troubleshooting

- **The menu bar shows "⚠︎ Hypr".** HyprMac doesn't have permission to control other apps' windows. Allow it in System Settings → Privacy & Security → System & App Protection Override (Accessibility before macOS 27.3). HyprMac starts within a second.
- **A window is stuck off-screen.** Quit HyprMac from its menu: every window comes back. After a crash, launching HyprMac again restores the hidden windows.
- **The native ⌘Tab switcher or the Dock is gone after a crash.** Launch HyprMac and quit it from the menu. That restores both.
- **Debug log.** To see what the switchers do, turn on the log and restart HyprMac:

  ```bash
  defaults write local.hyprmac debugLog -bool true
  ```

  It's written to `~/Library/Logs/HyprMac.log`. Turn it off with `defaults delete local.hyprmac debugLog`.

## How it works

- **Hiding windows.** Windows outside the active workspace are moved to the bottom-right corner of the screen through the Accessibility API, the same technique AeroSpace uses. Their positions are saved and restored when you come back. This is instant and needs no SIP changes.
- **Hotkeys.** A `CGEventTap` catches the hotkeys. The native ⌘Tab switcher is turned off while HyprMac runs and turned back on when you quit.
- **Fullscreen games.** Games such as League of Legends take over the display: their window sits above everything and macOS keeps them in front. To switch away from one, HyprMac hides the game (it keeps running) and then focuses your pick. Choosing the game again, in ⌘Tab or by switching to its workspace, unhides it. Windows are brought forward through the window server, the way AltTab does it.
- **Quitting.** Quitting from the menu, or sending SIGTERM or SIGINT, puts every window back on screen. Hidden window positions are also saved to `~/Library/Application Support/HyprMac/`. If HyprMac crashes, the next launch restores those windows.

## Limitations

- Workspaces are global: switching changes every monitor at once.
- Native fullscreen windows live in their own Space and can't be moved, so they stay visible even outside their workspace. ⌘Tab still works from inside and outside them.
- Only windows of regular (Dock) apps are managed, plus windows that an app draws from a helper process (Steam).
- ⌘H no longer keeps an app's windows in their workspace: an unhidden app comes back in the current workspace. This is the price of handling apps that hide themselves on ⌘W.
- HyprMac uses a few private macOS APIs that are common among window managers: getting a window's ID from its Accessibility element, finding which Spaces a window is on, bringing a window to the front through the window server, and turning off the native ⌘Tab. A future macOS update could break them.
- The app isn't notarized. Build it yourself with `build.sh`.

## Project layout

```
Sources/HyprMac/
  main.swift              app delegate, menu bar item and menu
  WindowManager.swift     workspaces, window tracking, hiding and showing, focus, app-shortcut launching
  Session.swift           saving and restoring workspaces
  HotkeyTap.swift         global keyboard handling (CGEventTap)
  Switcher.swift          ⌘Tab window switcher overlay
  WorkspaceSwitcher.swift ⌥Tab workspace switcher overlay
  RenamePanel.swift       ⌥, rename popup
  ShortcutStore.swift     app shortcut model and storage
  ShortcutsWindow.swift   App Shortcuts settings window (SwiftUI)
  DockHider.swift         hides the Dock while running
  LaunchAtLogin.swift     registers the login item
  AX.swift                Accessibility and private API helpers
  DebugLog.swift          optional troubleshooting log
build.sh                  builds, signs and installs HyprMac.app into /Applications
```

## License

[PolyForm Noncommercial 1.0.0](LICENSE.md). You can use, modify and share HyprMac for any noncommercial purpose, including personal use, study, hobby projects, research, and use by charities, schools and government bodies. Commercial use isn't allowed.

Required Notice: Copyright 2026 Aobies59 (https://github.com/Aobies59/hyprmac)
