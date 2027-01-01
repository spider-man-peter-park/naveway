#!/usr/bin/env python3
import argparse
import ctypes
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile


APP_NAME = "Naveway.app"
BUNDLE_ID = "io.github.spider-man-peter-park.naveway"
EXECUTABLE = "Contents/MacOS/Naveway"
DEFAULT_OUTPUT = Path(__file__).resolve().parent.parent / "build"
RENAME_SWAP = 0x00000002
RENAME_EXCL = 0x00000004


def verify_bundle(bundle):
    if bundle.is_symlink() or not bundle.is_dir():
        raise ValueError(f"Expected a Naveway app directory at {bundle}.")
    with (bundle / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleExecutable") != "Naveway":
        raise ValueError(f"Unexpected bundle identifier or executable at {bundle}.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", bundle], check=True)


def designated_requirement(bundle):
    result = subprocess.run(["/usr/bin/codesign", "-dr", "-", bundle], check=True, text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    prefix = "designated => "
    for line in result.stdout.splitlines():
        if line.startswith(prefix):
            return line[len(prefix):]
        # codesign marks the implicit requirement of an ad hoc signature with "# ".
        # Accept only its exact CDHash, never an arbitrary commented expression.
        implicit = re.fullmatch(r'# designated => (cdhash H"[0-9a-fA-F]{40}")', line)
        if implicit:
            return implicit.group(1)
    raise ValueError(f"Cannot read the signing requirement for {bundle}.")


def require_signing_continuity(installed, candidate):
    verify_bundle(installed)
    current = designated_requirement(installed)
    incoming = designated_requirement(candidate)
    for requirement, replacement in [(current, candidate), (incoming, installed)]:
        if subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict",
                           "-R", "=" + requirement, replacement]).returncode != 0:
            reason = "The installer and installed app use incompatible signing requirements."
            if current.startswith('cdhash H"'):
                reason += (" The installed ad hoc signature is tied to this specific build."
                           " Keeping its path alone cannot preserve its identity.")
            raise ValueError(reason)


def file_digest(path):
    with path.open("rb") as stream:
        sha256 = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha256.update(chunk)
    return sha256.hexdigest()


def verify_zip_paths(archive):
    with zipfile.ZipFile(archive) as source:
        for member in source.infolist():
            name = member.orig_filename
            parts = name.split("/")
            if (parts[0] not in {APP_NAME, "__MACOSX"} or ".." in parts or "\\" in name or "\0" in name
                    or stat.S_ISLNK(member.external_attr >> 16)):
                raise ValueError("The ZIP contains an unexpected path.")


def prepare_candidate(archive, digest, staging, installed):
    image = archive.suffix.lower() == ".dmg"
    snapshot = staging / ("Naveway.dmg" if image else "Naveway.zip")
    subprocess.run(["/usr/bin/ditto", "--qtn", archive, snapshot], check=True)
    if file_digest(snapshot) != digest:
        raise ValueError("The installer does not match the supplied SHA-256.")
    # Only the installed bundle should be registered when the executable runs.
    candidate = staging / "Naveway.verify"
    if image:
        from installer_image import mounted_installer
        with mounted_installer(snapshot) as app:
            verify_bundle(app)
            bundle_manifest(app)
            subprocess.run(["/usr/bin/ditto", "--qtn", app, candidate], check=True)
    else:
        verify_zip_paths(snapshot)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", "--qtn", snapshot, staging], check=True)
        (staging / APP_NAME).rename(candidate)
    verify_bundle(candidate)
    if installed is not None:
        require_signing_continuity(installed, candidate)
    subprocess.run([candidate / EXECUTABLE, "--verify-resources"], check=True)
    return candidate


def bundle_manifest(bundle):
    manifest = {}
    folders = [bundle]
    while folders:
        for item in folders.pop().iterdir():
            relative = item.relative_to(bundle)
            mode = item.lstat().st_mode
            if stat.S_ISDIR(mode):
                manifest[relative] = None
                folders.append(item)
            elif stat.S_ISREG(mode):
                manifest[relative] = (mode & 0o111, file_digest(item))
            else:
                raise ValueError(f"Unexpected file type at {relative}.")
    return manifest


def verify_installed_contents(installed, candidate):
    expected = bundle_manifest(candidate)
    current = bundle_manifest(installed)
    for name in sorted(expected.keys() | current.keys()):
        if name not in expected or name not in current or expected[name] != current[name]:
            raise ValueError(f"The installed app differs from the installer at {name}.")


