#!/usr/bin/env python3
"""Create and check a Finder installer in the caller's private archive staging area."""
import hashlib
from pathlib import Path
import subprocess
import sys

from installer_image import mounted_installer

ROOT = Path(__file__).resolve().parent.parent
# Allow room for Finder’s title bar above the 768 × 512 artwork.
WINDOW = (768, 534)
LOCATIONS = {"Naveway.app": (220, 216), "Applications": (548, 216)}
ICON_SIZE = 112


def run(*args):
    subprocess.run(args, check=True, cwd=ROOT)


def load_tools():
    # The pinned tools are pure Python. Read their verified wheels without installing them.
    requirements = ROOT / "scripts/requirements-dmg.txt"
    cache = ROOT / ".build/dmg-tools"
    wheels = {}
    for line in requirements.read_text().splitlines():
        package, digest = line.split(" --hash=sha256:")
        name, version = package.split("==")
        wheels[cache / f"{name.replace('-', '_')}-{version}-py3-none-any.whl"] = digest
    if not all(p.is_file() for p in wheels):
        run(sys.executable, "-m", "pip", "download", "--disable-pip-version-check", "--no-deps",
            "--only-binary=:all:", "--require-hashes", "-r", requirements, "-d", cache)
    for wheel, digest in wheels.items():
        if hashlib.sha256(wheel.read_bytes()).hexdigest() != digest:
            raise ValueError(f"Invalid DMG tool checksum for {wheel.name}")
    sys.path[:0] = [str(p) for p in wheels]


def verify_layout(mounted, app, artwork):
    from ds_store import DSStore
    from mac_alias import Alias

    volume = mounted.parent
    run("codesign", "--verify", "--deep", "--strict", mounted)
    run("diff", "-qr", app, mounted)
    run("cmp", volume / ".VolumeIcon.icns", app / "Contents/Resources/AppIcon.icns")
    run("cmp", volume / ".background.tiff", artwork)
    with DSStore.open(str(volume / ".DS_Store"), "r") as store:
        window = store["."]["bwsp"]
        icons = store["."]["icvp"]
        alias = Alias.from_bytes(icons["backgroundImageAlias"])
        if (window["ShowToolbar"] or window["ShowSidebar"] or
                not window["WindowBounds"].endswith("{%d, %d}}" % WINDOW) or
                icons["backgroundType"] != 2 or alias.target.filename != ".background.tiff" or
                icons["iconSize"] != ICON_SIZE or icons["arrangeBy"] != "none"):
            raise ValueError("Unexpected Finder window layout")
        for name, location in LOCATIONS.items():
            if tuple(store[name]["Iloc"]) != location:
                raise ValueError(f"Incorrect position for {name}")


def build(app, image):
    import dmgbuild

    work = image.parent
    artwork = work / "Installer.tiff"
    run("xcrun", "swift", "scripts/render-installer.swift", work)
    run("tiffutil", "-cathidpicheck", work / "Installer.png", work / "Installer@2x.png", "-out", artwork)
    dmgbuild.build_dmg(str(image), "Naveway", lookForHiDPI=False, settings={
        "format": "UDZO",
        "files": [(str(app), "Naveway.app")],
        "symlinks": {"Applications": "/Applications"},
        "icon": str(app / "Contents/Resources/AppIcon.icns"),
        "background": str(artwork),
        "window_rect": ((200, 130), WINDOW),
        "icon_locations": LOCATIONS,
        "icon_size": ICON_SIZE,
        "text_size": 14,
    })
    run("scripts/sign-local.sh", image)
    with mounted_installer(image) as mounted:
        verify_layout(mounted, app, artwork)
    print("Verified read-only DMG, application, Applications link and Finder layout.")


if __name__ == "__main__":
    load_tools()
    build(Path(sys.argv[1]).absolute(), Path(sys.argv[2]).absolute())
