"""Opt-in extraction stress tests. The large case needs 22 GiB of free temporary storage."""
import argparse
import hashlib
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import time
import zipfile

ROOT = Path(__file__).resolve().parents[2]
PROBES = runpy.run_path(str(ROOT / "shared/acceptance/roundtrip.py"))


def exercise(probe, work, large):
    env = dict(os.environ, TMPDIR=str(work), TMP=str(work), TEMP=str(work))

    def run(action, directory, archive, feature):
        return subprocess.check_output([probe, action, directory, archive, "zip", "5", feature],
                                       cwd=ROOT, text=True, timeout=600, env=env)

    source = work / "source"
    source.mkdir()
    content = b"ParcelZip nested stress fixture"
    (source / "leaf.txt").write_bytes(content)
    for depth in range(3):
        parent = work / f"layer{depth}"
        parent.mkdir()
        archive = parent / f"nested{depth}.zip"
        run("create", source, archive, "aes")
        PROBES["check_feature"](archive, "aes")
        source = parent
    output = work / "nested-output"
    output.mkdir()
    run("extract", output, archive, "aes")
    if [p.read_bytes() for p in output.rglob("leaf.txt")] != [content]:
        raise ValueError("Nested payload mismatch")
    print("Three nested AES ZIPs verified", flush=True)

    if not large:
        return
    if shutil.disk_usage(work).free < 22 * 1024**3:
        raise OSError("Need at least 22 GiB free for --large")
    block = bytes(range(256)) * 32768
    expected = hashlib.sha256()
    archive = work / "large.zip"
    with zipfile.ZipFile(archive, "w") as pack:
        with pack.open("payload.bin", "w", force_zip64=True) as stream:
            for _ in range(1281):
                stream.write(block)
                expected.update(block)
    output = work / "large-output"
    output.mkdir()
    start = time.perf_counter()
    peak = int(run("benchmark-extract", output, archive, "plain"))
    elapsed = time.perf_counter() - start
    payload, = output.rglob("payload.bin")
    actual = hashlib.sha256()
    with payload.open("rb") as stream:
        while chunk := stream.read(len(block)):
            actual.update(chunk)
    if actual.digest() != expected.digest():
        raise ValueError("ZIP64 payload mismatch")
    print(f"{payload.stat().st_size / 2**20:.0f} MiB stored ZIP64 verified. Extraction took "
          f"{elapsed:.2f}s ({payload.stat().st_size / 2**20 / elapsed:.1f} MiB/s), "
          f"probe peak {peak / 2**20:.1f} MiB")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--large", action="store_true", help="Also extract a 10 GiB + 8 MiB ZIP64 file")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        exercise(PROBES["build"](work, optimize=True), work, args.large)
