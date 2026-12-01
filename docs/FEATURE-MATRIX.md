# Naveway feature and acceptance matrix

The references set product scope. Current guide pages can describe features from releases newer than the named versions. The workflows below describe Naveway. Native automated tests use generated images, temporary directories or synthetic measurements. The **Mac** and **Account** checks are separate interactive acceptance steps.

## Bob 1.21.3

[Official Bob guide](https://bobtranslate.com/guide/)

| User goal | Current workflow | Acceptance |
| --- | --- | --- |
| Translate selected text from another application | Select text, then use the Naveway menu or Option–Shift–T. The system translation panel opens on macOS 14.4 or newer. | **Automated** selection delivery is single-use and changes the OCR revision. **Mac** grant Accessibility and test TextEdit and a browser. Return to OCR & Translate and verify the panel stays closed. Select new text while an OCR task is active and verify the selected text wins. |
| Translate typed, pasted or screenshot text | Enter text or use Recognize Screen, then Translate. The menu also opens input and translates the clipboard directly. Script and launcher clients can use the [Naveway translation URL](TRANSLATION-INTEGRATIONS.md). | **Automated** inbound URL size, syntax and text decoding. **Mac** cancel a selection, recognize an image, translate between two supported installed languages and exercise Script Editor, PopClip and Raycast entry points. |
| Translate an image in place | Original Image Translation runs Vision OCR on a selected image and overlays Apple translations in reading order. Compare the original, copy translated text or export a PNG. | **Automated** coordinates and overlay composition. **Mac** verify language packs, mixed text sizes and saved PNG. |
| Look up a word | Dictionary opens a local definition from the enabled macOS dictionaries. | **Mac** try a supported term and a term without a definition. |
| Read the source and result | Read Aloud and Stop in OCR & Translate. Translation Workspace has the same controls for the result. | **Mac** listen to source and translated text and stop playback. |
| Configure services and credentials | Translation Workspace offers Apple, DeepL Free and DeepL Pro on macOS 15 or newer. Each DeepL plan has its own Keychain item. Choose a source language or automatic detection and select a target language. | **Mac** verify Apple language downloads. **Account** save a valid key and translate against its plan, then test a rejected key. |
| History and favorites | Enable local history in Translation Workspace. Favorite a result, set the ordinary history capacity and export history or favorites separately as Markdown. Opened entries keep their provider and language context. | **Automated** retention and deduplication preserve favorites, and history playback and copying retain the saved result’s provenance. **Mac** restart and verify history persistence and opt-in behavior. |
| OCR, QR, repeated and auto-copy OCR | Select multiple files with Recognize Images or use Recognize Screen. Choose on-device text, QR, or both. Append OCR accumulates captures. Copy OCR Result updates the clipboard. Menu-bar Copy Screen Text copies one successful capture without opening the editor. | **Automated** generated text and QR images plus invalid input. **Mac** append and copy two screen selections. |
| Service and workflow extensions | **Pending** simultaneous service results, additional engines, plugin loading, configurable hotkeys, Finder-selection OCR and richer document formatting. AppleScript, PopClip and Raycast helpers are included alongside the URL protocol. | Compare independently against the corresponding guide workflows. |

## Longshot 1.5.3

[Official Longshot feature guide](https://longshot.chitaner.com/blog/allfeatures/)

| User goal | Current workflow | Acceptance |
| --- | --- | --- |
| Capture a region, window or full main display | Choose a mode and optional 3- or 5-second delay. Copy the PNG or export PNG/JPEG at original pixels, 1× using image DPI, or half size. | **Mac** verify each mode, cancellation, delay and denied permissions. A full-display capture with no image reports an error. |
| Draw annotations and pin a screenshot | Draw, undo and apply shapes, arrows, pen marks, highlights, mosaic, text and numbered steps. Capture → Library… manages image, text and video pins plus opt-in screenshot history. | **Automated** pixel rendering, mosaic, export dimensions/DPI, history limits and pin-state coverage. **Mac** annotate a large image and verify zoom, flipping, hide/show, top-level behavior and closing across apps. |
| Capture scrolling content and two-axis panoramas | Live Scroll lets you select an area of the main display and automatically samples and stitches while you scroll down, right, or in both axes in Panorama mode. Manual capture can also append equal-size frames with unique, unchanged overlap. | **Automated** the first and assembled frames enforce 50 MP and 30,000 pixels per edge. Candidate overlaps are verified at every pixel before only the new strip is appended. Synthetic tests cover false overlap and preservation of existing pixels. **Mac** repeat both workflows on a stable scroll view, including failed overlap and cancellation. |
| Record screen and audio | Record the main display or a selected window on macOS 15 or newer with optional system audio and microphone tracks. Stop and save MP4, keep the recording draft, or explicitly discard it. Unsaved drafts survive closing the recorder and relaunching the app. | **Automated** a failed save and a reopened draft store preserve recorded bytes. **Mac** grant permissions, check each audio option, and verify close, restart and quit decisions during a recording. |
| Measure pixels, pick a color and set a quick action | Annotate → Measure. Pick Screen Color copies sRGB hex. After Capture offers preview, copy PNG or OCR and copy. | **Mac** compare against a known pixel rectangle and color. Exercise each quick action. |
| Advanced capture and editing | **Pending** automated scroll input, display and window sets, region-selection history distinct from the screenshot library, dedicated screen ruler, region video capture and custom action chains. | Use reference examples for multiple displays, moving content and different scroll containers. |

## Tencent Lemon 5.1.13

[Tagged product description](https://github.com/Tencent/lemon-cleaner/tree/v5.1.13)

| User goal | Current workflow | Acceptance |
| --- | --- | --- |
| Find large files and exact duplicates | Choose a folder in Storage. Largest Files ranks by logical size. Exact Duplicates groups byte-identical nonempty regular files and reserves one path. | **Automated** generated fixtures cover size totals, links, equal-size mismatches, hard-link aliases, cancellation and identity/mtime verification. **Mac** confirm one move to Trash and restore the file in Finder. |
| Find similar photos | Storage → Similar Photos groups thumbnails by visual similarity. Open originals and confirm any action one at a time. | **Automated** real-image fixtures distinguish swapped light and dark halves and retain resized matches. **Mac** review resized variations and visually unrelated examples. |
| Preview uninstall data and leftover paths | Review data from an installed app, a chosen bundle at any path, or a known bundle identifier. Exact user cache, support, preferences and saved-state paths are listed separately. The preview identifies detected copies of the same bundle ID and protects their shared paths. | **Automated** exact paths, symlink exclusion and duplicate bundle discovery with temporary fixtures. **Mac** review a fixture bundle without using the Applications folder. |
| Review startup items | Apps → Review → User LaunchAgents lists visible per-user plists and GUI-domain overrides. Confirm which agents to enable or disable at future login, or open macOS Login Items settings. | **Automated** fixture discovery, duplicate-label protection and changed-file verification. **Mac** test an isolated agent and verify the System Settings link. |
| Migrate chat media | Storage → Media Migration scans a chosen WeChat, QQ, WeCom or custom source, copies selected media and verifies SHA-256. A separate confirmation rechecks the source and the copy before originals can go to Trash. | **Automated** isolated source/destination, checksums and changed-receipt rejection. **Mac** review a controlled fixture folder, copy to a separate disk and verify Finder restore. |
| Review browser cleanup | Apps → Review lists supported Safari, Chrome, Edge, Brave and Firefox profile data paths. Firefox browsing history shares its database with bookmarks and is retained. Preview and confirm individual or grouped moves to Trash while the browsers are closed. History and cookies with database sidecars are blocked to keep the files together. | **Automated** reject a database with a journal in a temporary home. **Mac** confirm closed-app checks, exact path display, per-item results and Finder recovery. |
| Broader maintenance | **Pending** automatic orphan discovery, system-wide launch and managed-login-item controls, Photos library integration, per-app cleanup rules and specialized Lemon modules. | Test each added scope using isolated fixtures and a confirmed restore path. |

## CodexMeter dc5f877

[Pinned usage reference](https://github.com/spider-man-peter-park/CodexMeter/blob/dc5f877/docs/usage.md)

| User goal | Current workflow | Acceptance |
| --- | --- | --- |
| See local and account usage | Usage switches between Codex, Cursor and DeepSeek Harness. Existing Codex and Cursor account actions and local readers use CodexMeterCore. | **Account** compare live quota with the relevant signed-in account. **Mac** compare local samples with the upstream client logs. |
| Show current readings and HUD | Monitor can enable separate CPU, GPU, memory and network items. The floating monitor stays available across apps. | **Automated** sampling demand and pause decisions. **Mac** exercise independent items and HUD, close the last consumer and verify sampling stops. |
| Inspect trends and details | Open Monitor for two minutes of CPU/GPU/RAM readings. Expand Hardware and Processes for active device and process data. | **Mac** generate a controlled workload and verify readings, process details, pause and resume. |
| Get a high CPU warning | Enable notifications in Monitor and specify the CPU threshold. Disable the alert to clear its HUD message even during pause. | **Automated** crossing and rearming logic. **Mac** grant notification permission and verify deduplication and HUD clearing. |
| Get quota, recovery and reset-credit reminders | Enable each option in Codex Account Notifications. Choose active windows, remaining thresholds and expiry lead time. Opt-in is scoped to the resolved Codex home. Revoked macOS permission stops background account reads. | **Automated** real-snapshot eligibility, recovery deduplication and expiry timing with synthetic account data. **Account** exercise delivery from live Codex reads. |
| Full metrics settings and parity | **Pending** account/TPS/token menu indicators, appearance presets, source-specific auto-refresh controls, additional per-metric presentation and richer quota/provider details. | Compare with the pinned settings and usage guide. |
