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

## Native Apple Events and Finder Services

The packaged app includes a scripting dictionary. In Script Editor, select JavaScript and run the following with Naveway installed.

```javascript
const naveway = Application("io.github.spider-man-peter-park.naveway")
naveway.request(JSON.stringify({path: "translate", body: {action: "translateText", text: "Bonjour"}}))
```

AppleScript callers can use `tell application id "io.github.spider-man-peter-park.naveway" to request jsonText`. Interactive translation returns `opened`. The `translate` path supports `inputTranslate`, `selectionTranslate`, `pasteboardTranslate`, `translateText`, `snipTranslate` and `translateImage`. For images, provide the raw Base64 in `body.imageBase64`. The `ocr` path accepts `ocrImage`, `snipOCR` and `fileOCR`. It returns recognized text, including QR content. `isSilent: true` on OCR copies the result without opening a results window.

On macOS 26 or later, `silentSelectionTranslate` replaces selected editable text and `silentInputBoxTranslate` replaces the focused field. Both require Accessibility access and installed Apple translation languages. If focus or text changes, the operation stops. Set `sourceLanguage` and `targetLanguage` in the body to override language detection and your preferred system language.

Select images in Finder and choose **Services → Recognize Images in Naveway**. In a text app, select text and choose **Services → Translate Text in Naveway**. The macOS Keyboard Shortcuts → Services pane can enable either service or assign it a shortcut.
