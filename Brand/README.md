# Naveway visual identity

![Three logo concepts and the working mark at several scales](Proof.png)

**Confluence** is the working mark. Three independent facets share a hexagonal opening. An open channel runs between each pair, so the center remains connected to the surrounding space. The Dock icon uses a celadon facet for orientation. In the menu bar, the silhouette carries the same idea in one color.

| Editable concept | Construction | Small-scale reading |
| --- | --- | --- |
| [Confluence](Concepts/Confluence.svg) | Three facets around a common hub | The opening and the three separate pieces survive at menu-bar size. |
| [Passage](Concepts/Passage.svg) | Two opposed strokes form a broken N | The diagonal crossing introduces a direct reference to the name. |
| [Courtyard](Concepts/Courtyard.svg) | Four rounded corners enclose an open room | The square opening also resembles a scan frame. |

## Application assets

[The palette](palette.json) defines the four brand colors. App surfaces, text and controls use the system’s semantic colors. The [Dock artwork](Exports/AppIcon.svg) and [ICNS](Exports/AppIcon.icns) use a graphite tile with a transparent margin. The [mark](Exports/Mark.png) has a transparent background for template rendering in the app. Supply both menu-bar PNGs at 18 points and use template rendering so macOS applies the current foreground color.

## Rebuild and verify

With the macOS Command Line Tools installed, run this command from the repository root.

```sh
python3 scripts/render-brand.py
```

The renderer builds the exports from the editable paths, decodes the ICNS and checks that all ten source resolutions survive the round trip. The menu test thresholds each exported alpha mask at 50% opacity and counts connected components. At both 18 and 36 pixels it found three separate facets, a clear center and transparent corners.

The canvas proof shows the working mark on light and dark surfaces, the Dock icon at 64, 32 and 16 pixels, and the menu template at native 1× scale. Open the PNG at 100% to inspect those samples.
