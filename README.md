# Teleprompter for macOS

Includes the latest ready-to-run app, full Swift source, build scripts, and keyboard tests.

## Run

Copy `Teleprompter.app` to your Applications folder and open it.
The app is locally signed, not notarized. If macOS blocks it, use
System Settings > Privacy & Security > Open Anyway for this app.

The glass panel drops from the screen's top edge and surrounds the notch.
The physical camera cutout cannot display content. Resize from the edges.
On displays without a notch, the panel attaches to the top center.

The main controls are Backward, Play/Pause, Forward, Hide, and Settings.
Forward and Backward move one visible page. Shortcut labels are shown below
the controls. Speed, text size, opacity, script editing, and restart are in Settings.
Scripts and preferences are saved locally.

## Keyboard shortcuts

All shortcuts below use Control + Option:

| Key | Action |
| --- | --- |
| Space | Play / Pause |
| Up arrow | Backward one page |
| Down arrow | Forward one page |
| H | Hide / Show |
| Comma | Settings |
| E | Edit script / Done editing |
| R | Back to top |
| Minus / Equals | Decrease / Increase text size |
| Left / Right arrow | Decrease / Increase opacity |

Tab and Shift-Tab navigate controls. Enter or Space activates focused buttons.
Arrow keys adjust focused sliders in Settings. Escape hides the focused window.
Focus outlines are intentionally disabled.

## Build and test

Requires the macOS 26 SDK and Apple's Swift compiler (Xcode or Command Line Tools).
The included binary is for Apple silicon. Building on an Intel Mac produces an
Intel binary. Native Liquid Glass requires macOS 26; older systems use a blur fallback.

```sh
bash build.sh
open build/Teleprompter.app
bash test.sh
```

Tests launch a temporary GUI app and require an active macOS desktop session.

## Screen sharing

The app requests window capture exclusion. Modern capture apps can ignore this
setting, so invisibility in recordings or calls is not guaranteed.
Test with your actual screen-sharing app before presenting.
