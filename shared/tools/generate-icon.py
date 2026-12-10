#!/usr/bin/env python3
"""Install ParcelZip's app icons on both platforms from the brand kit in shared/assets/brand.

The brand kit is the single source of truth (cube mark with the orange zipper insert):
- appicon-macos.svg / appicon-macos-1024.png and AppIcon.icns: the macOS app icon
- appicon-windows.svg / appicon-windows-{256,512}.png and AppIcon.ico: the Windows app icon
- logo-*.svg: the mark and the horizontal / vertical lockups (light and dark) for web and docs

Run on macOS (uses sips). windows/scripts/generate-win-assets.py calls install_windows().
"""

import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
BRAND = ROOT / "shared" / "assets" / "brand"

MACOS_ICNS = ROOT / "macos" / "Resources" / "AppIcon.icns"
APP_ASSETS = ROOT / "windows" / "ParcelZip.App" / "Assets"
SPARSE_ASSETS = ROOT / "windows" / "ParcelZip.ShellExt" / "SparsePackage" / "Assets"


def install_macos() -> None:
    """The macOS icns is shipped in the brand kit (hand-checked small sizes)."""
    MACOS_ICNS.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(BRAND / "AppIcon.icns", MACOS_ICNS)
    print(f"Installed {MACOS_ICNS.relative_to(ROOT)}")


def install_windows() -> None:
    """Windows ICO and 256 px PNG from the brand kit; the package logos are scaled from the 512 px master."""
    APP_ASSETS.mkdir(parents=True, exist_ok=True)
    SPARSE_ASSETS.mkdir(parents=True, exist_ok=True)
    shutil.copy2(BRAND / "AppIcon.ico", APP_ASSETS / "AppIcon.ico")
    shutil.copy2(BRAND / "appicon-windows-256.png", APP_ASSETS / "AppIcon-256.png")

    if sys.platform != "darwin":
        print("Skipping Windows package logo resize on non-macOS host (checked-in PNGs used).")
        return
    master = BRAND / "appicon-windows-512.png"
    targets = [
        (44, APP_ASSETS / "Square44x44Logo.png"),
        (150, APP_ASSETS / "Square150x150Logo.png"),
        (50, APP_ASSETS / "StoreLogo.png"),
        (44, SPARSE_ASSETS / "Square44x44Logo.png"),
        (150, SPARSE_ASSETS / "Square150x150Logo.png"),
        (50, SPARSE_ASSETS / "StoreLogo.png"),
    ]
    with tempfile.TemporaryDirectory(prefix="parcelzip-icon-") as tmp:
        for size, path in targets:
            scaled = pathlib.Path(tmp) / f"logo_{size}.png"
            subprocess.run(["sips", "-z", str(size), str(size), str(master), "--out", str(scaled)],
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            shutil.copy2(scaled, path)
    print("Installed Windows AppIcon.ico, AppIcon-256.png and the package logos")


def main() -> None:
    install_macos()
    install_windows()


if __name__ == "__main__":
    main()
