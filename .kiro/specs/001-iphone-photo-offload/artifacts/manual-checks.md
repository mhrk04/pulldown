# Manual / UI Checks: contract 001

Pulldown is a native SwiftUI app, so Playwright browser flows don't apply. These checks
are run by hand (MC-1 needs the user's real iPhone).

### MC-1: real iPhone end to end
1. Build and open `Pulldown.app`. Choose a folder on the external drive.
2. Connect the iPhone, unlock it and tap Trust. Allow the macOS permission prompt.
3. Verify: the plan sheet shows new / already / free space.
4. Choose Oldest 20 → Import. Verify 20 (±1 for a Live pair) files are under Originals/YYYY/YYYY-MM.
5. Unplug the cable mid-import of Oldest 50. Verify the "Import stopped" message.
6. Reconnect → Import Oldest 50 again. Verify that only the remainder is copied.
7. Free Up Space → read the dialog → confirm. Verify the photos are gone from the iPhone and are in Recently Deleted.
**Pass:** all of the above. **Screenshots:** the plan sheet, the progress, the stopped message, the confirm dialog.

### MC-2: iCloud-only
With Optimize iPhone Storage on, import. Verify that the summary explains the
iCloud-only count, and that those items are never offered for deletion.

### MC-3: empty states
No library, empty library, no device, 0 new, and a search with no results. Each shows
its own message and a next action.

### MC-4: locked phone
Connect a locked phone. Verify the "Unlock your iPhone and tap Trust" message, which
updates once the phone is unlocked.

### MC-5: detail and Quick Look
Open a photo, a video and a Live Photo. Verify that playback, metadata and Show in
Finder work, and that Space opens Quick Look.

### MC-6: keyboard
Space, Return, Cmd+F, Cmd+=, Cmd+-, Cmd+I, Cmd+Shift+R, arrow keys and Esc.

### MC-7: states and appearance
Hover, focus ring, disabled Import (no device), light and dark mode, VoiceOver reading
a grid cell.

### UI state sequences
- **Import → counts:** note the sidebar counts, import 5 → All +5, the month +5, and the session entry appears with 5.
- **Free up space → library unchanged:** delete from the device → the library counts are unchanged, and the eligible banner shows 0.
- **Rebuild → counts unchanged:** rebuild the index → every sidebar count is the same as before.
