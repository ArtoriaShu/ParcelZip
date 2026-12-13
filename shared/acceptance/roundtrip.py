"""Run native ParcelZip archive round trips, optionally exchanging packs between platforms."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
import zipfile

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
CASES = [(fmt, level, "plain") for fmt in ("zip", "7z") for level in (0, 1, 3, 5, 7, 9)]
CASES += [(fmt, 5, "plain") for fmt in ("tar", "tar.gz", "tar.bz2", "tar.xz")]
CASES += [("zip", 5, "aes"), ("zip", 5, "classic"), ("7z", 5, "data"), ("7z", 5, "header"),
          ("zip", 0, "split"), ("7z", 0, "split"), ("7z", 5, "sfx"), ("zip", 5, "comment")]


def build(work: Path, *, optimize: bool = False) -> Path:
    if sys.platform == "win32":
        subprocess.run(["dotnet", "build", HERE / "ArchiveProbe.csproj", "-c", "Release", "--disable-build-servers",
                        "--artifacts-path", work / "artifacts", "-o", work / "probe"], check=True)
        return work / "probe/ArchiveProbe.exe"
    if sys.platform != "darwin":
        raise SystemExit("Requires macOS or Windows")
    core = ROOT / "macos/ParcelZip/Core"
    obj = work / "accel.o"
    binary = work / "ArchiveProbe"
    subprocess.run(["xcrun", "clang", "-O3", "-c", core / "FastZipAccel.c", "-o", obj], check=True)
    subprocess.run(["xcrun", "swiftc", *(["-O"] if optimize else []), "-parse-as-library", "-swift-version", "6",
                    "-import-objc-header", core / "FastZipAccel.h", "-lz", "-framework", "Cocoa",
                    "-framework", "CryptoKit", "-o", binary, obj, *sorted(core.glob("*.swift")),
                    *sorted((ROOT / "macos/Shared").glob("*.swift")), HERE / "ArchiveProbe.swift"], check=True)
    return binary


def digest(directory: Path) -> dict:
    result = {}
    for item in sorted(directory.rglob("*")):
        name = unicodedata.normalize("NFC", item.relative_to(directory).as_posix())
        if item.is_symlink() or name in result:
            raise ValueError(f"Unexpected link or duplicate {name}")
        result[name] = None if item.is_dir() else hashlib.sha256(item.read_bytes()).hexdigest()
    return result


def check_feature(archive: Path, feature: str) -> None:
    if feature in ("aes", "classic"):
        with zipfile.ZipFile(archive) as container:
            entries = [entry for entry in container.infolist() if entry.file_size]
            if not entries or not all(entry.flag_bits & 1 and
                                      (entry.compress_type == 99) == (feature == "aes") for entry in entries):
                raise ValueError("Unexpected ZIP encryption method")
    if feature == "sfx":
        stub = (ROOT / ("windows/ParcelZip.App/Bin" if sys.platform == "win32" else "macos/Resources/Bin")) / "7z.sfx"
        if not archive.read_bytes().startswith(stub.read_bytes()):
            raise ValueError("SFX stub missing or changed")


def run(work: Path, packs: Path, importing: bool) -> int:
    binary = build(work)
    # Only the archive probes should use the disposable cache. Compiler servers
    # can keep files open beyond the lifetime of this process on Windows.
    if sys.platform == "darwin":
        os.environ["TMPDIR"] = str(work)
    else:
        os.environ["TEMP"] = os.environ["TMP"] = str(work)
    folder = work / "input" / "资料 café"
    (folder / "empty").mkdir(parents=True)
    (folder / "zero.txt").touch()
    (folder / "画像サンプル.txt").write_bytes("日本語 · 中文 · 한글 · café\n".encode())
    (folder / "a b[1].bin").write_bytes(bytes(range(256)) * 4800)
    expected = digest(folder.parent)
    print(json.dumps(expected, ensure_ascii=True), flush=True)
    manifest = packs / "sha256.json"
    if importing and digest_archives(packs) != json.loads(manifest.read_text(encoding="utf-8")):
        raise ValueError("Archive hashes differ from the producing platform")
    failures = 0
    for i, (fmt, level, feature) in enumerate(CASES, 1):
        key = f"{i:02}"
        base = packs / (key + (".exe" if feature == "sfx" else "." + fmt))
        output = work / "extracted" / key
        options = [fmt, str(level), feature]
        try:
            if not importing:
                subprocess.run([binary, "create", folder, base, *options], check=True, timeout=90)
                if digest(folder.parent) != expected:
                    raise ValueError("Creation changed input files")
            archive = Path(str(base) + ".001") if feature == "split" else base
            if feature == "split" and not Path(str(base) + ".002").is_file():
                raise ValueError("No second volume")
            before = digest_archives(packs, key)
            if not archive.is_file():
                raise ValueError("Missing archive")
            check_feature(archive, feature)
            output.mkdir(parents=True)
            subprocess.run([binary, "extract", output, archive, *options], check=True, timeout=90)
            actual = digest(output)
            if actual != expected:
                raise ValueError(f"Unexpected output tree or hash {actual}")
            if before != digest_archives(packs, key):
                raise ValueError("Extraction changed input archive")
            print("PASS", key, *options, *before.values(), flush=True)
        except (ValueError, OSError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
            print("FAIL", key, *options, str(error).replace("\n", " "), flush=True)
            failures += 1
    if not importing and not failures:
        manifest.write_text(json.dumps(digest_archives(packs), indent=2), encoding="utf-8")
    return int(failures != 0)


def digest_archives(packs: Path, key: str = "[0-9][0-9]") -> dict[str, str]:
    return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(packs.glob(key + ".*"))}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    exchange = parser.add_mutually_exclusive_group()
    exchange.add_argument("--export", type=Path, help="Write the generated archives to a new directory")
    exchange.add_argument("--verify", type=Path, help="Read the peer platform's generated archives")
    args = parser.parse_args()
    packs = args.export or args.verify
    if packs:
        packs = packs.resolve()
    os.chdir(ROOT)
    with tempfile.TemporaryDirectory(prefix="ParcelZipRoundTrip-") as tmp:
        work = Path(tmp)
        packs = packs or work / "packs"
        if not args.verify:
            packs.mkdir(parents=True)
        return run(work, packs, bool(args.verify))


if __name__ == "__main__":
    sys.exit(main())
