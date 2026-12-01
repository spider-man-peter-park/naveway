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

In an AppleScript workflow that already has a percent-encoded query value, call `open location ("naveway://translate?text=" & encodedText)`. Percent-encode the selected text before constructing the URL.

## PopClip and Raycast

Send selected text or an argument as the `text` query parameter using the client’s URL encoding. In a Raycast Script Command, use the JavaScript snippet with the supplied argument and run it with `osascript -l JavaScript`. In a PopClip URL action, use its percent-encoded selection placeholder. Verify that text containing spaces, ampersands and Chinese characters arrives intact.

On a Mac, try an empty value, a value with multiple query parameters and an oversized value. Those commands do not open a translation. Verify the actual launch flow once with Naveway quit and once with its workspace already open.
