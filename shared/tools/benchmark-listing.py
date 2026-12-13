"""Measure cold listing time and peak working set in a fresh native process per sample."""
import argparse
import json
from pathlib import Path
import platform
import runpy
import statistics
import subprocess
import tempfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--scales", default="10000,100000")
    parser.add_argument("--json-out", type=Path)
    args = parser.parse_args()
    try:
        scales = [int(n) for n in args.scales.split(",")]
    except ValueError:
        parser.error("Expected comma-separated entry counts")
    if args.runs < 1 or min(scales) < 1:
        parser.error("Run and entry counts must be positive")

    here = Path(__file__).resolve().parent
    build = runpy.run_path(str(here.parent / "acceptance/roundtrip.py"))["build"]
    build_zip = runpy.run_path(str(here / "run-perf-benchmark.py"))["build_large_zip"]
    results = []
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        probe = build(work, optimize=True)
        for scale in scales:
            archive = work / f"{scale}.zip"
            build_zip(archive, scale, 128)
            times, peaks = [], []
            for _ in range(args.runs):
                row = subprocess.check_output([probe, "benchmark-list", archive], text=True, cwd=here.parents[1])
                count, elapsed, peak = row.strip().split()
                if int(count) != scale:
                    raise ValueError(f"Expected {scale} entries, got {count}")
                times.append(round(float(elapsed), 3))
                peaks.append(round(int(peak) / 1048576, 2))
            results.append(dict(entries=scale, listMs=times, peakMiB=peaks,
                                medianMs=statistics.median(times), medianPeakMiB=statistics.median(peaks)))
    report = json.dumps(dict(platform=platform.platform(), results=results), indent=2)
    print(report)
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(report + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
