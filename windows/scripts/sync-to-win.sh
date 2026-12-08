#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REMOTE_HOST="${WIN_SSH_HOST:-win-home}"
REMOTE_DIR="${WIN_REMOTE_DIR:-D:/ParcelZipBuild}"

# Pack windows/ excluding build artifacts and macOS AppleDouble (._*) metadata
COPYFILE_DISABLE=1 tar -C "$ROOT" \
    --no-mac-metadata \
    --exclude='.DS_Store' \
    --exclude='._*' \
    --exclude='windows/*/bin' \
    --exclude='windows/*/Bin' \
    --exclude='windows/*/obj' \
    --exclude='windows/x64' \
    --exclude='windows/.vs' \
    --exclude='windows/dist' \
    --exclude='*.user' \
    -czf - windows shared | ssh -o BatchMode=yes "$REMOTE_HOST" "New-Item -ItemType Directory -Force -Path '$REMOTE_DIR' | Out-Null; Get-ChildItem -Path '$REMOTE_DIR/windows','$REMOTE_DIR/shared' -Recurse -Force -Filter '._*' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue; tar -xzf - -C '$REMOTE_DIR'"

echo "Synced windows/ and shared/ to $REMOTE_HOST:$REMOTE_DIR"
