# ParcelZip Testing, Synthetic Corpus & Performance Benchmarks

This document explains how to run ParcelZip's automated verification suites, generate the portable cross-platform synthetic fixture corpus, and reproduce opt-in **10,000-entry (10k)** and **100,000-entry (100k)** large directory and archive benchmarks on your own hardware.

---

## Qualifying Performance Claims

Any timing figures mentioned in `README.md` and `README.zh-CN.md` (such as sub-millisecond tail-byte EOCD detection or low-latency single-entry streaming preview extraction) are **illustrative observations on local SSD storage with indexed ZIP / ZIP64 archives**, not universal guarantees. Actual latency and throughput depend heavily on:

- **Archive format & structure**: Standard `ZIP` / `ZIP64` archives support random-access central directory indexing, whereas solid `.7z` or `.rar` archives may require sequential decompression of preceding blocks before reaching a single entry.
- **Entry count & metadata size**: Listing and indexing scale with entry count (10k vs 100k entries). Repeated previews on the same unchanged ZIP benefit from ParcelZip's in-memory ZIP central-directory index cache (cold vs warm-index lookups).
- **Compression & encryption**: Store (`-mx=0`), Deflate, ZipCrypto, WinZip AES-256, and LZMA2 have materially different CPU costs.
- **Storage & OS factors**: Local NVMe SSD vs HDD/USB/network shares, OS page cache warmth, and background scanners (macOS Spotlight, Windows Defender real-time scanning).

Because results vary across machines, **this repository intentionally does not publish hard-coded cross-machine benchmark tables**. Run the opt-in harness below on your target hardware and record the environment header emitted by the script.

---

## 1. Automated Verification Suites (macOS & Windows)

Both native test runners verify bundled 7-Zip binaries, generate the portable synthetic corpus into a temporary directory, and execute the full platform suite:

### macOS (Apple Silicon)

```bash
./macos/scripts/run-tests.sh
```

Compiles and runs `macos/Tests/verify_parcelzip.swift` against `macos/Shared/*.swift` and `macos/ParcelZip/Core/*.swift`, covering archive creation/editing, Smart Extract, nested recursive unpack, disguised polyglot detection & Mode 1/Mode 2 repair, `FastZipExtractor`, and the shared synthetic corpus.

### Windows (x64)

```powershell
pwsh -File windows/scripts/run-tests.ps1 -Configuration Release
```

Verifies bundled `7z.exe` / `7z.dll`, generates the shared corpus, and runs `dotnet test windows/ParcelZip.Tests/ParcelZip.Tests.csproj -c Release` covering the core engine, `FastZipExtractor`, repair/provenance, file associations, onboarding, and shared fixture corpus suites.

---

## 2. Portable Shared Synthetic Fixture Corpus

`shared/tools/generate-test-corpus.py` generates a deterministic, harmless cross-platform corpus plus a `manifest.json` contract consumed identically by macOS and Windows tests:

```bash
python3 shared/tools/generate-test-corpus.py --out /tmp/parcelzip-corpus
```

### Generated Fixtures

| Fixture | Group | Purpose |
| --- | --- | --- |
| `harmless-sample.zip` | Core | Benign multi-file ZIP with UTF-8/CJK filenames, valid tiny JPEG & PNG, empty directory, and `__MACOSX`/`.DS_Store` junk entries |
| `zip64-explicit.zip` | Core | Explicit ZIP64 headers/EOCD (`64-bit = +`) with Store + Deflate + empty + UTF-8 + JPEG entries |
| `disguised-video-zip64.mp4` | Core | Harmless synthetic MP4 prefix + explicit ZIP64 + trailing bytes for zero-rename detection, preview, extraction, and Mode 1 repair |
| `conflict-sample.zip` | Optional (`--no-conflict` to skip) | Single-root archive for `KeepBoth`, `Skip`, and `Overwrite` conflict policy tests |
| `cancel-sample.zip` | Optional (`--no-cancel` to skip) | Multi-entry archive sized for deterministic mid-extraction cancellation and cleanup checks |
| `encrypted-zipcrypto.zip` | Optional (`--no-password` to skip) | Pure-Python ZipCrypto archive for missing/wrong/valid password verification |
| `disguised-encrypted-zip64.mp4` | Optional (`--no-password` to skip) | Synthetic MP4 prefix + encrypted explicit ZIP64 + trailing bytes |
| `encrypted-aes256.zip` & `encrypted-header.7z` | Optional (when `--7z` or bundled 7-Zip is present) | WinZip AES-256 ZIP and `-mhe=on` header-encrypted 7z fixtures |

To reuse a pre-generated corpus across runs, point `PARCELZIP_CORPUS_DIR` at the output directory:

```bash
PARCELZIP_CORPUS_DIR=/tmp/parcelzip-corpus ./macos/scripts/run-tests.sh
```

### Optional Local Real-Sample Smoke Test (macOS)

If you want to validate a private local disguised archive without committing or hardcoding anything in the repository, pass it via environment variables:

```bash
PARCELZIP_TEST_DISGUISED_SAMPLE="/path/to/your-sample.mp4" \
PARCELZIP_TEST_DISGUISED_PASSWORD="optional-password" \
./macos/scripts/run-tests.sh
```

