# Cuerda

Cuerda is a macOS menu-bar app. It puts a rope along the top of each screen.
Hang apps, files, screenshots and windows on it by dragging them there. Take
them off again by dragging them away or clicking them.

The rope only points at things. Dropping a file on the rope never moves or
changes it. Dragging something off offers an alias or a copy, never a move.
Cuerda makes no network calls.

## Install

Cuerda needs macOS 14 or later and Apple's build tools (Xcode or the Command
Line Tools).

```bash
bash install.sh
```

This builds the app, puts it in `~/Applications`, and opens it. To only build
it, run `bash scripts/build-app.sh`. The app goes to `build/Cuerda.app`.

## Using it

- **Hang a file or app:** drag it toward the top of the screen. The rope comes
  down. Let go near the rope.
- **Hang a window:** drag the window by its title bar down a little, then up to
  the rope. The window minimizes, and a card hangs on the rope.
- **Screenshots:** new screenshots hang on the rope by themselves. Turn this
  off in the menu with **Hang New Screenshots**.
- **Show the rope:** rest the pointer in the middle of the menu bar, or choose
  **Show Rope** from the menu.
- **Open:** click an item. A window card puts the window back.
- **Take off:** drag an item off the rope, or right-click it and choose
  **Take Off the Rope**.

## Permissions

| Permission | Why |
| --- | --- |
| Desktop folder | To see new screenshots on the Desktop. |
| Accessibility | To minimize windows onto the rope and put them back. Cuerda asks the first time you hang a window. |

Without a developer certificate, the build is signed for this Mac only. macOS
then asks for Accessibility again after each rebuild.
