# Pulldown

## What Pulldown does

Pulldown is a Mac app that copies the photos and videos stored on your iPhone to a folder you choose, on your Mac or an external drive. It connects over a USB cable. It remembers what it has already copied, so each import only copies new items. You can browse and search the copied photos in the app, even with the iPhone unplugged. When items are safely on the drive, Pulldown can delete them from the iPhone to free space, but only after you confirm.

## Requirements

- macOS 14 or later.
- Swift 6 Command Line Tools. Xcode is not needed. Install the tools with `xcode-select --install`.
- A USB cable that carries data. Some charging-only cables don't.

## Build and open

Run these in Terminal, from the Pulldown folder.

Once, after you first download the project:

```sh
scripts/install-hooks.sh
```

Each time you want a fresh build:

```sh
scripts/bundle.sh
open build/Pulldown.app
```

`scripts/bundle.sh` builds the app in release mode and puts it in `build/Pulldown.app`. You can drag that app to your Applications folder if you like.

## First run

1. Open Pulldown and click **Choose Library Folder…**.
2. Pick any folder on your Mac or an external drive. Pulldown creates a folder named **Pulldown Library** inside it. If that folder already holds a Pulldown library, Pulldown opens it instead.
3. Connect the iPhone with the cable, straight into a port on the Mac. Don't go through a hub or dock.
4. Unlock the iPhone. If it asks "Trust This Computer?", tap **Trust** and enter your passcode.
5. If macOS asks for permission to access the iPhone or the drive, allow it.

The toolbar shows the iPhone's status. "Unlock your iPhone and tap Trust" means step 4 is not done yet. When the iPhone's name appears, it is ready.

To switch to another library later, use **File > Choose Library…** (Cmd+Shift+O).

## Importing

1. Click **Import** in the toolbar (or press Cmd+I).
2. Pulldown reads the iPhone and shows how many items are new and how many are already in the library. It also shows the destination folder and the free space on the drive.
3. Choose what to copy:
   - **Everything**: all new items.
   - **Oldest**: the oldest N new items, by date. Items already in the library don't count toward N. A Live Photo counts as one item.
4. Click **Start**.

If the drive doesn't have enough space, Pulldown won't start. It tells you how much space is missing. Sizes include Live Photo videos.

While the import runs, you see the item count, the amount copied, the speed and the time left. **Stop** is safe at any time. Every item already copied stays in the library.

If the cable comes loose, the import ends and a banner says how many items were copied. Reconnect the iPhone and click **Import** again. Pulldown continues with the items that are left. At most the one item that was being copied at that moment is copied again.

Running Import on an iPhone with nothing new copies nothing.

## Live Photos

On the iPhone, a Live Photo is a photo with its short video attached. A photo you edited on the iPhone also has an edit file (`.AAE`) attached. Pulldown copies these files with the photo, into the same folder and under the same name: `IMG_1234.HEIC`, `IMG_1234.MOV` and `IMG_1234.AAE`. If one of them can't be copied or checked, none of them is kept, and the photo shows up as failed in the import summary. The next import tries it again.

The browser shows a Live Photo once, with **Play Live** for the video. Edit files are kept in the folder but not shown.

Deleting a photo on the iPhone also deletes its video and edit file. So Free Up Space offers a photo only when all of its files are in the library, and it checks all of them before deleting. If you edit the photo on the iPhone after the import, Pulldown doesn't delete it.

## iCloud-only photos

If "Optimize iPhone Storage" is on, some photos live only in iCloud, not on the iPhone. Pulldown does not download from iCloud. It skips these items and lists them in the import summary under **Show files**, marked "iCloud only". They are never offered for deletion.

Pulldown remembers these items. The next import's count line shows them separately as "K not on this iPhone"; they are not counted as new. **Oldest N** skips them. **Everything** retries them after all new items, and they are left out of the size estimate and space check. Once a retry succeeds, the item leaves the list. The list is kept only in the library index, so **Rebuild Index** does not restore it: after a rebuild, these items show up as new again.

Tip: on the iPhone, go to **Settings > Apps > Photos > Transfer to Mac or PC** and choose **Keep Originals**. Otherwise the iPhone may convert photos and videos (for example HEIC to JPEG) while sending them. Pulldown imports either way, and shows a reminder when it notices converted files.

