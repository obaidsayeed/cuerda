# Cuerda

Cuerda is a macOS menu-bar app. It puts a rope along the top of each screen.
Hang apps, files, screenshots and windows on it by dragging them there. Each
item shows a small picture of what is in it. Rest the pointer on an item to see
it bigger, and click to open it. It stays on the rope until you take it off.

![A PDF, a picture and a window are dragged up to the rope. The pointer rests on each item, a click brings the window back, and the picture comes off the rope](docs/demo.gif)

*A recording of the app. The GIFs further down are animated mock-ups, made in
the browser. [Play the whole mock-up demo](https://obaidsayeed.github.io/cuerda/).*

The rope only points at things. Dropping a file on the rope never moves or
changes it. Dragging something off offers an alias or a copy, never a move.

## Install

Cuerda needs macOS 14 or later.

### Download

1. Download `Cuerda-<version>.zip` from the
   [latest release](https://github.com/obaidsayeed/cuerda/releases/latest).
2. Open the zip, and move `Cuerda.app` to your Applications folder.
3. Open Cuerda. Apple has not checked (notarized) this app, so macOS stops it
   the first time. Go to **System Settings > Privacy & Security**, and click
   **Open Anyway** for Cuerda.

If you use Terminal, you can do step 3 with this command instead:

```bash
xattr -dr com.apple.quarantine /Applications/Cuerda.app
```

The download runs on Apple silicon and Intel Macs. Each release is signed
with the same certificate, so macOS keeps Cuerda's permissions when you
update it.

### Build it yourself

You need Apple's build tools (Xcode or the Command Line Tools).

```bash
git clone https://github.com/obaidsayeed/cuerda.git
cd cuerda
bash install.sh
```

This builds the app, puts it in `~/Applications`, and opens it. To only build
it, run `bash scripts/build-app.sh`. The app goes to `build/Cuerda.app`.

Your own build is signed for your Mac only, so macOS asks for the permissions
again after each rebuild. To stop this, run
`bash scripts/make-signing-certificate.sh` once. It makes a free certificate
named "Cuerda" in your keychain, and each build is then signed with it.

## Using it

### Hang things on the rope

- **A file or app:** drag it toward the top of the screen. The rope comes
  down. Let go near the rope.
- **A window:** drag the window by its title bar down a little, then up to the
  rope. The window minimizes, and a picture of it hangs on the rope.
  With Tesela (a window tiling app) also open, hold
  **Option** during the drag. A plain drag is then for Tesela, and the rope
  stays up.
- **Screenshots:** new screenshots hang on the rope by themselves. Turn this
  off in the menu with **Hang New Screenshots**.

### Look and open

- **Show the rope:** rest the pointer in the middle of the menu bar, or choose
  **Show Rope** from the menu.
- **Look:** rest the pointer on an item for half a second. A small window shows
  it bigger, with its name. Move along the rope to see the next item.
- **Open:** click an item or its small window. A file or app opens, and a
  window comes back to the screen. The item stays on the rope.

![A click on the small window brings the window to the screen, and its card stays on the rope](docs/demo-open.gif)

### Take things off

- **Take off:** drag an item off the rope, or right-click it and choose
  **Take Off the Rope**. A window that is still minimized comes back to the
  screen. With Stage Manager on, a window that Stage Manager keeps at the side
  of the screen stays there.
- **Close a window:** its item comes off the rope by itself.
- **Quit Cuerda:** hidden windows go back on the screen. When Cuerda opens
  again, their cards come back on the rope if the windows are still open.

![Take Off the Rope from the right-click menu, then a file dragged off the rope onto a window](docs/demo-take-off.gif)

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

## Privacy

- Cuerda makes no network calls.
- It keeps the pictures of files and windows in memory only.
- It saves what hangs on each rope in its preferences, so it comes back when
  Cuerda opens again: files, apps, and for each window its number and title.
  It never saves pictures. After a restart, a window's card shows its app's
  icon and its title until Cuerda can take a new picture.
- It writes short notes about what it does to the macOS log. It hides window
  titles and file names there.

## Limits

- Apple has not checked (notarized) the download, because that needs a paid
  Apple Developer account. macOS asks you to allow Cuerda the first time you
  open it, and possibly again after an update.
- The Intel version is built and signed, but it is not tested on an Intel Mac.
- With Stage Manager on, macOS can keep a hung window at the side of the screen
  instead of minimizing it. Cuerda then leaves the window there.
- Cuerda uses one private macOS call, `_AXUIElementGetWindow`, to match a window
  from Accessibility to the same window in the window server. Other window
  tools use it too, but a new version of macOS can change it.
- Cuerda is built for macOS 14 and later, but it is tested only on macOS 27.

## How it works

Cuerda is a Swift package with no other packages. It uses AppKit, the
Accessibility API, ScreenCaptureKit and Quick Look.

| File | What it does |
| --- | --- |
| `AppDelegate.swift` | Keeps a rope on every screen and coordinates them: drags, the menu bar, screenshots and hanging windows. |
| `RopeController.swift` | One screen's rope: it comes down and goes up, decides when the strip takes the mouse, and shows the small window. |
| `RopeView.swift` | Draws and animates one rope. It is the drag source and the drop target for what hangs on it. |
| `RopePhysics.swift` | A Verlet rope of 41 points with both ends held. It moves in steps, 60 times a second. |
| `RopeModel.swift` | What hangs on one rope, in order, and saving it. |
| `Items.swift` | The items and their pictures: icons, Quick Look pages and image thumbnails. |
| `Preview.swift` | The small window: when it opens, where it goes, and what it shows. |
| `Windows.swift` | Minimizes windows onto the rope and puts them back, with the Accessibility API. |
| `WindowPicture.swift` | Takes pictures of windows with ScreenCaptureKit. |
| `DragWatcher.swift` | Notices drags of files and windows anywhere on the Mac. |
| `ScreenshotWatcher.swift` | Watches the screenshot folder for new screenshots. |
| `Support.swift` | Small helpers: menu items, settings and screen coordinates. |

## Develop

```bash
swift build
swift test
```

The tests check the window states, when and where the small window opens, the
pictures, and the rope's model.

To make a release zip, run `bash scripts/make-release.sh`. It needs the
"Cuerda" certificate and a clean working tree.

`docs/demo.gif` is a recording of the app. The mock-up demo is
`docs/index.html`. Open it in a browser to play it. The other GIFs in `docs/`
show parts of this page.

## License

MIT. See [LICENSE](LICENSE).
