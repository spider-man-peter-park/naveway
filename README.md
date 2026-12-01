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

Build with the macOS Command Line Tools or Xcode, Swift 6, and a macOS 15 or newer SDK. The app runs on macOS 14 or later. The system translation panel requires macOS 14.4 or later and language availability depends on macOS.

```sh
git clone https://github.com/spider-man-peter-park/naveway.git
cd naveway
./scripts/build-app.sh
open build/Naveway.app
```

The menu-bar mark opens any tool directly. The app requests screen-recording access when you first capture a region.

| Module | Available in this build |
| --- | --- |
| Capture | Select a screen region, preview it, save a PNG, or recognize and translate the captured text. |
| OCR & Translate | Recognize text in an image on device using Apple Vision. Type or paste text and open the macOS translation panel. |
| Apps | Search the applications in the top level of the standard Applications folders, check versions, and reveal bundles in Finder. Eligible applications can be moved to Trash after confirmation. |
| Storage | Choose a folder, see its total logical file size, and inspect up to 100 of its largest visible files. Reveal a result in Finder or confirm a move to Trash. |
| Usage | Inspect Codex local token estimates, response speed and recorded limits, DeepSeek Harness local session totals, or explicitly request Codex or Cursor account usage. |
| Monitor | Sample CPU, GPU, memory and network throughput while the page is open. Available readings depend on the machine. |

## Product scope

The starting points are Bob (translation and OCR), Longshot (capture), Tencent Lemon (Mac maintenance) and CodexMeter (AI usage and system metrics). The first build covers a practical workflow from each. Planned extensions include selection translation and speech, scrolling capture, annotation, desktop pinning and recording, duplicate and similar-file discovery, app leftovers, login items, and configurable monitoring alerts. See the [brand and product specification](docs/BRAND.md) for the long-term direction.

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

Run `./scripts/test.sh` for the automated checks. The Swift package uses [CodexMeterCore](https://github.com/spider-man-peter-park/CodexMeter) at a pinned revision for AI usage and system metrics. Naveway has its own application identifier and preferences.

Naveway is available under the [MIT License](LICENSE). The [CodexMeter copyright and license](Packaging/CodexMeter-LICENSE.txt) are included in the app.
