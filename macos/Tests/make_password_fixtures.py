"""Create nested ZipCrypto samples entirely in the verification runner's temporary directory."""

from pathlib import Path
import runpy
import subprocess
import sys


def main(output: Path) -> None:
    corpus = runpy.run_path(str(Path(__file__).resolve().parents[2] / "shared/tools/generate-test-corpus.py"))
    entry = corpus["ZipEntrySpec"]
    build_zip = corpus["build_zip_bytes"]
    png = output / "source.png"
    jpg = output / "expected.jpg"
    png.write_bytes(corpus["make_tiny_png"]())
    subprocess.run(["sips", "-s", "format", "jpeg", png, "--out", jpg], check=True, stdout=subprocess.DEVNULL)

    nested = build_zip([entry("images/needle.txt", b"result")])
    (output / "browser.zip").write_bytes(build_zip(
        [entry(f"{i}.jpg", jpg.read_bytes()) for i in range(4)] +
        [entry("sub/", b""), entry("sub/4.jpg", jpg.read_bytes()), entry("nested.zip", nested)]))

    (output / "large-list.zip").write_bytes(build_zip(
        [entry(f"root/item-{i}.txt", b"x", compress=False) for i in range(5000)]))
    (output / "single.zip").write_bytes(build_zip([entry("root/a.txt", b"alpha")]))
    (output / "multi.zip").write_bytes(build_zip([entry("a.txt", b"alpha"), entry("sub/b.txt", b"beta")]))
    (output / "drag.zip").write_bytes(build_zip([
        entry(path, path.encode()) for path in
        ("a/photo.png", "b/photo.png", "c/PHOTO.png", "d/photo (2).png")
    ]))

    # Write the NFC path directly to ZIP records so filesystem normalization cannot change it.
    image = entry("画像サンプル.jpg", jpg.read_bytes(), encrypt=True)
    for variant, password in [("same", "outer-fixture"), ("different", "inner-fixture")]:
        inner = build_zip([image], force_zip64=True, password=password)
        outer = build_zip([entry("inner.zi删除p", inner, encrypt=True)], password="outer-fixture")
        with (output / f"{variant}.mp4").open("wb") as archive:
            archive.write(corpus["make_fake_mp4_prefix"]())
            archive.seek(16 * 1024 * 1024)
            archive.write(outer)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
