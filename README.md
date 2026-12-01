# Naveway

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


## Try the macOS app

macOS CI builds with Xcode 26.6. For a local build, use a Swift toolchain and macOS SDK that provide SwiftUI’s `@ViewState` and the ScreenCaptureKit recording APIs. The app runs on macOS 14 or later. The system translation panel requires macOS 14.4 or later and language availability depends on macOS.

```sh
git clone https://github.com/spider-man-peter-park/naveway.git
cd naveway
./scripts/build-app.sh
open build/Naveway.app
```

The menu-bar mark opens any tool directly. The app requests screen-recording access when you first capture a region.

| Module | Available in this build |
| --- | --- |
| Capture | Capture a region, window or main display. Annotate and measure pixels, copy or export PNG/JPEG, and manage image, text and video pins and optional screenshot history in Capture Library. |
| OCR & Translate | Recognize text in an image on device using Apple Vision. Translate typed, pasted or selected text with macOS, read text aloud and append OCR results. |
| Service Plugins | Import external Bob translation, OCR and speech plugins, configure options and run enabled services. |
| Apps | Search the applications in the top level of the standard Applications folders, check versions, and reveal bundles in Finder. Eligible applications can be moved to Trash after confirmation. |
| Storage | Choose a folder, see its total logical file size, and inspect up to 100 of its largest visible files or group exact duplicates. Reveal a result in Finder or confirm a move to Trash. |
| Usage | Inspect Codex local token estimates, response speed and recorded limits, DeepSeek Harness local session totals, or explicitly request Codex or Cursor account usage. Codex can add four independently styled quota, last-valid TPS and local token menu-bar items. |
| Monitor | Sample CPU, GPU, memory and network throughput, view utilization trends, configure menu-bar readouts and CPU alerts, or inspect available device activity and run a manual network quality test. Available readings depend on the machine. |

## Product scope

The table records independently implemented Naveway workflows against the named reference versions. Use the app paths in the middle column to verify behavior on macOS. The [feature and acceptance matrix](docs/FEATURE-MATRIX.md) lists individual cases and the checks available for each. The upstream guides describe broader feature sets and may reflect newer versions.

