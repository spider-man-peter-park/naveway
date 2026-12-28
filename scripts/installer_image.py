"""Read only the signed Naveway installer, without opening Finder or the bundled app."""
from contextlib import contextmanager
import os
from pathlib import Path
import subprocess
import time


@contextmanager
def mounted_installer(image: Path):
    volume = image.parent / "mounted"
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", image], check=True)
    subprocess.run(["/usr/bin/hdiutil", "verify", "-quiet", image], check=True)
    subprocess.run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
                    "-quiet", "-mountpoint", volume, image], check=True)
    try:
        visible = {item.name for item in volume.iterdir() if not item.name.startswith(".")}
        app = volume / "Naveway.app"
        if visible != {"Naveway.app", "Applications"} or os.readlink(volume / "Applications") != "/Applications":
            raise ValueError("Unexpected installer contents or Applications link")
        if app.is_symlink() or not app.is_dir():
            raise ValueError("Missing Naveway application")
        yield app
    finally:
        for attempt in range(4):
            result = subprocess.run(["/usr/bin/hdiutil", "detach", "-quiet", volume])
            if not result.returncode:
                break
            if attempt == 3:
                result.check_returncode()
            time.sleep(0.5)