The test reads file size, modification timestamp, detected payload offset, and ZIP64 properties dynamically at runtime and asserts the original file remains completely untouched.

---

## 3. Opt-In 10k / 100k Large Directory & Archive Performance Harness

The benchmark harness is **opt-in** (never executed by default unit tests or CI) and uses deterministic synthetic data (`128`-byte files by default, configurable via `--payload-bytes`) across nested folders so 100,000 entries fit comfortably in temporary storage without requiring gigabytes of free space. At `>= 65,535` entries (including the `100000` scale), the generated ZIP automatically uses **ZIP64**.

### Native listing time and peak memory on both platforms

Run the bundled 7-Zip fetch script for the host first. The listing probe builds
the Swift core with `-O` or the .NET core in Release and generates the same
Store-mode ZIP / ZIP64 workload as the full benchmark.

```bash
# macOS
python3 shared/tools/benchmark-listing.py --runs 3 --json-out build/listing-macos.json

# Windows
python shared/tools/benchmark-listing.py --runs 3 --json-out build/listing-windows.json
```

Each sample starts a fresh process, checks the entry count and records the time
spent in the public listing API. The JSON contains individual samples and medians.
Peak MiB covers the probe process through listing (macOS peak RSS or Windows peak
working set). It excludes child processes and the application UI. Filesystem
caches may be warm. Compare revisions on the same machine with the same scales.
Use `--scales 10000,100000,500000` for a larger stress run.

The shared corpus tests also compare native ZIP and ZIP64 entries to explicit
7-Zip listings, including path, size, modification time, encryption flag, CRC,
method and attributes. Unsupported layouts continue to use 7-Zip.

### Nested encryption and large-file extraction

Run `python3 shared/tools/stress-extraction.py` (Windows uses `python`) to create
three nested ZIP archives with the same fixture password, verify AES on each
layer and check the recursive extraction result. Add `--large` to also generate
a 10 GiB + 8 MiB stored ZIP64 payload. This needs 22 GiB of free temporary space.
The timer includes probe startup, listing and recursive extraction. It excludes
archive generation and the final streaming SHA-256 comparison. Peak memory covers
the probe process only. The stored payload measures I/O, not codec throughput.

### Windows listing integration

The optional Node.js test exercises the bundled HTML and JavaScript with a
simulated host and a 100,000-entry index. It checks the virtual row count,
selection metadata, the partial last page and a late reply after switching
archives. Run from the repository root with Node.js 20 or newer.

```bash
npm install --prefix build/listing-test --ignore-scripts --no-save jsdom@26
NODE_PATH="$PWD/build/listing-test/node_modules" node --test windows/scripts/test-listing.cjs
```

In PowerShell set `$env:NODE_PATH = "$PWD/build/listing-test/node_modules"`
before running `node --test windows/scripts/test-listing.cjs`. The test uses
fixed viewport dimensions. Measure painting and scrolling in a desktop WebView2
session separately.

### macOS (7-Zip Baseline + Native Swift Core Probe)

Compiles the macOS core probe in Release (`-O`) and measures the bundled `7zz` engine alongside archive detection, listing, preview, and extraction through ParcelZip.

```bash
# Quick 10k check (both large archive & large directory workloads)
./macos/scripts/run-perf-benchmark.sh --scales 10000 --runs 3

# Full 10k and 100k run with JSON output
./macos/scripts/run-perf-benchmark.sh --scales 10000,100000 --runs 3 --json-out build/perf-macos.json

# Archive workload only (skips creating 100k loose files on APFS)
./macos/scripts/run-perf-benchmark.sh --scales 10000,100000 --workloads archive --runs 3
```

### Windows / Cross-Platform (7-Zip Engine Baseline)

```powershell
# Quick 10k check
python shared/tools/run-perf-benchmark.py --scales 10000 --runs 3

# Full 10k and 100k run with JSON output
python shared/tools/run-perf-benchmark.py --scales 10000,100000 --runs 3 --json-out build/perf-windows.json

# Directory packing workload only
python shared/tools/run-perf-benchmark.py --scales 10000,100000 --workloads directory --runs 1
```

### What the Harness Measures

- **Setup timings** (`setupBuildZipMs`, `setupCreateDirectoryMs`) are recorded separately from timed benchmark loops.
- **Large directory workload (`directory`)**:
  - Packing a nested `N`-file directory tree into a Store-mode ZIP (`7z a -tzip -mx=0`).
- **Large archive workload (`archive`)**:
  - `7z l -slt` listing of `N` entries.
  - `7z e -so` single-entry streaming extraction of a middle JPEG entry.
  - `7z x` full extraction of all `N` entries.
  - The macOS probe measures the first preview, an on-disk preview cache hit, and a new entry using a warm ZIP index. It also measures raw FastZip extraction and Smart Extract through staging, validation, and publication with the archive already listed.

### Reporting Template

When sharing measurements in PRs or release notes, include the environment block printed by the harness alongside the Markdown table:

```markdown
- Hardware / OS: <e.g. Apple M3 Pro, macOS 15.x / Windows 11 x64, NVMe SSD>
- Commit / Build: <git SHA>, Release (-O)
- Command: `<exact command used>`
- Measured Table: <paste output of run-perf-benchmark.py>
```
