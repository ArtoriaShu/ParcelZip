#!/usr/bin/env python3
"""Opt-in reproducible 10k / 100k large directory and archive performance harness for ParcelZip.

Works cross-platform on macOS and Windows using Python 3.9+ stdlib plus bundled
7-Zip (`7zz` on macOS, `7z.exe` on Windows). On macOS, pass `--macos-core-bin`
(or invoke `./macos/scripts/run-perf-benchmark.sh`) to also measure ParcelZip's
native Swift core (`PolyglotDetector`, `SevenZipEngine`, `PreviewCacheManager`,
and `FastZipExtractor`).

This script is strictly opt-in and is NOT executed by default unit tests or CI.
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import platform
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

# Reuse tiny valid JPEG & 7z discovery logic cleanly without importing side effects
TINY_JPEG_BYTES = bytes(
    [
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01,
        0x01, 0x01, 0x00, 0x48, 0x00, 0x48, 0x00, 0x00, 0xFF, 0xDB, 0x00, 0x43,
        0x00, 0x08, 0x06, 0x06, 0x07, 0x06, 0x05, 0x08, 0x07, 0x07, 0x07, 0x09,
        0x09, 0x08, 0x0A, 0x0C, 0x14, 0x0D, 0x0C, 0x0B, 0x0B, 0x0C, 0x19, 0x12,
        0x13, 0x0F, 0x14, 0x1D, 0x1A, 0x1F, 0x1E, 0x1D, 0x1A, 0x1C, 0x1C, 0x20,
        0x24, 0x2E, 0x27, 0x20, 0x22, 0x2C, 0x23, 0x1C, 0x1C, 0x28, 0x37, 0x29,
        0x2C, 0x30, 0x31, 0x34, 0x34, 0x34, 0x1F, 0x27, 0x39, 0x3D, 0x38, 0x32,
        0x3C, 0x2E, 0x33, 0x34, 0x32, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01,
        0x00, 0x01, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x09, 0xFF, 0xC4, 0x00, 0x14, 0x10, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00,
        0xD2, 0xCF, 0x20, 0xFF, 0xD9,
    ]
)


def find_7z_binary(explicit: Optional[str]) -> Path:
    if explicit:
        p = Path(explicit)
        if p.is_file():
            return p.resolve()
        raise FileNotFoundError(f"Specified --7z binary not found: {explicit}")

    repo_root = Path(__file__).resolve().parents[2]
    candidates = [
        repo_root / "macos" / "Resources" / "Bin" / "7zz",
        repo_root / "windows" / "ParcelZip.App" / "Bin" / "7z.exe",
    ]
    for candidate in candidates:
        if candidate.is_file():
            if platform.system() == "Windows" and candidate.suffix.lower() == ".exe":
                return candidate
            if platform.system() != "Windows" and candidate.name == "7zz" and os.access(candidate, os.X_OK):
                return candidate
    for name in ("7zz", "7z"):
        found = shutil.which(name)
        if found:
            return Path(found)
    raise FileNotFoundError("Could not find 7zz/7z binary. Pass --7z <path> or fetch bundled 7-Zip first.")


def get_7z_version(seven_zip: Path) -> str:
    proc = subprocess.run([str(seven_zip), "i"], capture_output=True, text=True)
    for line in (proc.stdout + "\n" + proc.stderr).splitlines():
        line = line.strip()
        if line.startswith("7-Zip"):
            return line
    return "unknown"


def summarize_ms(samples: List[float]) -> Dict[str, float]:
    return {
        "runs": len(samples),
        "minMs": round(min(samples), 3),
        "medianMs": round(statistics.median(samples), 3),
        "maxMs": round(max(samples), 3),
    }


def build_large_zip(archive_path: Path, count: int, payload_bytes: int, bucket_count: int = 100) -> Tuple[str, float]:
    """Create a deterministic Store-mode ZIP (auto ZIP64 at >= 65535 entries) with `count` files."""
    t0 = time.perf_counter()
    fixed_time = (2026, 1, 15, 12, 30, 0)
    base_payload = (b"ParcelZip-Bench-Payload-" * ((payload_bytes // 24) + 2))[:payload_bytes]
    mid_idx = count // 2
    preview_entry_name = f"bucket_{mid_idx % bucket_count:03d}/preview_{mid_idx:06d}.jpg"

    with zipfile.ZipFile(archive_path, mode="w", compression=zipfile.ZIP_STORED, allowZip64=True) as zf:
        for i in range(count):
            bucket = i % bucket_count
            if i == mid_idx:
                name = preview_entry_name
                data = TINY_JPEG_BYTES
            else:
                name = f"bucket_{bucket:03d}/item_{i:06d}.txt"
                prefix = f"{i:06d}:".encode("ascii")
                data = (prefix + base_payload)[:payload_bytes]
            zi = zipfile.ZipInfo(filename=name, date_time=fixed_time)
            zi.compress_type = zipfile.ZIP_STORED
            zf.writestr(zi, data)

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return preview_entry_name, elapsed_ms


def build_large_directory(dir_path: Path, count: int, payload_bytes: int, bucket_count: int = 100) -> float:
    """Create a deterministic nested directory tree with `count` files on disk."""
    t0 = time.perf_counter()
    dir_path.mkdir(parents=True, exist_ok=True)
    buckets: List[Path] = []
    for b in range(bucket_count):
        bp = dir_path / f"dir_{b:03d}"
        bp.mkdir(exist_ok=True)
        buckets.append(bp)

    base_payload = (b"ParcelZip-DirBench-" * ((payload_bytes // 19) + 2))[:payload_bytes]
    for i in range(count):
        target = buckets[i % bucket_count] / f"file_{i:06d}.txt"
        target.write_bytes((f"{i:06d}:".encode("ascii") + base_payload)[:payload_bytes])

    return (time.perf_counter() - t0) * 1000.0


def run_timed_cmd(cmd: List[str], *, cwd: Optional[Path] = None) -> float:
    t0 = time.perf_counter()
    subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    return (time.perf_counter() - t0) * 1000.0


def benchmark_scale(
    scale: int,
    *,
    workloads: List[str],
    runs: int,
    payload_bytes: int,
    seven_zip: Path,
    macos_core_bin: Optional[Path],
    scratch_root: Path,
) -> Dict[str, Any]:
    scale_dir = scratch_root / f"scale_{scale}"
    scale_dir.mkdir(parents=True, exist_ok=True)
    result: Dict[str, Any] = {
        "scale": scale,
        "payloadBytes": payload_bytes,
        "workloads": {},
    }

    if "archive" in workloads:
        archive_path = scale_dir / f"bench_{scale}.zip"
        preview_entry, build_ms = build_large_zip(archive_path, scale, payload_bytes)
        archive_size = archive_path.stat().st_size

        list_7z_samples: List[float] = []
        single_7z_samples: List[float] = []
        extract_7z_samples: List[float] = []

        for r in range(runs):
            list_7z_samples.append(run_timed_cmd([str(seven_zip), "l", "-slt", str(archive_path)]))
            single_7z_samples.append(run_timed_cmd([str(seven_zip), "e", "-so", str(archive_path), preview_entry]))

            ext_dir = scale_dir / f"extract_7z_run_{r}"
            if ext_dir.exists():
                shutil.rmtree(ext_dir)
            ext_dir.mkdir(parents=True, exist_ok=True)
            extract_7z_samples.append(
                run_timed_cmd([str(seven_zip), "x", "-y", f"-o{ext_dir}", str(archive_path)])
            )
            shutil.rmtree(ext_dir, ignore_errors=True)

        archive_metrics: Dict[str, Any] = {
            "archiveSizeBytes": archive_size,
            "isZip64Expected": scale >= 65535,
            "setupBuildZipMs": round(build_ms, 3),
            "sevenZipListSlt": summarize_ms(list_7z_samples),
            "sevenZipSingleEntryStream": summarize_ms(single_7z_samples),
            "sevenZipExtractAll": summarize_ms(extract_7z_samples),
        }

        if macos_core_bin is not None:
            detect_samples: List[float] = []
            core_list_samples: List[float] = []
            preview_cold_samples: List[float] = []
            preview_hit_samples: List[float] = []
            preview_warm_samples: List[float] = []
            fast_extract_samples: List[float] = []
            smart_extract_samples: List[float] = []
            used_fast_all = True
            for _ in range(runs):
                proc = subprocess.run(
                    [str(macos_core_bin), "--benchmark", str(archive_path), preview_entry],
                    check=True,
                    capture_output=True,
                    text=True,
                )
                line = proc.stdout.strip().splitlines()[-1]
                payload = json.loads(line)
                detect_samples.append(float(payload["quickDetectMs"]))
                core_list_samples.append(float(payload["listArchiveMs"]))
                preview_cold_samples.append(float(payload["previewColdMs"]))
                preview_hit_samples.append(float(payload["previewCacheHitMs"]))
                preview_warm_samples.append(float(payload["previewWarmIndexMs"]))
                fast_extract_samples.append(float(payload["fastExtractMs"]))
                smart_extract_samples.append(float(payload["smartExtractMs"]))
                used_fast_all = used_fast_all and bool(payload["usedFastPath"])

            archive_metrics["macosCore"] = {
                "usedFastPath": used_fast_all,
                "polyglotQuickDetect": summarize_ms(detect_samples),
                "sevenZipEngineList": summarize_ms(core_list_samples),
                "previewCold": summarize_ms(preview_cold_samples),
                "previewCacheHit": summarize_ms(preview_hit_samples),
                "previewWarmIndex": summarize_ms(preview_warm_samples),
                "fastZipExtractAll": summarize_ms(fast_extract_samples),
                "smartExtract": summarize_ms(smart_extract_samples),
            }

        result["workloads"]["archive"] = archive_metrics

    if "directory" in workloads:
        src_tree = scale_dir / f"dir_{scale}"
        dir_build_ms = build_large_directory(src_tree, scale, payload_bytes)
        compress_samples: List[float] = []
        last_zip_size = 0
        for r in range(runs):
            out_zip = scale_dir / f"dir_packed_{scale}_run_{r}.zip"
            if out_zip.exists():
                out_zip.unlink()
            compress_samples.append(
                run_timed_cmd([str(seven_zip), "a", "-tzip", "-mx=0", "-y", str(out_zip), str(src_tree)])
            )
            last_zip_size = out_zip.stat().st_size
            out_zip.unlink(missing_ok=True)

        shutil.rmtree(src_tree, ignore_errors=True)
        result["workloads"]["directory"] = {
            "setupCreateDirectoryMs": round(dir_build_ms, 3),
            "packedArchiveSizeBytes": last_zip_size,
            "sevenZipPackStoreZip": summarize_ms(compress_samples),
        }

    return result


def print_markdown_report(report: Dict[str, Any]) -> None:
    env = report["environment"]
    print("\n### ParcelZip Benchmark Environment")
    print(f"- **Timestamp (UTC)**: {env['timestampUtc']}")
    print(f"- **OS**: {env['platform']} ({env['machine']})")
    print(f"- **CPU cores (logical)**: {env['cpuCount']}")
    print(f"- **Python**: {env['pythonVersion']}")
    print(f"- **7-Zip**: {env['sevenZipVersion']}")
    print(f"- **Runs per metric**: {report['runs']}")

    print("\n### Measured Results (median ms)")
    print("| Scale | Workload / Metric | Median (ms) | Min (ms) | Max (ms) |")
    print("| ---: | --- | ---: | ---: | ---: |")
    for item in report["results"]:
        scale = f"{item['scale']:,}"
        w = item["workloads"]
        if "directory" in w:
            d = w["directory"]
            m = d["sevenZipPackStoreZip"]
            print(f"| {scale} | Directory -> Store ZIP (`7z a -tzip -mx=0`) | {m['medianMs']:.2f} | {m['minMs']:.2f} | {m['maxMs']:.2f} |")
        if "archive" in w:
            a = w["archive"]
            for label, key in [
                ("Archive list (`7z l -slt`)", "sevenZipListSlt"),
                ("Single-entry stream (`7z e -so`)", "sevenZipSingleEntryStream"),
                ("Full extract (`7z x`)", "sevenZipExtractAll"),
            ]:
                m = a[key]
                print(f"| {scale} | {label} | {m['medianMs']:.2f} | {m['minMs']:.2f} | {m['maxMs']:.2f} |")
            if "macosCore" in a:
                mc = a["macosCore"]
                for label, key in [
                    ("macOS Core `PolyglotDetector.quickDetect`", "polyglotQuickDetect"),
                    ("macOS Core `SevenZipEngine.listArchive`", "sevenZipEngineList"),
                    ("macOS Core `PreviewCacheManager` (cold)", "previewCold"),
                    ("macOS Core `PreviewCacheManager` (cache hit)", "previewCacheHit"),
                    ("macOS Core `PreviewCacheManager` (warm index)", "previewWarmIndex"),
                    ("macOS Core `FastZipExtractor.tryExtractAll`", "fastZipExtractAll"),
                    ("macOS Core `SmartExtractService` (listed, validated and published)", "smartExtract"),
                ]:
                    m = mc[key]
                    print(f"| {scale} | {label} | {m['medianMs']:.2f} | {m['minMs']:.2f} | {m['maxMs']:.2f} |")


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Opt-in reproducible 10k / 100k large directory and archive benchmark harness for ParcelZip."
    )
    parser.add_argument(
        "--scales",
        default="10000",
        help="Comma-separated entry counts to benchmark (e.g. '10000' or '10000,100000'). Default: 10000.",
    )
    parser.add_argument(
        "--workloads",
        default="archive,directory",
        help="Comma-separated workloads: 'archive', 'directory', or 'archive,directory'. Default: archive,directory.",
    )
    parser.add_argument(
        "--runs",
        type=int,
        default=1,
        help="Number of timed repetitions per metric (default: 1).",
    )
    parser.add_argument(
        "--payload-bytes",
        type=int,
        default=128,
        help="Per-file synthetic payload size in bytes (default: 128).",
    )
    parser.add_argument(
        "--7z",
        dest="seven_zip",
        default=None,
        help="Path to 7zz / 7z.exe binary (auto-discovered if omitted).",
    )
    parser.add_argument(
        "--macos-core-bin",
        type=Path,
        default=None,
        help="Optional path to compiled verify_parcelzip binary to include native macOS Swift core timings.",
    )
    parser.add_argument(
        "--work-dir",
        type=Path,
        default=None,
        help="Optional scratch directory (defaults to a temporary directory).",
    )
    parser.add_argument(
        "--keep-artifacts",
        action="store_true",
        help="Keep generated synthetic archives in the scratch directory after completion.",
    )
    parser.add_argument(
        "--json-out",
        type=Path,
        default=None,
        help="Optional path to write full JSON benchmark results.",
    )
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    scales = [int(s.strip()) for s in args.scales.split(",") if s.strip()]
    if not scales or any(s <= 0 for s in scales):
        raise ValueError("--scales must contain positive integers (e.g. 10000 or 10000,100000)")

    workloads = [w.strip().lower() for w in args.workloads.split(",") if w.strip()]
    valid_workloads = {"archive", "directory"}
    if not workloads or any(w not in valid_workloads for w in workloads):
        raise ValueError("--workloads must be a subset of: archive, directory")

    if args.runs < 1:
        raise ValueError("--runs must be >= 1")

    seven_zip = find_7z_binary(args.seven_zip)
    macos_core_bin = args.macos_core_bin.resolve() if args.macos_core_bin else None
    if macos_core_bin is not None and not macos_core_bin.is_file():
        raise FileNotFoundError(f"--macos-core-bin not found: {macos_core_bin}")

    scratch_parent = args.work_dir.resolve() if args.work_dir else None
    if scratch_parent is not None:
        scratch_parent.mkdir(parents=True, exist_ok=True)
    scratch_root = Path(tempfile.mkdtemp(prefix="parcelzip-perf-", dir=scratch_parent))

    try:
        results = []
        for scale in scales:
            print(f"Running ParcelZip perf benchmark for scale={scale:,} ({', '.join(workloads)}, runs={args.runs})...", flush=True)
            results.append(
                benchmark_scale(
                    scale,
                    workloads=workloads,
                    runs=args.runs,
                    payload_bytes=args.payload_bytes,
                    seven_zip=seven_zip,
                    macos_core_bin=macos_core_bin,
                    scratch_root=scratch_root,
                )
            )

        report: Dict[str, Any] = {
            "schemaVersion": 1,
            "runs": args.runs,
            "environment": {
                "timestampUtc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                "platform": platform.platform(),
                "system": platform.system(),
                "machine": platform.machine(),
                "cpuCount": os.cpu_count(),
                "pythonVersion": platform.python_version(),
                "sevenZipPath": str(seven_zip),
                "sevenZipVersion": get_7z_version(seven_zip),
            },
            "results": results,
        }

        print_markdown_report(report)
        if args.json_out:
            args.json_out.parent.mkdir(parents=True, exist_ok=True)
            args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
            print(f"\nSaved JSON report to {args.json_out.resolve()}")
        return 0
    finally:
        if not args.keep_artifacts:
            shutil.rmtree(scratch_root, ignore_errors=True)
        else:
            print(f"Benchmark artifacts kept at {scratch_root}")


if __name__ == "__main__":
    sys.exit(main())