## Free Up Space

When items on the connected iPhone are safely in your library, a banner says "N items (size) on this iPhone are safely in your library." Click **Free Up Space…** in the banner or toolbar.

What "safe" means:

- The item has been copied and checked when it was imported.
- Right before deleting, Pulldown reads the library file again and checks its checksum (SHA-256). If the file is missing or has changed, that item is not deleted.
- A Live Photo's video and a photo's edit file must be in the library and pass the same check, because the iPhone deletes them with the photo (see [Live Photos](#live-photos)). The size shown includes them.

One action deletes every eligible item. You can't pick a subset.

> **Warning:** If iCloud Photos is on, deleting from the iPhone also deletes the items from iCloud and from your other devices.

The confirmation dialog repeats this warning and shows the count and size. Nothing is deleted until you click **Delete from iPhone**.

Deleted items go to **Recently Deleted** in the iPhone's Photos app. They stay there for 30 days before the space is actually freed. To free space sooner, empty Recently Deleted on the iPhone.

After deleting, Pulldown shows what was deleted and lists any items it skipped or that failed.

## Browsing

- **Sidebar**: All, Photos, Videos and Live Photos; then Years (open a year to see its months); then Devices and Imports. Each row shows a count.
- **Search**: the search field in the toolbar finds items by file name, camera, device name or date text.
- **Grid**: thumbnails grouped by day, newest first. Click to select; double-click to open.
- **Detail**: a large preview with date, size, dimensions, camera, device and import. Videos play in place. Live Photos have **Play Live**. Use **Show in Finder** or **Open With Default App** to work with the file.

Browsing needs only the drive. The iPhone doesn't have to be connected.

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| Arrow keys | Move the selection in the grid |
| Space | Quick Look the selected item (press again to close) |
| Return | Open the selected item in the detail view |
| Esc | Close the detail view |
| Cmd+I | Import |
| Cmd+= / Cmd+- | Larger / smaller thumbnails |
| Cmd+Shift+R | Show the selected item in Finder |
| Cmd+Shift+O | Choose Library… |

## Library layout on disk

```
Pulldown Library/
  Originals/
    2026/
      2026-11/
        IMG_1234.HEIC
        IMG_1234.MOV        (video half of a Live Photo, same name)
        IMG_1234.AAE        (edit file of the same photo, if it was edited)
        IMG_1234-1.HEIC     (a different photo with the same name)
  .pulldown/                (hidden; Pulldown's own data)
    library.json            (library ID and version)
    index.sqlite            (the index database)
    manifest.jsonl          (plain-text record of every import and deletion)
    thumbs/                 (thumbnail cache)
    incoming/               (files being copied; cleared on open)
```

Photos are sorted into year and month folders by the date they were taken. If a photo has no date, the file date is used. File names are kept. A `-1`, `-2` and so on is added only when two different files would have the same name. A photo, its video and its edit file always get the same suffix.

The originals are plain files in normal folders. You can open, copy or back them up in Finder without Pulldown. Pulldown never changes them. A photo without attached files is never stored twice, even if it comes from a second iPhone. A Live Photo that is already in the folder under the same name with the same bytes is reused, not copied again.

## Rebuild Index

If the index looks wrong, or the `index.sqlite` file was lost, choose **Library > Rebuild Index…** and confirm.

Pulldown first reads `.pulldown/manifest.jsonl` to restore which items came from which iPhone, the import history and past deletions. Then it walks the `Originals/` folder and adds any file the manifest doesn't mention. Your photos and videos are not changed. When it finishes, it shows how many items came from the manifest, how many were added from `Originals/`, how many manifest lines it couldn't read, and how many files are missing.

Because the manifest is restored, the next import still recognizes items that were already copied.

## Troubleshooting

### Pulldown doesn't see the iPhone

1. Check that the Mac sees the iPhone at all. In Terminal, run:

   ```sh
   ioreg -p IOUSB -w0 | grep -i iphone
   ```

   If this prints nothing, the problem is the connection, not Pulldown.
2. Plug the cable straight into the Mac, not into a hub, dock or monitor.
3. Try another cable. It must be a data cable, not charge-only.
4. Unlock the iPhone and tap **Trust** if asked. If you tapped "Don't Trust" before, unplug and reconnect, or reset it on the iPhone in **Settings > General > Transfer or Reset iPhone > Reset > Reset Location & Privacy**.

### "Library drive not connected"

Pulldown remembers the library's drive. This message means that drive is not mounted. It names the drive it expects. Connect that drive and Pulldown opens the library. To use a different library instead, choose **File > Choose Library…**.

## Developers

### Tests

```sh
swift test
```

The tests use Swift Testing. XCTest is not available without Xcode. With only the Command Line Tools, Swift Testing needs its macro plugin path, so each test target in `Package.swift` passes `-plugin-path /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`. If your tools live elsewhere, change that path.

### Module layout

| Module | Folder | Contents |
| --- | --- | --- |
| `PulldownCore` | `Sources/PulldownCore` | Library layout, SQLite index (system `sqlite3`), manifest, hashing, metadata, import planner and executor, deletion, browser queries, thumbnails. No ImageCaptureCore. |
| `PulldownDevice` | `Sources/PulldownDevice` | ImageCaptureCore adapter behind the `PhotoSource` protocol, and the device monitor. |
| `PulldownAppCore` | `Sources/PulldownAppCore` | `AppModel` (app state), `DemoPhotoSource`, grid navigation. |
| `Pulldown` (executable) | `Sources/PulldownApp` | The SwiftUI app: windows, views, menus, launch flags, probe. |

Tests are in `Tests/PulldownCoreTests`, `Tests/PulldownDeviceTests` and `Tests/PulldownAppCoreTests`. Most behavior is tested against a fake iPhone and temporary library folders.

### Hidden launch flags

These are for verification and demos. Pass them to the binary, for example `build/Pulldown.app/Contents/MacOS/Pulldown --fake-device 50`.

- `--fake-device <n>`: use a simulated iPhone with n items instead of a real one.
- `--fake-disconnect-after <k>`: the simulated iPhone "unplugs" after k downloads.
- `--fake-delay-ms <ms>`: each simulated download takes this long (default 0, or 400 with `--auto-flow progress`).
- `--library-defaults-suite <name>`: store the library location in a separate `UserDefaults` suite.
- `--library <parent path>`: create or open `<parent path>/Pulldown Library` at launch, without the folder picker.
- `--seed-demo <n>`: import n generated photos once the library is ready (repeat runs add nothing). Requires `--fake-device`.
- `--open-first-item`: open the detail view for the newest item after launch.
- `--appearance dark|light`: force dark or light mode.
- `--snapshot <png path>`: save the main window (or its open sheet) as a PNG after a delay.
- `--snapshot-delay <seconds>`: delay before `--snapshot` (default 6).
- `--auto-flow <step>`: run the import or free-up flow without input, then snapshot. Steps: `plan`, `progress`, `interrupted`, `resume`, `freeup`, `freeup-result`.

Note: `--auto-flow freeup-result` really deletes. Use it only with `--fake-device`.

### Device probe

```sh
build/Pulldown.app/Contents/MacOS/Pulldown --probe
```

A read-only check against a real iPhone. It waits up to 60 seconds for the iPhone, prints catalog counts, file types, sizes and dates, Live Photo video and edit file totals, and downloads the smallest photo to `/tmp/pulldown-probe` (deleted afterwards). It never deletes or changes anything on the iPhone. It exits with 0 when it read a non-empty catalog, otherwise 1.

### Commits and tags

`scripts/install-hooks.sh` installs a `commit-msg` hook that puts a running number in front of each commit message, for example `#045 [specship] ...`. Each finished milestone has a tag.

```sh
git log --oneline
git tag -n
```

## Status

All features are built and tested against a simulated iPhone. Testing with a real iPhone is still pending.

## License
Pulldown is licensed under the [GNU AGPL-3.0](LICENSE). Commercial use is allowed, but you must publish the source of any version you distribute or run as a network service. If you need to use Pulldown in closed-source software, see [COMMERCIAL-LICENSE.md](COMMERCIAL-LICENSE.md) for a paid commercial license.
