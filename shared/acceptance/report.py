"""Merge evidence from both desktop runs and the archive probes into the full acceptance checklist."""
from __future__ import annotations

import argparse
from collections import Counter
import csv
import json
from pathlib import Path
import sys

from roundtrip import CASES, ROOT

LABELS = {"PASS": "通过", "FAIL": "失败", "PARTIAL": "部分验证", "BLOCKED": "环境受限", "PENDING": "未执行"}
PLATFORMS = {"mac": "macOS", "win": "Windows"}


def records(path: Path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        yield from csv.DictReader(stream, delimiter="\t", quoting=csv.QUOTE_NONE)


def read_ui(path: Path, valid: set[str]) -> dict:
    results = {}
    if not path.is_file():
        return results
    for row in records(path):
        key, status = (row.get("id") or ""), (row.get("status") or "")
        actual = (row.get("actual") or "").strip()
        raw_evidence = row.get("evidence") or ""
        if key not in valid or key in results or status not in LABELS or not actual:
            raise ValueError(f"Invalid result in {path}: {row}")
        evidence = [s.strip() for s in raw_evidence.split(";") if s.strip() and s.strip() != "-"]
        if status in ("PASS", "FAIL") and not evidence:
            raise ValueError(f"{key} requires evidence in {path}")
        for item in evidence:
            file = (path.parent / item).resolve()
            if not file.is_relative_to(path.parent.resolve()) or not file.is_file() or not file.stat().st_size:
                raise ValueError(f"Missing evidence for {key}: {file}")
        results[key] = (status, row["actual"], ";".join(f"{path.parent.name}/{x}" for x in evidence))
    return results


def engine_results(engine: Path, platform: str) -> dict:
    results = {}
    for prefix, name in [("K", "local"), ("X", "cross")]:
        log = engine / f"{platform}-{name}.log"
        if not log.exists():
            continue
        for line in log.read_text(encoding="utf-8").splitlines():
            if not line.startswith(("PASS ", "FAIL ")):
                continue
            parts = line.split(maxsplit=5)
            if len(parts) < 5:
                raise ValueError(f"Malformed engine result in {log}: {line}")
            status, number, fmt, level, feature = parts[:5]
            detail = parts[5] if len(parts) > 5 else ""
            key = prefix + number
            if key in results or not 1 <= int(number) <= len(CASES) or CASES[int(number)-1] != (fmt, int(level), feature):
                raise ValueError(f"Unexpected case in {log}: {line}")
            actual = "目录、大小写、空项及文件哈希相符，归档未变" if status == "PASS" else detail
            results[key] = status, actual, "engine/" + log.name

    catalogs = engine / "catalog.log"
    if catalogs.exists():
        for line in catalogs.read_text(encoding="utf-8").splitlines():
            if line.startswith((f"PASS {platform} ", f"FAIL {platform} ")):
            parts = line.split(maxsplit=5)
            if len(parts) >= 5:
                status, _, lang, count, _ = parts[:5]
                detail = parts[5] if len(parts) > 5 else ""
                actual = f"{count} 个键的译文、非空值与格式参数符合该平台目录" if status == "PASS" else detail
                results["L-" + lang] = status, actual, "engine/catalog.log"

    perf = engine / f"{platform}-perf.json"
    if perf.exists():
        for group in json.loads(perf.read_text(encoding="utf-8-sig"))["results"]:
            count = group["scale"]
            if count not in (10000, 100000):
                print(f"Warning: unexpected perf scale {count} in {perf}", file=sys.stderr)
            for kind, workload in group["workloads"].items():
                metrics = (["sevenZipListSlt", "sevenZipSingleEntryStream", "sevenZipExtractAll"]
                           if kind == "archive" else ["sevenZipPackStoreZip"])
                times = [workload[m]["medianMs"] for m in metrics]
                actual = "7-Zip 各阶段中位耗时 " + " / ".join(f"{t:.2f}" for t in times) + " ms"
                if "macosCore" in workload:
                    actual += f"，应用智能解压 {workload['macosCore']['smartExtract']['medianMs']:.2f} ms"
                results[f"B-{count}-{kind[0]}"] = "PASS", actual, "engine/" + perf.name
    return results


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    root = parser.parse_args().directory.resolve()
    cases = list(records(ROOT / "docs/acceptance.tsv"))
    keys = {case["id"] for case in cases}
    if len(keys) != len(cases) or any(len(row) != 4 or not all(row.values()) for row in cases):
        raise ValueError("Duplicate case or missing field")
    rows = []
    totals = Counter()
    for platform, name in PLATFORMS.items():
        results = engine_results(root / "engine", platform)
        for file in ("results.tsv", "retest.tsv"):
            results.update(read_ui(root / platform / file, keys - results.keys() if file == "results.tsv" else keys))
        for case in cases:
            key = case["id"]
            status, actual, proof = results.get(key, ("PENDING", "未收到执行记录", ""))
            rows.append([name, *case.values(), LABELS[status], actual, proof])
            totals[status] += 1
    with (root / "acceptance-results.tsv").open("w", encoding="utf-8-sig", newline="") as output:
        writer = csv.writer(output, delimiter="\t", lineterminator="\n")
        writer.writerow(["平台", *cases[0].keys(), "状态", "实际结果", "证据（相对报告目录）"])
        writer.writerows(rows)
    print(f"{len(rows)} cases: {dict(totals)}")
    return int(totals["PASS"] != len(rows))


if __name__ == "__main__":
    sys.exit(main())
