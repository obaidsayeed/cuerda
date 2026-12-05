# Cuerda

Cuerda is a macOS menu-bar app. It puts a rope along the top of each screen.
Hang apps, files, screenshots and windows on it by dragging them there. Each
item shows a small picture of what is in it. Rest the pointer on an item to see
it bigger, and click to open it. It stays on the rope until you take it off.

The rope only points at things. Dropping a file on the rope never moves or
changes it. Dragging something off offers an alias or a copy, never a move.
Cuerda makes no network calls, and it keeps its pictures in memory only.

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
  the rope. The window minimizes, and a picture of it hangs on the rope.
- **Screenshots:** new screenshots hang on the rope by themselves. Turn this
  off in the menu with **Hang New Screenshots**.
- **Show the rope:** rest the pointer in the middle of the menu bar, or choose
  **Show Rope** from the menu.
- **Look:** rest the pointer on an item for half a second. A small window shows
  it bigger, with its name. Move along the rope to see the next item.
- **Open:** click an item or its small window. A file or app opens, and a
  window comes back to the screen. The item stays on the rope.
- **Take off:** drag an item off the rope, or right-click it and choose
  **Take Off the Rope**. A window that is still minimized comes back to the
  screen. With Stage Manager on, a window that Stage Manager keeps at the side
  of the screen stays there. A window's item also comes off when you close the
  window.

## Pictures

- An image shows the image. A file shows its first page if Quick Look can draw
  it. Other files, folders and apps show their icon.
- A window shows a picture of itself, taken as you hang it. This needs Screen
  Recording. Without it, a window shows as a card with its app's icon and its
  title.
- The small window of an open app shows the app's front window. This also
  needs Screen Recording.

## Permissions

| Permission | Why |
| --- | --- |
| Desktop folder | To see new screenshots on the Desktop. |
| Documents and Downloads folders | To show pictures of the files that you hang from these folders. |
| Accessibility | To minimize windows onto the rope and put them back. Cuerda asks the first time you hang a window. |
| Screen Recording | To show pictures of windows. Cuerda asks after you hang your first window. To allow it later, choose **Allow Window Pictures...** from the menu. macOS then asks you to quit and open Cuerda again. |

Without a developer certificate, the build is signed for this Mac only. macOS
then asks for Accessibility and Screen Recording again after each rebuild.