def verify_only(archive, digest, output, *, match_installed=False):
    output = output.resolve()
    if output.exists() and not output.is_dir():
        raise NotADirectoryError(output)
    installed = output / APP_NAME
    previous = installed.lstat() if os.path.lexists(installed) else None
    if match_installed and not previous:
        raise ValueError(f"No installed Naveway app at {installed}.")
    with tempfile.TemporaryDirectory(prefix="naveway-verify.") as work:
        candidate = prepare_candidate(archive, digest, Path(work), installed if previous else None)
        if match_installed:
            verify_installed_contents(installed, candidate)
    current = installed.lstat() if os.path.lexists(installed) else None
    if (previous is None) != (current is None) or (previous and not os.path.samestat(previous, current)):
        raise ValueError("The installed bundle changed during verification. Run the check again.")
    kind = "DMG" if archive.suffix.lower() == ".dmg" else "ZIP"
    if match_installed:
        print(f"Verified matching file contents, executable permissions and signatures at {installed}.")
    elif previous:
        print(f"Verified {kind} and matching signing requirements for {installed}.")
    else:
        print(f"Verified {kind} for a first installation at {installed}.")
    print("No installation was performed.")


def replace_bundle(candidate, installed, previous):
    if previous is not None:
        processes = subprocess.check_output(["/bin/ps", "-axo", "comm="], text=True)
        if any(line.strip() == str(installed / EXECUTABLE) for line in processes.splitlines()):
            raise ValueError("Quit the installed Naveway before updating it.")
        current = installed.lstat()
        if (current.st_dev, current.st_ino) != (previous.st_dev, previous.st_ino):
            raise ValueError("The installed bundle changed during verification. Run the installer again.")

    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    # An upgrade atomically exchanges the two bundles. A first install must claim an empty path.
    flags = RENAME_SWAP if previous is not None else RENAME_EXCL
    if rename(os.fsencode(candidate), os.fsencode(installed), flags) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), installed)


def finish_build(candidate, mode):
    """Finalize only the private, same-volume staging folder made by build-app.sh."""
    if (mode not in {"build", "verify-update", "update-existing"} or candidate.name != "Naveway.verify"
            or not re.fullmatch(r"package\.[a-zA-Z0-9]{6}", candidate.parent.name)
            or candidate.parent.is_symlink()):
        raise ValueError("Unexpected local build stage or update mode.")
    installed = candidate.parent.parent.resolve() / APP_NAME
    previous = installed.lstat() if os.path.lexists(installed) else None
    if previous is None and mode != "build":
        raise ValueError(f"No installed Naveway app at {installed}.")
    verify_bundle(candidate)
    if previous is not None:
        require_signing_continuity(installed, candidate)
    # Never run a changed build that failed the fixed installation's requirements.
    subprocess.run([candidate / EXECUTABLE, "--verify-resources"], check=True)
    if mode == "verify-update":
        if not os.path.samestat(previous, installed.lstat()):
            raise ValueError("The installed bundle changed during verification. Run the check again.")
        print(f"Verified signing compatibility with {installed}. No installation was performed.")
        return

    # Share the archive installer's lock and atomic swap. The old bundle stays
    # under the temporary .verify name until the build script removes the stage.
    descriptor = os.open(installed.parent / ".naveway-install.lock",
                         os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if previous is not None:
            require_signing_continuity(installed, candidate)
        replace_bundle(candidate, installed, previous)
    finally:
        os.close(descriptor)
    print(installed)


def install(archive, digest, output):
    output.mkdir(parents=True, exist_ok=True)
    output = output.resolve()
    installed = output / APP_NAME
    descriptor = os.open(output / ".naveway-install.lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        previous = installed.lstat() if os.path.lexists(installed) else None
        with tempfile.TemporaryDirectory(prefix=".naveway-install.", dir=output) as work:
            candidate = prepare_candidate(archive, digest, Path(work), installed if previous else None)
            replace_bundle(candidate, installed, previous)
    finally:
        os.close(descriptor)
    print(f"{'Updated' if previous is not None else 'Installed'} {installed}")


def main():
    parser = argparse.ArgumentParser(description="Install or update Naveway from a verified local DMG or ZIP.")
    parser.add_argument("archive", type=Path, help="Path to a trusted Naveway.dmg or Naveway.zip")
    parser.add_argument("sha256", help="The expected SHA-256 from its build or validation log")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Directory for Naveway.app")
    check = parser.add_mutually_exclusive_group()
    check.add_argument("--verify-only", action="store_true",
                       help="Check the package, resources and signing compatibility without installing or quitting Naveway")
    check.add_argument("--verify-installed", action="store_true",
                       help="Also compare the installed app to the package without replacing it")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Naveway requires macOS.")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", args.sha256):
        parser.error("Supply a 64-digit SHA-256 checksum.")
    try:
        if args.verify_only or args.verify_installed:
            verify_only(args.archive, args.sha256.lower(), args.output, match_installed=args.verify_installed)
        else:
            install(args.archive, args.sha256.lower(), args.output)
    except (ValueError, OSError, plistlib.InvalidFileException, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Naveway installation: {error}\n")


if __name__ == "__main__":
    main()
