# Translation integrations

Install the packaged Naveway app to register its URL scheme. `naveway://input` opens the editor. `naveway://translate?text=` followed by percent-encoded UTF-8 opens the system translation panel. The text command accepts up to 16 KiB of decoded text. The receiving app uses its Apple translation presentation and does not choose a network translation service for the caller.

## Script Editor

Set the script language to JavaScript, then run:

```javascript
const app = Application.currentApplication();
app.includeStandardAdditions = true;
const text = "Bonjour & 你好";
app.openLocation("naveway://translate?text=" + encodeURIComponent(text));
```

[translate-in-naveway.applescript](../Integrations/translate-in-naveway.applescript) also accepts one text argument. Run `osascript Integrations/translate-in-naveway.applescript 'Bonjour & 你好'` from a checkout.

## PopClip and Raycast

Open [Translate-in-Naveway.popcliptxt](../Integrations/Translate-in-Naveway.popcliptxt) with PopClip to install the selection action. Add the directory containing [translate-in-naveway.sh](../Integrations/translate-in-naveway.sh) as a Raycast Script Commands directory and invoke Translate in Naveway with a text argument. The action in each client passes percent-encoded text to the same Naveway URL handler.

Use each action with text containing spaces, ampersands, newlines and Chinese characters. [PopClip URL actions](https://www.popclip.app/dev/url-actions) · [Raycast Script Command arguments](https://github.com/raycast/script-commands/blob/master/documentation/ARGUMENTS.md)

On a Mac, try an empty value, a value with multiple query parameters and an oversized value. Those commands do not open a translation. Verify the actual launch flow once with Naveway quit and once with its workspace already open.

## Review history and favorites

Open **Translation History…** or **Favorite Translations…** from the actions menu in Quick Translation. You can also right-click the star to open your favorites. The same two lists appear in Translation Workspace. Press ⌘S on a result to add or remove a favorite. **Show Saved Result** displays the original text, translation, service and languages. Use **Export…** to save either list as Markdown.

For long definitions, click **View Full Text…** and select **Dictionary**. When the translation is short and only the dictionary exceeds the preview, this tab opens automatically. If the translation already contains the full dictionary, use **Translated Text**. In service comparison or a plugin result, use **View Full Dictionary…**. Press ⌘F to find a word in the current document. **Copy All** includes the complete page. Searching and exporting saved results also includes definitions beyond the preview.

**Save history on this Mac** starts off. Starring a new translation with this setting off gives it an **Only in Favorites** label. It stays out of the history export and is removed when you unstar it. If you later translate the same text with history enabled, an identical result from that service can belong to both lists. Unstarring a previously recorded result keeps it in history subject to the capacity you selected. Older records keep their history membership. Existing Markdown files remain independent copies. The export uses the entries and heading language selected when you open the save dialog. It preserves intentional blank lines and treats CRLF as one line break. You can keep searching while the file is saved. Choose **Cancel Export** to stop a pending write. If the target file changed after confirmation, review it and choose a destination again. Quitting waits up to one second for an active export. If the export is still running, Naveway stays open so you can finish or cancel it before quitting again.

## Quick Translation controls

On macOS 15 or later, turn on **Automatically Copy Translation** in Translation Actions or Settings → Translation → Translation Results to copy the final text. It starts off. In a group, the first automatic service at submission supplies the copy. Streamed previews, individual comparison cards and pinned side requests do not overwrite it. Copying something else during the operation keeps the newer clipboard item. You can still use **Copy Translation** on the result. An interactive script opening the panel does not initiate an automatic clipboard write. Silent script behavior is unchanged.

On macOS 15 or later, open **Translation Actions → Quick Translation Buttons** to hide or restore the language swap, history, service comparison, screenshot and pin buttons. The same choices appear in **Settings → Translation → Quick Windows**. Hiding a button keeps the action in the menu. Choose **Show All Buttons** to restore the initial layout.

Use **Option–Command–1** to choose the source and **Option–Command–2** to choose the target. Type a name or a language code, press Up or Down and confirm with Return. Escape cancels the selection. **Shift–Command–X** swaps languages. When using Automatic, a second swap restores the original settings if the text and choices are unchanged.

## Service proxy

Open **Settings → General → Configure Service Proxy** to choose HTTP CONNECT or SOCKS5. Enter a trusted host and port without a scheme or credentials. Click **Apply** to use it for new online translation, OCR, speech and plugin update requests. The proxy can see the destination host. If it cannot connect, the request fails. Select **Use System Settings** and click **Apply** to clear the override.

This setting stays on the current Mac and is excluded from settings backups. It grants no new hosts to plugins. Apple services, local models and usage diagnostics retain their original network settings.

## Compare and save a translated image

Open **Tools → Open Image Translation** on macOS 15 or later. Select an image and the services you want to use. After translation, switch between **Original** and **Translated** at the same zoom level. Zoom up to 8× or choose **Fit Image**. When a translation is too long for its original region, use **Copy Translation** for the full text.

Check the pixel dimensions before saving. Local overlays keep the original orientation and dimensions up to 32 million pixels and 32,768 pixels per edge when the full image can be decoded. For larger local images, the window shows the reduced size. Recognition and service requests use a preview with a longest edge of at most 4,096 pixels. For provider-rendered images, the output size depends on the returned image.

Saving the PNG runs in the background. If another app replaces the destination while Naveway prepares the file, review the current file and choose the destination again. Cancelling a pending save leaves the translated image available for another attempt.

## Transfer translation and OCR settings

Open Settings → General → Settings Backup and choose **Export Settings…**. A passphrase protects the `.navewaybackup` file. It includes interface choices, translation and OCR preferences, shortcuts, installed plugin packages, and their public settings. Turn on **Include service credentials** to include configured plugin credentials and the separate DeepL keys. The file uses AES-GCM with a passphrase-derived key and a random salt. **Cancel Save** stops a pending export and leaves the passphrase in the form for a retry. If another app changes the destination, choose a new location or review the file before replacing it.

Choose **Import Settings…** on the destination Mac and enter the passphrase. The preview shows the file name, preference and service counts, and the action for each plugin. Use **Choose Another Backup…** if the file changed before the preview opened. The restore uses the data in the preview. New services start disabled. Service Plugins shows the hostname suggestions from the backup so the user can review and save network access. Matching installed plugins retain their keys, grants, caches and enabled state. **Restore service credentials** starts off. Turn it on to supply missing keys from the backup. If installed services change before restoration, check the refreshed preview and choose again whether to import keys. If a plugin credential cannot be saved, the import rolls back and you can retry from the same preview with credentials turned off.

Existing translation history and favorites stay on the destination. Their contents are available through the separate Markdown export in Translation Workspace. [Bob settings migration](https://bobtranslate.com/faq/multi-device-usage.html)

## Configure comparison services

**Compare Services…** in Quick Translation opens the service list even with an empty input. Check the services for comparison and drag checked rows into the order you want. The up and down buttons also move a row. A checked service that is temporarily unavailable keeps its place in the saved order. Uncheck its unavailable row to free a selection slot. In **Service Options**, select **Run on Demand** for services you want to start individually, or choose the initial result expansion. With text entered, **Compare** submits to the available automatic services. **Run Once** starts an on-demand service on its result card.

The **Model Reasoning** disclosure starts collapsed for a new service. Expanding or collapsing it saves that service's choice across translation windows and restarts. Copying and history continue to use the translation. [Bob service and display controls](https://bobtranslate.com/general/changelog.html#_1-20-0-2026-05-21)

## Native Apple Events and Finder Services

The packaged app includes a scripting dictionary. In Script Editor, select JavaScript and run the following with Naveway installed.

```javascript
const naveway = Application("io.github.spider-man-peter-park.naveway")
naveway.request(JSON.stringify({path: "translate", body: {action: "translateText", text: "Bonjour"}}))
```

AppleScript callers can use `tell application id "io.github.spider-man-peter-park.naveway" to request jsonText`. Interactive translation returns `opened`. The `translate` path supports `inputTranslate`, `selectionTranslate`, `pasteboardTranslate`, `translateText`, `snipTranslate` and `translateImage`. Its `showWindow` action opens Quick Translation. For images, provide the raw Base64 in `body.imageBase64`. The `ocr` path accepts `ocrImage`, `snipOCR`, `fileOCR` and `pasteboardOCR`. It returns recognized text, including QR content. On this path `showWindow` opens Quick OCR and returns `opened`. `isSilent: true` on image OCR copies the result without opening a results window. Silent OCR and translation return text to the caller even if the clipboard changed while the request ran. In that case, Naveway keeps the newer clipboard contents. An empty result or a cancelled request also leaves the clipboard untouched.

`snipTranslate` uses the OCR service and language in Settings → Translation → Screenshot Translation. The built-in service reads the visible text for screenshot and image translation. A chosen OCR plugin receives the area selected during the capture. Use the OCR actions to extract QR payloads.

In `snipTranslate` and `snipOCR`, click a highlighted window or drag out a region. Window capture isolates the selected window. A drag uses the pixels of the display on which it began.

The direct command also accepts one string, such as `tell application id "io.github.spider-man-peter-park.naveway" to translate "Bonjour"`.

`selectionTranslate` opens Quick Translation for the text selected in the active app. For a writable continuous selection, **Replace Selection** appears beside the finished translation. It verifies the original control, range and text at the time of the edit. A successful replacement closes the panel.

In **Settings → Translation → Quick Windows**, choose **Translation Window Width** for the next opening. Presets are 345, 420 (default), 560, 700 and 840 points. Dragging the window edge saves the resulting width on this Mac. A size between presets appears as **Custom**. The window fits within the available display area. The saved width and screen coordinates stay on this Mac when you transfer settings.

Settings → Translation → Quick Windows sets the default opening position for Quick Translation and Quick OCR and the initial expansion of the translation input box. Selection Input Box and Screenshot Input Box follow the Translation Input Box setting until you customize them. Each can start collapsed, start expanded or remember its own last toggle. The same rules apply to `selectionTranslate` and `snipTranslate` respectively. Typed input, clipboard text and supplied images use the general setting. Set `windowLocation` to `mouse`, `center`, `statusIconBottom` or `last` to override placement for a request. `statusIconBottom` centers the window on the active display when the menu-bar item position is unavailable. `last` restores the saved position for that window across app launches. Set `inputBoxState` to `alwaysFold`, `alwaysUnfold` or `last` to override the input box. `last` uses the most recent expansion choice for the applicable setting. The override applies only to this opening. Open Workspace carries the current input directly into the editable Translation Workspace on macOS 15 or later. This includes changes made after opening the panel. The 16 KiB limit for external text requests remains in effect. The compact window automatically translates with Apple when Apple is selected. Other services require an explicit Translate action.

The `silentSelectionTranslate` action replaces selected editable text and `silentInputBoxTranslate` replaces the focused field. Both require Accessibility access. The default Apple service requires macOS 26 or later and installed translation languages. Use Settings → Translation → Apple Translation → Manage Languages to check the source and target and request a download through macOS. Settings → Translation can select a configured service and default target for these two actions. If focus or text changes, the operation stops. Set `sourceLanguage` and `targetLanguage` in the body to override the direction. Use `"auto"` as the target to apply the First Language and Second Language preferences.

Select images in Finder and choose **Services → Recognize Images in Naveway** to process them in Quick OCR. In a text app, select text and choose **Services → Translate Text in Naveway**. The macOS Keyboard Shortcuts → Services pane can enable either service or assign it a shortcut.

## Capture request URLs

Mac apps can request a region screenshot, region OCR or a region recording with the following URL. Set `action` to `screenshot`, `ocr` or `record`, supply a short caller-chosen `id`, and percent-encode the receiving app's callback URL as `returnTo`.

```text
naveway://capture-request?action=ocr&id=fixture-1&returnTo=sample%3A%2F%2Fx-callback-url%2Fnaveway-result
```

Register the receiver's scheme in its application bundle. Naveway accepts a local callback at that scheme's `x-callback-url/naveway-result` endpoint with no supplied query string. Check the registered app name, bundle identifier and installation path before approving region selection. On success, review the result and choose **Copy and Return**. The receiver reads PNG data or a string from the clipboard and receives `id`, `status=success` and `type=png` or `type=text` in its callback. Returning a cancelled or failed status omits the result type and leaves the clipboard as it was.

For screenshots and OCR, choose **Choose Region Again…** from the preview or after a cancellation or failure. If a saved fixed size does not fit any connected display, the screenshot request offers **Drag a Region…**. This lets you select a rectangle of any size for one screenshot and keeps your saved dimensions and aspect ratio. OCR uses its own region picker.

Selecting another region discards the previous preview. The caller's request ID stays the same. Check the new result before choosing **Copy and Return**. If opening the receiving app fails after the copy, retrying the return leaves the clipboard untouched.

Region selection and recording setup require screen recording access. When access is missing, the request shows permission controls. It waits for you to choose **Request Access…** or open System Settings.

Naveway checks the registered recipient again before starting capture and before returning a result or retrying a callback. If the app changes during the request, close the request and open a new one to review the recipient again. The check uses the application directory identity, the registration in `Info.plist` and file metadata for the manifest and declared executable. It does not authenticate a publisher.

For screen OCR, drag a fresh region in Naveway's selector. The recognizer receives the original pixels without a cursor, shadow, fixed dimensions or aspect ratio. Escape cancels the selection. Choose **Return Status to App** to report a cancellation without changing the clipboard, or **Choose Region Again** to retry. Closing the request cancels pending selection and recognition without opening the recipient.

Screenshot requests use the saved fixed dimensions or aspect ratio and the selected appearance. Choose a fresh area on any connected display. Fixed dimensions describe the captured pixels. In Capture → Region → Fixed size, enter positive whole numbers within the selected display’s pixel dimensions. The editor accepts full-width digits. Invalid edits leave the saved pair unchanged and disable a new fixed-region capture. Select the suggested size to restore the last valid pair or fit the current display. A shadow adds transparent padding around the result.

Region recording is available on macOS 14 or later. Confirm the request, pick a fresh region, click Record and Stop, and use **Save Recording for Return…** to choose a destination. In the request window, choose **Copy and Return**. The receiver gets `status=success&type=file` and reads the selected movie's file URL from the clipboard. This flow uses a video-only MP4 at 30 fps.
