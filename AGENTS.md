# ParcelZip Project Conventions

This document defines mandatory project norms for contributors and AI agents working in this repository.

## 1. Release Guide & Version Checklist

Before cutting a release or editing GitHub Release notes, read [`docs/RELEASE.md`](docs/RELEASE.md). It defines:

- The mandatory bilingual GitHub Release notes structure and exact template.
- All 9 version locations to update before tagging `vX.Y.Z`.
- The macOS/Windows build, verification, upload, and website redeployment flow.
- Bundled 7-Zip engine packaging and extraction invariants.

## 2. Cross-Toolchain & CI Compatibility Notes

- CI builds and tests use job-local outputs. When a workflow needs a temporary Actions artifact, upload each output once and set `retention-days: 1` on its `actions/upload-artifact` step. Publish official installers, portable packages, and checksums through GitHub Releases.
- GitHub Actions runs macOS CI on **`macos-15` (Xcode 16.4 / Swift 6.1 / macOS 15.5 SDK)**, which is older than newer local Xcode installs. Keep Swift 6 concurrency compatible with macOS 15.5 SDK (e.g., do not assume `NSImage` is `Sendable` without boxing, and keep `@preconcurrency import AppKit` where needed for SDK delegate signatures).
- When adding `.c`/`.h` sources under `macos/`, wire them into `macos/scripts/generate-xcodeproj.py`, `macos/scripts/run-tests.sh`, `macos/scripts/run-perf-benchmark.sh`, and `shared/acceptance/roundtrip.py`, and regenerate `macos/ParcelZip.xcodeproj`.
- Keep Windows Release builds at **0 warnings, 0 errors** (`dotnet build windows/ParcelZip.sln -c Release -p:Platform=x64`).
- Every user-visible string must exist in all 8 languages. After adding `L10n.s/f` (Swift), `L10n.S/F` (C#) or `t('…')` (WebUI) keys, run `python3 shared/tools/generate-lproj.py` and `python3 windows/scripts/generate-win-assets.py --l10n-only` and commit the regenerated catalogs; CI fails on missing translations or stale catalogs.
- When modifying `SevenZipEngine`, extraction metadata propagation, or bundled engine packaging (`fetch-7zz.sh` / `fetch-7z-win.ps1`), follow the invariants in [`docs/RELEASE.md`](docs/RELEASE.md#3-engine--packaging-invariants).
- Do not append `Co-Authored-By` or AI attribution trailers to git commit messages or pull request descriptions.
