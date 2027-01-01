# Naveway

[开发交接](docs/HANDOFF.md) · [109 项验收进度](docs/ACCEPTANCE-109.md) · [固定版复核](docs/ACCEPTANCE-FIXED-76.md) · [前轮 76 项记录](docs/ACCEPTANCE-76.md) · [78 项记录](docs/ACCEPTANCE-78.md) · [79 项记录](docs/ACCEPTANCE-79.md) · [83 项记录](docs/ACCEPTANCE-83.md) · [87 项记录](docs/ACCEPTANCE-87.md)

**Many capabilities. One harmonious whole.**

Naveway is a macOS utility platform designed to bring everyday tools together into a coherent, unified experience.

Inspired by the philosophy of the Tao Te Ching, Naveway embraces the relationship between capability and simplicity. Its name combines *nave*, the central hub of a wheel, with *way*, a path or method.

Just as the spokes of a wheel converge around a central hub, independent utilities come together within Naveway to form a harmonious whole.

Rather than adding more complexity to your digital life, Naveway aims to make powerful capabilities accessible, intuitive, and unobtrusive.

**More capability. Less complexity.**

### Philosophy

> 三十辐共一毂，当其无，有车之用。
>
> 故有之以为利，无之以为用。
>
> — Tao Te Ching, Chapter 11

We believe that the value of a tool lies not only in what it provides, but also in the space and freedom it leaves for its user.

Naveway is built around five principles:

- Unity
- Simplicity
- Restraint
- Harmony
- Evolution

Powerful capabilities should not come at the cost of clarity.


## Install Naveway on Mac

Open **Naveway.dmg** and drag **Naveway** onto **Applications**. Eject the disk image, then open Naveway from Applications. Quit any previous copy before replacing it. For local development with an existing fixed installation, keep using its original path as described below.

**Naveway.zip** contains the same signed application. If you prefer the ZIP, expand it and move Naveway to Applications. These are local test builds. The packaging scripts do not notarize them.

## Build from source

macOS CI builds with Xcode 26.6. For a local build, use a Swift toolchain and macOS SDK that provide SwiftUI’s `@ViewState` and the ScreenCaptureKit recording APIs. The app runs on macOS 14 or later. The system translation panel requires macOS 14.4 or later and language availability depends on macOS.

```sh
git clone https://github.com/spider-man-peter-park/naveway.git
cd naveway
./scripts/build-app.sh --archive-only
open build/Naveway.dmg
```