| Reference | Naveway workflow and verification | Remaining coverage |
| --- | --- | --- |
| [Bob 1.21.3](https://bobtranslate.com/guide/) | Menu bar → Translate Selected Text or Option–Shift–T reads the current selection, opens OCR & Translate and presents the Apple translation panel. Read Aloud speaks the editor text. Recognize Image or Recognize Screen with Append OCR accumulates results from successive selections. Copy OCR Result copies the accumulated text. The menu-bar Copy Screen Text action copies one selection without opening the editor. Translation Workspace on macOS 15 or later offers Apple and DeepL Free/Pro, Keychain keys, result speech, opt-in history and favorites. Original Image Translation overlays translations, Compare Services compares Apple, DeepL and enabled external translators, and Service Plugins runs and configures external Bob services. Translation, OCR and speech workflows can select enabled external providers. Verify Accessibility, language downloads, speech output, image OCR and QR recognition on a Mac. Verify DeepL with a valid API account. | Additional Bob host APIs, service types and richer document formatting. |
| [Longshot 1.5.3](https://longshot.chitaner.com/blog/allfeatures/) | Capture → Region, Window or Main Display with optional delay. For long captures, Live Scroll samples a selected area as you scroll down, right or in both axes in Panorama mode. You can also append equal-size region frames with unique overlap manually. Export PNG or JPEG at original, 1× or half size. Annotate with drawing, text, numbered steps and mosaic. Library manages optional screenshot history and multiple image, text and video pins. Pick a screen color as sRGB hex or measure any rectangle in the captured image in pixels. After Capture can copy a PNG or run OCR and copy the text automatically. Screen Recording records the main display, a chosen window or a selected region with optional system and microphone audio on macOS 15 or later. Verify capture and microphone permissions and window behavior on a Mac. | Automatic panoramas and other advanced capture settings listed in the matrix. |
| [Lemon 5.1.13](https://github.com/Tencent/lemon-cleaner/tree/v5.1.13) | Storage → Choose Folder → Exact Duplicates groups matching, non-empty files. Review paths, reveal in Finder and confirm each move to Trash. One path per group is reserved and contents are rechecked in cancellable background work before each move. Storage → Similar Photos lets you review approximate groups and open originals before a confirmed move to Trash. Apps previews matching app data from installed or separately chosen app bundles or a known bundle identifier, supported Safari, Chrome, Edge, Brave and Firefox profile data, and per-user LaunchAgents, with controls for future login and a link to Login Items settings. Browser and app data support grouped selection and confirmation. Storage also offers verified chat-media migration with a separate confirmation before moving originals to Trash. Restore from Trash in Finder. The scanner has a synthetic-file test. Verify the confirmation and Finder restore flow on a Mac. | Expanded orphan coverage, system-wide startup management, Photos library integration and custom cleanup rules. |
| [CodexMeter dc5f877](https://github.com/spider-man-peter-park/CodexMeter/blob/dc5f877/docs/usage.md) | Monitor → enable independent CPU, GPU, memory or network menu-bar readouts, opt in to macOS notifications for a configurable CPU threshold, open the floating monitor or review two-minute CPU, GPU and memory trends. Expand Hardware and Processes to request device and per-process readings. A threshold test covers repeated samples and rearming. Monitoring samples only while a display or alert needs it. Usage adds independent quota, last-valid TPS and local token readouts and shares the Codex snapshot with the HUD and notifications. Codex Account Notifications offers low quota, quota recovery and reset credit expiry using live account readings, with selectable windows, thresholds and expiry lead times. Verify native notification delivery, live readings and panel behavior on a Mac. | Cross-display pointer behavior, Reduce Motion and live provider comparisons still need hands-on verification. Real usage checks require the corresponding installed clients and signed-in accounts. |

The recording window keeps unsaved drafts for recovery across launches. Scroll stitching verifies the full overlap before appending new pixels. Cleanup protects shared app data when it detects multiple copies of a bundle. Codex quota notification settings are scoped to the resolved Codex home, and background quota reads stop when macOS revokes notification permission.

## Design

The working mark is **Confluence**. Three separate forms surround one open center. The [visual identity guide](Brand/README.md) includes the editable alternatives, source palette, icon exports and reproducible small-size checks.

![Three Naveway logo concepts, light and dark treatments, Dock and menu-bar sizes](Brand/Proof.png)

## Cloud development

[Open Naveway in GitHub Codespaces](https://codespaces.new/spider-man-peter-park/naveway?quickstart=1) to edit the repository in a Swift development container. Check the package manifest and Swift syntax in its Linux terminal.

```sh
./scripts/check-source.sh
```

Push your branch and open a pull request for native verification. [macOS CI](https://github.com/spider-man-peter-park/naveway/actions/workflows/macos.yml) builds and tests pull requests and pushes to `main`, checks the app signature and bundled resources, and attaches `Naveway.zip` to successful runs for seven days. Open the app on a Mac to exercise screen capture, translation, and menu-bar interaction.

For Codex Cloud tasks, select the environment bound to this repository and start from `main`. The same macOS workflow verifies changes submitted from Codex Cloud.

## Local verification on macOS

In **Monitor → Projection HUD**, enable the orb to see a dashboard over your desktop. Hover over the orb to open it, drag it to a screen edge, or select another display. The dashboard accepts click-through. Pin it open or enable click-through on the orb as well. Dashboard rings can animate, and the system Reduce Motion setting takes precedence. The selected assistant and saved position are restored the next time Naveway opens.

Run `./scripts/test.sh` for the automated checks. The Swift package uses [CodexMeterCore](https://github.com/spider-man-peter-park/CodexMeter) at a pinned revision for AI usage and system metrics. Its OrbMotionKit and ProjectionMotionKit products render the optional projection HUD. Naveway has its own application identifier and preferences.

Naveway is available under the [MIT License](LICENSE). The [CodexMeter copyright and license](Packaging/CodexMeter-LICENSE.txt) are included in the app.
