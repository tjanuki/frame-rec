# FrameRec

A tiny macOS menu bar app for recording an area of the screen with one shortcut.

macOS's ⇧⌘5 remembers your last area, but you still have to open its toolbar and click **Record** each time.
FrameRec starts recording from a single hotkey, either for a freshly selected area or for the same fixed
area as last time.

## Shortcuts

| Hotkey | Action |
| --- | --- |
| **⇧⌘6** | Drag to select an area. Recording starts as soon as you release (like ⇧⌘4). Esc or right-click cancels. |
| **⇧⌘7** | Show the **last** area with everything else dimmed (like ⇧⌘5). Adjust it if needed, then click **Record** or press Enter. Press **⇧⌘7 twice** to record the last area immediately. |
| **⇧⌘6 / ⇧⌘7 while recording** | Stop and save. The **Stop** button next to the area and the red menu bar icon also stop. |

While adjusting (⇧⌘7):

- drag inside the area to **move** it (size is kept)
- drag an edge or corner to **resize** it
- drag outside to draw a **new** area
- double-click inside, Enter, or **Record** to start; Esc or **✕** to cancel

While recording:

- a red dashed frame marks the area, with a **Stop** button and timer next to it
- the outside stays dimmed (optional) and click-through, so you can keep working
- none of the app's own UI (dimming, frame, toolbar) appears in the movie

## Output

- `Screen Recording <date> at <time>.mov` (H.264, or HEVC for areas larger than 4K), 60 fps, at full Retina resolution.
  Video only; no audio.
- Saved to the same folder as macOS screenshots (Desktop by default), or the folder chosen with **Save to…**.
- By default Finder opens with the new file selected.

## Menu bar options

Show Mouse Pointer · Dim Outside Area While Recording · Reveal in Finder After Recording · Save to… ·
Open Recordings Folder · Launch at Login · Record Last Area Now (no adjusting step)

## Requirements

- macOS 15 or later (uses ScreenCaptureKit's `SCRecordingOutput`)
- Xcode or the Command Line Tools (`swiftc`); no Xcode project is needed

## Build and install

```sh
./build.sh           # → build/FrameRec.app
./build.sh install   # → ~/Applications/FrameRec.app, then launches it
```

On first launch, macOS asks for **Screen & System Audio Recording** permission
(System Settings → Privacy & Security). Grant it, then quit and reopen FrameRec.

**Code signing:** `build.sh` signs with the first `Apple Development` identity in your keychain, so the permission
survives rebuilds. Use a different identity with `CODESIGN_IDENTITY="…" ./build.sh`. Without one, the app is
ad-hoc signed, and you have to grant the permission again after every rebuild.

## Customizing the hotkeys

Hotkeys are registered globally via Carbon's `RegisterEventHotKey` (no Accessibility permission needed), so they
take priority over app shortcuts. For example, ⇧⌘7 replaces "numbered list" in Slack, Notes and Google Docs.
To change them, edit the `register(keyCode:modifiers:)` calls in `Sources/AppDelegate.swift` (plus the
matching menu `key:` labels), then run `./build.sh install`.

## Scripting

`FrameRec --select` / `--adjust` open the ⇧⌘6 / ⇧⌘7 UI on launch.

## Source layout

| File | Purpose |
| --- | --- |
| `Sources/AppDelegate.swift` | Menu bar item, hotkeys, settings, recording flow |
| `Sources/Selection.swift` | ⇧⌘6 drag-to-select overlay |
| `Sources/RegionSession.swift` | ⇧⌘7 adjustable area, recording frame, floating toolbar |
| `Sources/Recorder.swift` | ScreenCaptureKit stream → `.mov` file |
| `Sources/HotKeys.swift` | Global hotkey registration |
| `Resources/AppIcon-1024.png` | App icon source; `build.sh` turns it into `AppIcon.icns` |