Packaging produces `build/Naveway.dmg` first in the delivery list and `build/Naveway.zip` as an alternative. It prints both SHA-256 checksums. The first build uses Python 3 and pip to download three hash-pinned wheels into `.build/dmg-tools`. Subsequent builds can reuse them offline. [dmgbuild](https://pypi.org/project/dmgbuild/) writes the Finder layout without requesting Finder automation access. The [installer artwork](Brand/Installer/README.md) is bundled at 1× and 2×.

Use `./scripts/build-app.sh` for an app-only development build and `./scripts/archive-app.sh` to package an existing app. Both archive commands accept an output directory. The archive-only build does not replace the installed app. Packaging checks the ZIP's contents, signature and resources, then uses that verified bundle for the DMG. A read-only mount checks the disk image, signed application, Finder layout and Applications link before either file is published locally.

## Update a fixed local installation

To build from source and check an existing copy in place, pass the directory containing `Naveway.app`. The first command only checks the staged build. Run the second after a successful check and a normal quit.

```sh
./scripts/build-app.sh --verify-update build
./scripts/build-app.sh --update-existing build
```

Both commands require an existing installation. The regular app-only build also checks an existing copy before replacing it. Each verifies the new bundle against the installed app’s designated requirement and checks the reverse direction. A mismatch stops the update before the new executable runs. Compatible builds use the archive installer’s lock and atomic exchange. Neither command creates a signing identity, grants a privacy permission or resets a grant.

An ad hoc signature can pass this check for an identical copy. Rebuilding different code changes its code directory hash, even at the same path with the same bundle identifier. Keep the existing installation if a new grant is currently out of scope. [Apple’s explanation of code identity](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)

For repeated local testing, run `bash scripts/setup-local-signing.sh` once. This saves a local code-signing identity in your login keychain and configures the build script to reuse it. Build the installer and install it at the same `build/Naveway.app` path each time. When switching from an older ad hoc build, grant screen recording to the newly signed copy in System Settings. Subsequent builds reuse the same bundle identifier and signing certificate. Set `NAVEWAY_SIGNING_IDENTITY` to select an existing signing identity explicitly. [Apple designated requirements](https://developer.apple.com/documentation/Technotes/tn3127-inside-code-signing-requirements)

Set `NAVEWAY_DMG_SHA256` to the expected checksum from the package build or validation log. To check a trusted local disk image while Naveway is running, use the following command. All three commands also accept the ZIP with its own checksum.

```sh
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256" --verify-only
```

The check verifies the checksum, archive layout, signature and resources in temporary storage. It runs the package’s resource checker. If the destination already contains Naveway, both signing requirements must match. The destination and the running app stay unchanged.

To confirm which local build is installed, use `--verify-installed`. Two different builds can share a signing identity. This check also compares all bundle paths, regular file contents and executable bits with the verified package. It reports the first difference and fails if there is no installed copy. File dates and extended attributes are outside the comparison.

```sh
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256" --verify-installed
```

To install, quit Naveway and run the command below. It repeats the checks and atomically replaces the bundle at `build/Naveway.app`. Both commands accept `--output` to specify the directory that contains the app.

```sh
python3 scripts/install-app.py build/Naveway.dmg "$NAVEWAY_DMG_SHA256"
open build/Naveway.app
```

On first launch, choose a language and a tool in **Getting Started**. Each topic explains which macOS permissions it uses and shows their current status. Opening the guide does not request access. You can revisit it from **Help → Getting Started**. Existing profiles keep their startup behavior.

The menu-bar mark opens any tool directly. Use the Tools menu or a configured shortcut to open Quick Translation or Quick OCR. Open Settings → Permissions to review macOS access for capture, Accessibility, microphone, Photos and notifications. Capture and recording tools show a permission notice when access is missing. Only **Request Access** initiates a screen recording request. Shortcuts, scripts, OCR, pixel measurement and recording check the existing grant. After changing access in System Settings, return to Naveway to refresh the notice. If a notification request is still in progress, the guide and visible permission notices follow that decision. You can use **Refresh status** in **Settings → Permissions** to check again.

Use **Command-P** in Quick Translation or Quick OCR to pin or unpin the window. Quick OCR starts pinned. An unpinned window closes when you click outside it. Its menus, attached sheets, ongoing work and active input-method composition keep it open. When you cancel a screenshot selection, Quick Translation preserves your draft and ignores the click that ended the selection.

Quick OCR starts with Apple Vision. Right-click the service picker to manage OCR services, or the options menu to open **Settings → OCR**. Both commands are also in the options menu. For a service with line positions, choose **Reconstruct with Naveway** to join nearby lines locally. Use **Append OCR** to keep earlier results. If only some files failed, Command–R retries those files in place. Editing the text clears the pending retry. Quick OCR and the Text page use the same recognition mode and paragraph preferences. Each keeps its own append and copy controls. On the Text page, use **Retry Failed Images** to fill in missing results. Changing recognition options clears that action. In Quick OCR, a changed mode or layout switches the next retry to **Retry Recognition** for the entire batch.

In Quick Translation, choose **Translate Screenshot…** beside the pin to select a region or window. The button asks before replacing existing input. Cancelling the selection or failing to recognize text restores the previous input and pin. To change recognition, open **Settings → Translation → Screenshot Translation**.

In **Settings → Translation → Quick Windows**, set **Selection Input Box** and **Screenshot Input Box** independently. Both initially follow the existing input box preference. Each can also start expanded, start collapsed or remember its own last state.

On macOS 15 or later, **Translation Actions → Automatically Copy Translation** copies the final result and leaves Quick Translation open. This option starts off. With several services, only the first automatic service at submission can copy its result. If the clipboard changes while you wait, Naveway preserves the new contents and offers **Copy Translation**.

Use the history button beside **Read Original** to open recent translations, or right-click it for favorites. Search uses the full original, translation, dictionary and service name within the selected list. A preview shows the matching passage. **Export Matches as Markdown…** saves the complete matching entries from that list. Clear the search to export a whole list. With automatic history off, a newly starred translation appears only in favorites.

On macOS 15 or later, choose **Multiple Services** in Quick Translation and open **Manage Services** to select and order up to 12 services. Review the destinations shown above **Translate** before pressing Return. Pinned and on-demand services receive the text only when you click them individually. Cancel a request on its card or use **Cancel Translation** above the results to stop all pending requests. Cancelled cards keep their place. Use the retry arrow on one card to send the same text and language direction to just that service. A retry of the original primary service can enter history, but does not resume the cancelled automatic copy. Select a single service to leave this mode.

Open **Translation Actions → Pinned Services → Manage Pinned Services** to search by name, alias or plugin ID. This search and **Add a Service** both accept Chinese names and space-separated terms. For example, search for **彩云小译** or **新加坡 Qwen-MT**. Provider labels and saved IDs stay the same. Check services to pin them, clear the search to change the button order, or uncheck a service to remove it. These changes do not send any text. Unpinning restores the service’s saved behavior for the next Multiple Services submission.

In Settings → General → Startup, enable **Menu Bar Only** to hide the Dock icon and start with the workspace closed. Choose **Open Workspace** in Startup settings or the Naveway menu bar item, or reopen the app. The status items use the saved monitoring and refresh settings while the workspace is closed.

**Launch Naveway at login** is optional. If the registration needs approval, Startup settings link to Login Items in System Settings. The executable inside the installed app can report its own registration without opening another workspace. Pending approval reports `requiresApproval` with `launchAtLogin` set to `false`.

```sh
build/Naveway.app/Contents/MacOS/Naveway --login-item-status
```

To remove Naveway from Login Items before uninstalling, turn off **Launch Naveway at login**. If the interface is unavailable, run `build/Naveway.app/Contents/MacOS/Naveway --unregister-login-item` on its own. The command checks that macOS reports `notRegistered`. An upgrade at the same path does not need this step.

| Module | What you can do |
| --- | --- |
| Capture | Capture one or more windows or a selected display, take scrolling screenshots, annotate and pin images, or record a screen, application, region or audio track. Video drafts support MP4 and MOV. |
| OCR & Translate | Recognize screen or image text, translate a selection in place, compare providers, read streaming results and save favorites. Formatted documents support offline math, tables and diagrams. |
| Service Plugins | Install external Bob translation, OCR and speech packages or add a bundled service adapter. Choose permitted hosts, supply provider credentials, validate supported settings and review plugin updates before installation. General chat adapters offer [custom prompts](Integrations/ServicePlugins/README.md#custom-prompts) with role and user instructions. |
| Apps | Inspect installed apps, startup items, managed login items and possible leftovers. Review browser data, shared system caches and logs, and Xcode, Mail and Sketch storage. Review the local versions of a chosen Sketch document. Unified Cleanup gathers recoverable cache and log candidates with individual confirmation. |
| Storage | Explore a folder or volume as a disk map, filter large files by type, size, last access or path, find duplicates and similar photos, or migrate chat media with checksum verification. |
| Usage | View Codex, Cursor and DeepSeek Harness usage. Compare quota, reset dates, token counts and response rates when supplied by the selected source. |
| Monitor | Configure menu-bar readouts and quota or CPU alerts, inspect process and device activity and show a floating or projection dashboard. Supported hardware can supply temperature and fan readings. |

## Replace text with a translation

Select a continuous passage in an editable field and open Quick Translation. Choose **Replace Selection** after reviewing the result. Naveway preserves the original indentation, leading and trailing spaces, and line endings at the edges of the selection. If the selected text, range or editor has changed, the translation stays available to copy.

For in-place translation without the review panel, set a service and target in **Settings → Translation** and assign the selection or focused input shortcut in **Global Shortcuts**. Keep the same app and field focused. **Cancel** stops the pending replacement and lets you immediately try again. A late reply from the cancelled request cannot update the new progress panel.

## Copy text from a screen or window

Use **Copy Screen Text** or **Copy Window Text** in Tools or the menu bar for direct Apple Vision recognition. Choose **Recognize Window** to preview and edit the result in Quick OCR.

**Settings → OCR → Screen Text Options** controls line breaks, the progress panel and optional accumulation. Consecutive copies append a line to the current OCR collection up to 16 MiB. Copying something else starts a new collection. Turning accumulation off keeps the clipboard. **Clear Collected OCR Text** checks the current clipboard before clearing it. The collection is separate from Quick OCR’s editor.

Under **Global Shortcuts**, assign keys for direct window copying, accumulation, line breaks, automatic OCR reading or clearing the current collection. These five actions start without shortcuts. **Screen Text Options → Set Window Text Shortcut…** in the menu bar opens the editor for direct window copying.

## Save or share a screenshot

In a screenshot or the annotation editor, choose **Export → Save Settings & Quick Save…**. Choose a manual folder and apply the settings. **Quick Save PNG** now writes the original pixel dimensions to that folder using your filename template. An existing filename gets a numbered suffix. Use **Save Settings…** to change the folder. Automatic saves still follow **After Capture**.

For a specific filename, choose **Export → PNG** or **JPEG** and select a size. If the folder or file changes while the image is rendering, Naveway asks you to choose again. Review the current file before confirming a replacement. **Save and Open in Preview…** opens the file only after a successful save.

Choose **Export → Share PNG…** to share the current image. Saving and sharing include the marks you have already drawn, even before **Apply**. Finishing or undoing edits later leaves a pending share unchanged.

## Edit a screenshot or an image pin

In **Annotate**, release the mouse or trackpad to finish a stroke. While dragging, press **Esc** to discard just that stroke. You can keep earlier marks and any available redo steps. **Apply**, **Export**, **Undo** and **Redo** become available again after release when applicable. If you press Return mid-drag, press it again after release to apply your edits.

## Replace a pinned image

Open an expanded image pin’s menu and choose **Replace Image from File…**. The window keeps its size, position and appearance. The new image starts without the previous zoom, rotation, flips or recognized text. **Undo Image Replacement** restores the previous image and view until you close the pin or apply annotations. The source files are untouched.

## Set screenshot history limits

In **Capture → Library… → History**, automatic screenshot history remains optional. The default rotation keeps up to 30 images within 250 MB. Select **Pause Saving at a Custom Limit** to keep existing screenshots and stop adding new ones at 1–100 images or 250 MB. If you switch back with more than 30 images, new entries stay paused. Review individual captures before moving them to Trash. **Maximum Recent Regions** sets a separate limit of 1–100 selection rectangles across displays, initially 24.

## Learn scrolling capture

After taking a region or single-window screenshot, choose **Scroll This Selection…** on the floating toolbar or in Capture. If you have a saved toolbar layout, look in **More Screenshot Actions** or add the command in **Customize Screenshot Toolbar…**. A region starts with the whole captured area selected. Drag inside the preview to trim fixed parts or click **Use Entire Selection** to reset it. A window opens the scrolling content picker for the same window. **Start Capture** reads a fresh frame without the pointer. The original screenshot stays available if you cancel. Recalled, annotated, grouped and stitched images do not carry a live selection.

In Capture, choose **Live Scroll… → Scrolling Screenshot Guide…**. Select Region, Window or Panorama for instructions. Use the up and down arrows to move a sample by one row and compare the visible rows with the stitched result. The example runs locally without screen access or changes to capture history.

## Pause and save recordings

When the recorder is idle, open the **Screen Recording** menu to choose **Record a Display…**, **Record a Region…**, **Record a Window…** or **Record an Application…**. You can assign each command its own shortcut in **Global Shortcuts**. Check the target and audio inputs, then click **Record**. A pending draft keeps its review entry. A shortcut can bring the recorder forward during an active recording without changing the source.

To record the fixed screen area occupied by a window, choose **Region → Use Window Bounds…**. Click the window on the chosen display or press Space for a list. Review the frame and its pixel dimensions, drag to adjust it if needed, then select **Use Region**. When ready, click **Record**. The frame stays fixed if the window moves. Other windows can cover it and appear in the recording. For an isolated window that follows its contents, choose **Window**.

For **Window** or **Application**, use the list or **Choose on Screen…**. Click a highlighted window, press Space to switch to the list, or press Esc to keep your previous selection. Window mode records just that window. Application mode selects the owner of the clicked window and records all its windows on the chosen display. Check the selection again if the app restarts.

In **Screen Recording**, use **Pause** and **Resume** in the workspace, menu bar or floating controls. Pausing stops the selected capture sources. The timer excludes the pause and the time needed for the first frame after resuming. If a source or permission is unavailable, try again or stop to review the existing draft. On macOS 15 or later, turn off **Allow Pausing** before a manual recording to use direct file recording.

**Audio Recording** also supports **Pause** and **Resume** from the recording window and menu bar. When access changes, stop to save the current M4A or retry after restoring access.

For a manual recording, **Save and Copy…** saves the MP4, MOV or M4A and puts its file URL on the clipboard. Saving runs in the background. **Cancel Save** stops a pending copy and keeps the draft. If another app changes the selected destination before the copy is committed, choose the location again. If you copy something else while saving, Naveway keeps the newer clipboard contents. Use **Copy File** to copy the recording again. If a draft changes while you preview it, check the refreshed list before continuing. After saving, use **Copy File**, **Show in Finder** or **Share Recording…**. Sharing checks the saved file again when the receiving service requests it. If the file has moved or changed, select it again in Finder. Recording requests from other apps still require **Copy and Return** confirmation.

## Find large files

Open **Storage → Large Files…**. Drop folders into the list or choose **Add Folders…**. **Add Home Folder** adds your home directory to the list. Scanning starts only when you choose **Find Large Files**. The folders must be distinct and cannot contain one another. Check progress or choose **Cancel Scan** at any time during the scan.

Results combine visible regular files larger than 50,000,000 bytes across the listed folders. The scan skips symbolic links, hidden items, package contents and files marked as having no local data. In OneDrive and Dropbox folders it also skips large files with less than 50 MB allocated locally. That estimate can include sparse files. The total size shown is the logical length of the included files. Actual space recovered can differ.

Filter by size, type, last access or path. Use the eye button to preview an item with Quick Look. Check the files you want, choose **Review Selected…** and compare the full paths before confirming. Cancelling the review preserves your selection. If a file or folder has changed, rescan before cleanup. Use **Review Restore…** in Storage to return files from the Trash.

## Compare files and photos across folders

In **Storage → Compare Folders…**, add or drop the directories to include and check their paths. Choose **Find Exact Duplicates** to find exact matches within and across the listed folders. No shared parent is scanned. Filter by file type, name or path. A matching file brings its entire group into view, including copies with other names or extensions. Changing the filter clears checkmarks and preserves the file you chose to keep.

Large Files, Exact Duplicates and Similar Photos skip download progress files and the files or subfolders they protect within your selection. All three use the same checks for cloud files with little or no local data. If a download starts after your scan, the review checks both the file to move and any copy you chose to keep. Wait for the download to finish and rescan.

Use **Select Other Copies** for one group or **Smart Select** for every visible group. Preview the copies, then review each selected path and its retained match before confirming a move to Trash. You can stop a scan and recover moved copies with **Review Restore…**.

Choose **Similar Photos…** to compare images, including resized copies. All selected folders share a limit of 1,500 readable photos. Each group starts unchecked and suggests keeping the image with the most pixels. A larger file wins a tie. Check the detail you care about using **Compare** before choosing **Keep This Photo**.

**Smart Select** marks only photos that directly resemble the one you keep. Choosing a different photo to keep clears that group's checks. In **Review Selected…**, compare the full paths, dimensions and thumbnails side by side before confirming. Naveway checks all files before starting and checks each pair again before moving a photo. Use **Review Restore…** to put selected photos back in their original folders.

## Migrate chat media

**Discover Account Folders** checks both legacy WeChat storage and the WeChat 4 `xwechat_files` layout. It lists each account's images, videos and documents separately and excludes the shared `all_users` directory. Choosing a category limits the preview to its media folder. WeChat 4 image groups use the conversation's month folder for age filtering. Documents and videos use their month folder. Opaque `.dat` files require a separate opt-in.

In **Storage → Media Migration**, choose a source and a separate destination. Preview the files, select the items to copy and choose **Copy and verify**. The percentage covers writing the current file and reading both files for verification. The indicator may keep spinning while Naveway checks resource forks or finishes the operation.

Use **Cancel operation** or Escape to stop. Completed files stay at the destination. Interrupted files remain selected for retry. If you reopen the sheet, choose the same folders and use **Verify Existing Copies**. Existing items are never overwritten.

To remove verified originals, select them again, review the names and sizes, quit the chat app and explicitly confirm the move to Trash. Moving originals may prevent the chat app from opening old attachments. Restoring them keeps the copies.

## Review the local Trash

Choose **Review Restore…** in Apps or Storage to return selected items from a previous cleanup. The list starts unchecked. On a disk that ignores capitalization, choosing both `Photo.png` and `photo.PNG` from the same folder signals a conflict before either file moves. Choose one version at a time. A case-sensitive disk can keep both names. Naveway leaves any file already at the destination in place.

Open **Storage → Personal Files → Review Trash…**, then choose **Scan Trash**. The read-only map covers the Trash in your home folder. It skips symbolic links and mounted volumes, counts hard-linked files once and shows which paths could not be read. Use **Show in Finder** to locate a reviewed item. Use Finder’s **Put Back** or **Review Restore…** in Storage for moves recorded by Naveway.

**Trash reminders** are off by default. Choose new visible items or a size threshold between 500 MB and 20 GB. While Naveway runs, changes to your home Trash directory trigger a read-only check. The first reading establishes a baseline. A size alert requires a change from below the chosen amount to that amount or higher. Adding several items at once produces one notice. Alerts contain no filenames and open the review window. If macOS denies access, review the permission notice and retry. Monitoring never empties Trash.

## Review data after removing an app

Under Apps → Review → Possible App Leftovers, expand Installation History and Folders to record installed apps and optionally monitor their folders. Opening a removal notification filters a fresh scan by the exact bundle identifiers. Choose Show All to inspect other groups. If a removed app or its helper is still running, Naveway waits for exit and checks again for installed copies. A notification never selects files for removal. Review each item and confirm before moving it to Trash.

## Preview menu bar labels

In **Settings → Menu Bar → Codex Menu Bar → Appearance**, sample readings show the current labels, fonts, backgrounds and countdown styles. Hidden indicators remain hidden. Examples exclude the five-hour quota when the account is known to have only a weekly window. A custom quota label keeps up to 12 characters and uses **AI** when blank.

## Usage diagnostics

Click an assistant indicator and press **Command-R** to refresh that assistant. The refresh button shows progress and stays disabled until the requested readings finish. Existing values stay visible during the request. A Codex refresh includes plan limits, account history and local sessions. An automatic local poll can share its work with a manual refresh.

Use **Other Details** to switch panels. **Settings…** appears there in its saved position when the layout includes it. The footer button and **Command-,** still open Settings when that menu entry is hidden.

Usage panels and their command menus close when you change Spaces, switch users, lock the screen or put the display or Mac to sleep. Click an indicator to reopen its details. A brief overlap with another window keeps the current request.

Open **Usage** and choose an assistant. For Codex, **Overview** links to **Plan limits**, **Token usage** and **Response speed**. Select a row to open its details. Account dates and totals stay separate from today's local estimate. **Open Usage** follows the detail shown in the menu bar panel. A quota or reset-credit notification opens **Plan limits**. The workspace remembers the section while Naveway runs. Switching assistants returns to **Overview** unless you are editing **Settings**.

On the **Response speed** and **Token usage** charts, hover to preview a reading. Click or drag inside the plot to keep a response or date selected. Use Left or Right Arrow to inspect an adjacent column, including days with no report. Choose **No selection** in the picker to return to hover previews. A reported zero is a measurement and appears on the baseline.

Open **Usage → Codex → Settings → Codex Refresh** to pause **Automatic Local Refresh** independently of **Automatic Account Refresh**. The local setting controls periodic reads of local Codex Desktop sessions for today's tokens and response speed. Existing installations keep local refresh enabled until you pause it. Each Codex home keeps its own choice. While paused, use **Refresh local usage** for a single scan without an account query. **Refresh Codex Usage** and opening a Codex usage menu each request a foreground refresh of both local and account data.

With Codex selected, wake and network recovery also refresh visible local metrics when **Automatic Local Refresh** is enabled. This works with just response speed or today's tokens in the menu bar, even with **Automatic Account Refresh** off. Nearby events share a three-second delay. A manual or periodic scan during that delay covers the request. If the Mac wakes offline, recovery waits for the network path to return. The local timer continues while offline.

While the Mac reports a locked screen, Naveway checks local Codex logs at most once per minute on the automatic timer. After unlock the timer resumes reading on its next regular tick. Manual refreshes, recovery reads and account reminders keep their own schedules.

In **Monitor**, choose **CPU**, **GPU**, **Memory**, **Network** or **Startup Disk** to inspect a single reading. **Overview** keeps the monitoring controls and the combined **Hardware and Processes** section. **Open Monitor** in a hardware panel follows the detail currently on screen. CPU alerts open **CPU** and device activity alerts open **Overview**. Changing sections leaves paused or stopped monitoring and saved menu bar choices intact.

CPU, GPU, memory and network readings in the menu bar pause while the screen is locked. Enabled hardware sampling, history and alerts continue while the Mac is awake. The next sample after unlock restores the readings.

Run the executable inside the installed app to print a JSON report in Terminal.

```sh
build/Naveway.app/Contents/MacOS/Naveway --diagnose
build/Naveway.app/Contents/MacOS/Naveway --diagnose --local
build/Naveway.app/Contents/MacOS/Naveway --diagnose-provider cursor
build/Naveway.app/Contents/MacOS/Naveway --diagnose-provider deepseekHarness
./scripts/diagnose-capture.sh
./scripts/diagnose-capture.sh --bounds
./scripts/diagnose-capture.sh --pixels
./scripts/diagnose-capture.sh --scroll
./scripts/diagnose-capture.sh --copy
./scripts/diagnose-capture.sh --workspace
build/Naveway.app/Contents/MacOS/Naveway --verify-interface
```

`--verify-interface` checks a hidden usage panel with generated readings. It sends Command-R and Command-, directly to that panel, verifies that a second refresh is disabled while the first is pending, and checks the Settings callback without opening the real Settings window. The large-file check scans two generated folders, replaces a selected file and verifies that both files stay in place.

The same command opens offscreen Dictionary, Exact Duplicates, Similar Photos, Unified Cleanup, Application Storage, Capture History and Selection Outline views. The history check exports three generated images into a private folder, pauses automatic history after two, and verifies that the saved 1× and 2× captures keep their full resolution when read back as closed image pins. It uses temporary preferences and leaves the active libraries alone. It looks up a fixed word and an invented term, goes back, and compares two sizes of a generated picture with a different image. It checks two chosen folders for matching images and exact file copies. Another identical image in the parent must stay outside the results. It scans two sample firmware archives and a two-file photo cache in a private temporary directory. The confirmation clears and reselects the firmware group. Changing one generated archive then exercises the per-item results for a blocked batch. The Application Storage preview checks that three generated Xcode, Mail and Sketch items reach review, while an archive, a mailbox attachment and the DingTalk cache stay available only in Finder. The check never sends files to Trash. The OCR catalog preview uses a simulated disabled installation. The service check counts bundled entries, available packages and OCR choices. It compares the identifier, name and category of each available bundled package with its catalog entry without executing any adapter or reading installed credentials. It also records a temporary app containing only sample metadata, watches its folder, and moves that sample outside the watched folder. The `appRemoval` result reports whether watching started, the sample was recorded, and a local notification receiver opened the correct review route. No system notification is sent. The outline preview uses a dedicated diagnostic preferences domain and leaves the user’s capture settings untouched. JSON reports the dictionary status, matching filenames, cleanup counts, outline color and pattern, hint visibility and preview sizes. Add `--previews` for base64 PNGs of those views and the excluded sample. These can show the example dictionary entry and temporary paths. The check accepts no file or text input, requires no screen access, leaves the clipboard alone and removes the temporary files.

Use **Settings → Permissions → Test Window Capture** or `./scripts/diagnose-capture.sh` to check an existing screen recording grant on an unlocked Mac. Three colored panels briefly appear without taking focus. Naveway checks the overlapping panels, transparency, PNG resolution and recovery when a selected panel closes. The check accepts no targets and only captures its own test panels. It uses a private temporary directory, leaves the clipboard and history alone, and reports counts without images or window titles.

The script uses Launch Services to run a short diagnostic in the installed `build/Naveway.app`. It leaves the running app open. Executing the binary directly from a shell can check the terminal host’s screen access. Confirm the installed app’s result before changing a permission. The JSON reports `screenAccessGranted`, `screenLocked` and `onConsole` separately. With access granted, `screenLocked` means the test can run after unlocking. For `inactiveSession`, switch to the current user’s desktop. Neither state requires granting access again.

Use `--scroll` to check scrolling from a single-window screenshot. A temporary window displays a fixed header and footer around moving colored rows. Naveway scrolls forward, returns to the initial position and adds content above it. On adjacent displays it repeats across the seam. It checks every pixel and the resolution of the exported PNG in memory. Only the measurements are reported. The command cannot select your windows or send input to other apps.

Use `--bounds` to verify a window-area crop with a second test window in front. If two displays share enough of an edge, the test repeats with the first window spanning both displays. The report lists the clipped dimensions, scale, overlapping pixel count, origin and DPI checks. `adjacentDisplay` indicates whether the second case ran. Only the two synthetic windows are included in the capture filter.

Use `--pixels` to run the same two-window check and compare magnified colors against the captured pixels at the corners and on both sides of each color boundary. It checks C with and without the magnifier, then verifies Screen Ruler's PNG dimensions and resolution using a private pasteboard. The report contains counts and dimensions only.

In **Capture → Screen Ruler → Measure element and copy**, press Return to copy the measured image. The PNG retains the display scale. For example, a 160 × 100 pixel selection from a 2× display pastes at 80 × 50 points in apps that honor PNG resolution.

Add `--copy` to test the JPEG and OCR clipboard flows. Apple Vision reads the test panel locally. A separate AppKit process pastes its text and three JPEG sizes into text views using temporary private pasteboards. The general clipboard is untouched. The diagnostic reports success only if the receiver verifies the text and the pixel and attachment sizes.

Use `--workspace` to review a partial export from the same test. The command checks that selecting unsaved windows skips the closed panel and both saved panels. The JSON then includes `workspacePNG`, a base64 PNG rendered from the Window Set Capture view with just the test entries. It contains no desktop image. The temporary exports are removed when the check ends.

`--diagnose` samples macOS and local Codex sessions and uses the installed Codex client for one quota and one account usage query. `--local` samples macOS and local sessions with the account queries disabled. The provider command checks the chosen source once, using the existing Cursor sign-in or DeepSeek Harness's local records. Cursor runs in a separate process with a timeout. If macOS protects the saved sign-in, the report shows that sign-in is required. Reports contain aggregate counts, timestamps, status codes and process readings.

Both Codex diagnostics reuse the same in-memory log reader for up to eight passes during the hardware sample. `localLogPasses` counts completed passes. `todayUsage.logsAvailable` and `todayUsage.hasDesktopLogs` distinguish readable sessions from detected desktop activity. A large history can still return `todayUsage.backfilling`. Treat the count as provisional while indexing and a missing count as unknown. The diagnostic does not save its position. The workspace continues indexing while a local usage view or indicator is visible.

On a fresh launch, pass `--show-popover` or `--inspect-ui` to open the usage panel below the selected menu-bar item. When the item and Naveway mark are unavailable, the panel opens near the top of the display under the pointer. Click outside the panel or switch applications to dismiss it. If you change Spaces, switch users, lock the screen or put the display or Mac to sleep during startup, the pending panel is cancelled.

To open the panel using a specific copy, quit Naveway after saving your work and start that same copy from Terminal. Replace the example path with its actual location.

```sh
open -g "/path/to/Naveway.app" --args --show-popover
```

## Product scope

Naveway implements workflows from Bob 1.21.3, Longshot 1.5.3, Tencent Lemon 5.1.13 and the pinned CodexMeter core. The [feature and acceptance matrix](docs/FEATURE-MATRIX.md) maps each workflow to its app entry point, automated checks and remaining Mac or account verification. The [plugin API table](docs/BOB-PLUGIN-API.md) documents compatibility for external service authors.

## Design

The working mark is **Confluence**. Three separate forms surround one open center. The [visual identity guide](Brand/README.md) includes the editable alternatives, source palette, icon exports and reproducible small-size checks.

![Three Naveway logo concepts, light and dark treatments, Dock and menu-bar sizes](Brand/Proof.png)

## Cloud development

[Open Naveway in GitHub Codespaces](https://codespaces.new/spider-man-peter-park/naveway?quickstart=1) to edit the repository in a Swift development container. Check the package manifest and Swift syntax in its Linux terminal.

```sh
./scripts/check-source.sh
```

Push your branch and open a pull request for native verification. [macOS CI](https://github.com/spider-man-peter-park/naveway/actions/workflows/macos.yml) builds and tests pull requests and pushes to `main`, checks the app signature and bundled resources, and attaches `Naveway.dmg` and `Naveway.zip` to successful runs for seven days. Open the app on a Mac to exercise screen capture, translation, and menu-bar interaction.

For Codex Cloud tasks, select the environment bound to this repository and start from `main`. The same macOS workflow verifies changes submitted from Codex Cloud.

## Local verification on macOS

In **Monitor → Projection HUD**, enable the orb to see a dashboard over your desktop. Hover over the orb to open it, drag it to a screen edge, or select another display. The dashboard accepts click-through. Pin it open or enable click-through on the orb as well. Dashboard rings can animate, and the system Reduce Motion setting takes precedence. The selected assistant and saved position are restored the next time Naveway opens.

Run `./scripts/test.sh` for the automated checks. The Swift package uses [CodexMeterCore](https://github.com/spider-man-peter-park/CodexMeter) at a pinned revision for AI usage and system metrics. Its OrbMotionKit and ProjectionMotionKit products render the optional projection HUD. Naveway has its own application identifier and preferences.

Naveway is available under the [MIT License](LICENSE). The [CodexMeter copyright and license](Packaging/CodexMeter-LICENSE.txt) are included in the app.
