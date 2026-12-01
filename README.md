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

| Module | What you can do |
| --- | --- |
| Capture | Capture one or more windows or a selected display, take scrolling screenshots, annotate and pin images, or record a screen, application, region or audio track. Video drafts support MP4 and MOV. |
| OCR & Translate | Recognize screen or image text, translate a selection in place, compare providers, read streaming results and save favorites. Formatted documents support offline math, tables and diagrams. |
| Service Plugins | Install external Bob translation, OCR and speech packages, or add one of nine bundled service adapters. Choose permitted hosts, supply provider credentials, validate supported settings and review plugin updates before installation. |
| Apps | Inspect installed apps, startup items, managed login items and possible leftovers. Review browser data and Xcode, Mail and Sketch storage by path. |
| Storage | Explore a folder or volume as a disk map, filter large files by size or access time, find duplicates and similar photos, or migrate chat media with checksum verification. |
| Usage | View Codex, Cursor and DeepSeek Harness usage. Compare quota, reset dates, token counts and response rates when supplied by the selected source. |
| Monitor | Configure menu-bar readouts and quota or CPU alerts, inspect process and device activity and show a floating or projection dashboard. Supported hardware can supply temperature and fan readings. |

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

Push your branch and open a pull request for native verification. [macOS CI](https://github.com/spider-man-peter-park/naveway/actions/workflows/macos.yml) builds and tests pull requests and pushes to `main`, checks the app signature and bundled resources, and attaches `Naveway.zip` to successful runs for seven days. Open the app on a Mac to exercise screen capture, translation, and menu-bar interaction.

For Codex Cloud tasks, select the environment bound to this repository and start from `main`. The same macOS workflow verifies changes submitted from Codex Cloud.

## Local verification on macOS

In **Monitor → Projection HUD**, enable the orb to see a dashboard over your desktop. Hover over the orb to open it, drag it to a screen edge, or select another display. The dashboard accepts click-through. Pin it open or enable click-through on the orb as well. Dashboard rings can animate, and the system Reduce Motion setting takes precedence. The selected assistant and saved position are restored the next time Naveway opens.

Run `./scripts/test.sh` for the automated checks. The Swift package uses [CodexMeterCore](https://github.com/spider-man-peter-park/CodexMeter) at a pinned revision for AI usage and system metrics. Its OrbMotionKit and ProjectionMotionKit products render the optional projection HUD. Naveway has its own application identifier and preferences.

Naveway is available under the [MIT License](LICENSE). The [CodexMeter copyright and license](Packaging/CodexMeter-LICENSE.txt) are included in the app.
