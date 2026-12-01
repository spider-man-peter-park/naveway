#!/usr/bin/env python3
"""Build the macOS identity assets with Python 3, sips and iconutil."""
import base64
import json
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BRAND = ROOT / "Brand"
EXPORTS = BRAND / "Exports"
PALETTE = json.loads((BRAND / "palette.json").read_text())
INK, PAPER, CELADON = (PALETTE[name] for name in ("graphite", "porcelain", "celadon"))
PREFERRED = "Confluence"


def art(name, color, accent=None):
    paths = ET.parse(BRAND / "Concepts" / (name + ".svg")).getroot()
    result = []
    for path in paths.findall("{http://www.w3.org/2000/svg}path"):
        attributes = {key: value for key, value in path.attrib.items() if key != "id"}
        attributes["fill"] = accent if accent and path.get("id") == "southeast" else color
        result.append(ET.tostring(ET.Element("path", attributes), encoding="unicode"))
    return "".join(result)


def place(content, x, y, size):
    return f'<g transform="translate({x} {y}) scale({size / 100})">{content}</g>'


def svg(content, width, height=None, view=None):
    height = height or width
    box = view or f"0 0 {width} {height}"
    return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" '
            f'viewBox="{box}">{content}</svg>')


def rect(x, y, width, height, fill, radius=0):
    return (f'<rect x="{x}" y="{y}" width="{width}" height="{height}" '
            f'rx="{radius}" fill="{fill}"/>')


def label(title, x, y, size, color, weight=400):
    return (f'<text x="{x}" y="{y}" fill="{color}" font-family="Helvetica" '
            f'font-size="{size}" font-weight="{weight}">{escape(title)}</text>')


def write_png(markup, dest, temp):
    source = temp / "render.svg"
    source.write_text(markup)
    subprocess.run(["/usr/bin/sips", "-s", "format", "png", str(source), "--out", str(dest)],
                   stdout=subprocess.DEVNULL, check=True)


def dock():
    # An inset continuous curve leaves a transparent breathing margin in the Dock.
    tile = ('M50 7C68 7 78.3 6.8 85 13.5S93 31.9 93 50 93.2 78.3 86.5 85 '
            '68.1 93 50 93 21.7 93.2 15 86.5 7 68.1 7 50 6.8 21.7 13.5 15 31.9 7 50 7Z')
    return (f'<path d="{tile}" fill="{INK}" stroke="{PALETTE["slate"]}" stroke-width="0.6"/>'
            + place(art(PREFERRED, PAPER, CELADON), 12, 12, 76))


def build_icons(temp):
    iconset = temp / "Naveway.iconset"
    iconset.mkdir()
    for points in (16, 32, 128, 256, 512):
        for scale, suffix in ((1, ""), (2, "@2x")):
            pixels = points * scale
            write_png(svg(dock(), pixels, view="0 0 100 100"),
                      iconset / f"icon_{points}x{points}{suffix}.png", temp)
    subprocess.run(["/usr/bin/iconutil", "-c", "icns", "-o", str(EXPORTS / "AppIcon.icns"),
                    str(iconset)], check=True)
    for name, pixels, fill in (("MenuBarTemplate.png", 18, "#000000"),
                               ("MenuBarTemplate@2x.png", 36, "#000000"),
                               ("Mark.png", 256, INK)):
        write_png(svg(art(PREFERRED, fill), pixels, view="0 0 100 100"), EXPORTS / name, temp)
    (EXPORTS / "AppIcon.svg").write_text(svg(dock(), 1024, view="0 0 100 100") + "\n")
    decoded = temp / "decoded.iconset"
    subprocess.run(["/usr/bin/iconutil", "-c", "iconset", "-o", str(decoded),
                    str(EXPORTS / "AppIcon.icns")], check=True)
    if {p.name for p in decoded.glob("*.png")} != {p.name for p in iconset.glob("*.png")}:
        raise ValueError("ICNS round trip is missing a resolution")


def image_tag(path, x, y, side):
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    return (f'<image xmlns:xlink="http://www.w3.org/1999/xlink" x="{x}" y="{y}" width="{side}" '
            f'height="{side}" xlink:href="data:image/png;base64,{encoded}"/>')


def build_proof(temp):
    w, h = 1000, 654
    parts = [rect(0, 0, w, h, PAPER), label("Naveway", 36, 55, 34, INK, 700),
             label("Visual identity studies", 713, 53, 21, INK)]
    for index, (name, caption) in enumerate(((PREFERRED, "Three converging facets"),
                                             ("Passage", "A crossing in the letter N"),
                                             ("Courtyard", "An open center"))):
        x = 36 + index * 314
        parts.extend([rect(x, 81, 300, 216, "#E7E9E5", 12),
                      place(art(name, INK), x + 88, 97, 124),
                      label(name, x + 18, 252, 23, INK, 700),
                      label(caption, x + 18, 277, 16, INK)])
    parts.extend([label("Confluence", 36, 349, 28, INK, 700),
                  label("Working mark", 202, 348, 17, INK)])
    for i, (background, fore, title) in enumerate((("#FFFFFF", INK, "Light surface"),
                                                   (INK, PAPER, "Dark surface"))):
        x = 36 + i * 232
        parts.extend([rect(x, 370, 220, 207, background, 12),
                      place(art(PREFERRED, fore), x + 49, 385, 122),
                      label(title, x + 16, 546, 15, fore)])
    parts.extend([rect(500, 370, 464, 207, "#E5E8E5", 12),
                  label("Dock", 520, 401, 17, INK, 600)])
    for px, x in ((64, 519), (32, 601), (16, 659)):
        path = temp / f"dock-{px}.png"
        write_png(svg(dock(), px, view="0 0 100 100"), path, temp)
        parts.extend([image_tag(path, x, 443 - px // 2, px),
                      label(f"{px} px", x + 2, 492, 13, INK)])
    # Use the exported, optically sized alpha mask for each menu appearance.
    # Rasterizing a black and a white version applies the same alpha used by a template image.
    menu = EXPORTS / "MenuBarTemplate.png"
    white = temp / "white.png"
    write_png(svg(art(PREFERRED, "#FFFFFF"), 18, view="0 0 100 100"), white, temp)
    parts.extend([label("Menu bar", 755, 401, 17, INK, 600),
                  rect(753, 417, 190, 31, PAPER, 7), rect(753, 454, 190, 31, INK, 7),
                  image_tag(menu, 772, 423, 18), image_tag(white, 772, 460, 18),
                  label("18 pt", 849, 437, 13, INK), label("18 pt", 849, 474, 13, PAPER),
                  label("Template image, 1×", 755, 526, 14, INK),
                  label("Native-size samples", 520, 546, 15, INK),
                  label("Canvas proof", 36, 622, 15, INK, 700),
                  label("Geometry, contrast and pixel scale", 148, 622, 15, INK)])
    write_png(svg("".join(parts), w, h), BRAND / "Proof.png", temp)


if __name__ == "__main__":
    EXPORTS.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        temp = Path(work)
        build_icons(temp)
        build_proof(temp)
        subprocess.run(["/usr/bin/swift", str(ROOT / "scripts" / "render-brand-check.swift"), str(EXPORTS)], check=True)
