#!/usr/bin/env python3
"""Deterministic, portable synthetic test corpus generator for ParcelZip.

Generates harmless cross-platform archive fixtures consumed by both macOS
(`macos/Tests/verify_parcelzip.swift`) and Windows
(`windows/ParcelZip.Tests/SharedFixtureCorpusTests.cs`):

Core fixtures (always generated, pure Python stdlib):
  - harmless-sample.zip        : benign multi-file archive with UTF-8/CJK names,
                                 valid tiny JPEG/PNG, empty directory, and macOS junk
  - zip64-explicit.zip         : explicit ZIP64 archive (Store + Deflate + empty + UTF-8 + JPEG)
  - disguised-video-zip64.mp4  : harmless fake MP4 prefix + explicit ZIP64 + trailing bytes

Optional fixture groups (enabled by default; toggleable via CLI flags):
  - conflict-sample.zip        : single-root archive for KeepBoth / Skip / Overwrite checks
  - cancel-sample.zip          : multi-entry archive sized for deterministic cancel tests
  - encrypted-zipcrypto.zip    : pure-Python ZipCrypto encrypted archive
  - disguised-encrypted-zip64.mp4 : fake MP4 prefix + ZipCrypto-encrypted explicit ZIP64
  - encrypted-aes256.zip       : WinZip AES-256 ZIP (when --7z binary is available)
  - encrypted-header.7z        : 7z archive with -mhe=on (when --7z binary is available)

Writes `manifest.json` in the output directory with exact paths, sizes,
SHA-256 digests, polyglot offsets, and passwords so tests never rely on
hardcoded private local files.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Tuple

CORPUS_SCHEMA_VERSION = 1
DEFAULT_PASSWORD = "ParcelZip-Corpus-2026!"

# Fixed DOS timestamp: 2026-01-15 12:30:00
DOS_TIME = (12 << 11) | (30 << 5) | 0
DOS_DATE = ((2026 - 1980) << 9) | (1 << 5) | 15

# Minimal valid 1x1 baseline JPEG (JFIF, grayscale, decodable by ImageIO & WIC)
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


def make_tiny_png(width: int = 2, height: int = 2) -> bytes:
    """Create a valid minimal RGBA PNG image using stdlib zlib."""

    def chunk(chunk_type: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(chunk_type + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + chunk_type + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    rows = []
    for y in range(height):
        row = bytearray([0])  # filter type 0
        for x in range(width):
            row.extend([(x * 80 + 40) & 0xFF, (y * 80 + 80) & 0xFF, 200, 255])
        rows.append(bytes(row))
    idat = zlib.compress(b"".join(rows), level=9)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def make_crc32_table() -> List[int]:
    table: List[int] = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = ((c >> 1) ^ 0xEDB88320) if (c & 1) else (c >> 1)
        table.append(c & 0xFFFFFFFF)
    return table


CRC32_TABLE = make_crc32_table()


def zipcrypto_encrypt(data: bytes, password: bytes, crc: int, salt_seed: int = 0x5A) -> bytes:
    """Encrypt payload with deterministic PKWARE traditional ZipCrypto."""
    k0, k1, k2 = 0x12345678, 0x23456789, 0x34567890

    def crc32_step(old_crc: int, byte_val: int) -> int:
        return ((old_crc >> 8) ^ CRC32_TABLE[(old_crc ^ byte_val) & 0xFF]) & 0xFFFFFFFF

    def update_keys(byte_val: int) -> None:
        nonlocal k0, k1, k2
        k0 = crc32_step(k0, byte_val)
        k1 = ((k1 + (k0 & 0xFF)) * 134775813 + 1) & 0xFFFFFFFF
        k2 = crc32_step(k2, (k1 >> 24) & 0xFF)

    def decrypt_byte() -> int:
        temp = (k2 | 2) & 0xFFFF
        return ((temp * (temp ^ 1)) >> 8) & 0xFF

    for b in password:
        update_keys(b)

    # 11 deterministic header bytes + high byte of CRC32 as check byte
    header = bytes([((salt_seed + i * 29) & 0xFF) for i in range(11)] + [(crc >> 24) & 0xFF])
    out = bytearray(12 + len(data))
    for i, b in enumerate(header):
        t = decrypt_byte()
        update_keys(b)
        out[i] = b ^ t
    for i, b in enumerate(data):
        t = decrypt_byte()
        update_keys(b)
        out[12 + i] = b ^ t
    return bytes(out)


def raw_deflate(data: bytes, level: int = 6) -> bytes:
    comp = zlib.compressobj(level=level, method=zlib.DEFLATED, wbits=-15)
    return comp.compress(data) + comp.flush()


@dataclass
class ZipEntrySpec:
    name: str
    data: bytes = b""
    is_dir: bool = False
    compress: bool = True
    encrypt: bool = False


def build_zip_bytes(
    entries: List[ZipEntrySpec],
    *,
    force_zip64: bool = False,
    password: Optional[str] = None,
) -> bytes:
    """Build a deterministic ZIP or explicit ZIP64 archive in pure Python."""
    if any(e.encrypt for e in entries) and not password:
        raise ValueError("password is required when any entry is encrypted")
    pw_bytes = password.encode("utf-8") if password else b""

    local_parts: List[bytes] = []
    central_parts: List[bytes] = []
    offset = 0

    for idx, entry in enumerate(entries):
        name_bytes = entry.name.encode("utf-8")
        is_dir = entry.is_dir or entry.name.endswith("/")
        raw_data = b"" if is_dir else entry.data
        crc = zlib.crc32(raw_data) & 0xFFFFFFFF

        if is_dir or not entry.compress or len(raw_data) == 0:
            method = 0
            compressed = raw_data
        else:
            method = 8
            compressed = raw_deflate(raw_data)

        flags = 0x0800  # UTF-8 filename encoding
        if entry.encrypt and not is_dir:
            flags |= 0x0001
            compressed = zipcrypto_encrypt(compressed, pw_bytes, crc, salt_seed=0x30 + idx)

        uncomp_size = len(raw_data)
        comp_size = len(compressed)

        use_zip64_entry = (
            force_zip64
            or uncomp_size >= 0xFFFFFFFF
            or comp_size >= 0xFFFFFFFF
            or offset >= 0xFFFFFFFF
        )
        version_needed = 45 if use_zip64_entry else 20

        if use_zip64_entry:
            local_comp_field = 0xFFFFFFFF
            local_uncomp_field = 0xFFFFFFFF
            local_extra = struct.pack("<HHQQ", 0x0001, 16, uncomp_size, comp_size)
        else:
            local_comp_field = comp_size
            local_uncomp_field = uncomp_size
            local_extra = b""

        local_header = struct.pack(
            "<IHHHHHIIIHH",
            0x04034B50,
            version_needed,
            flags,
            method,
            DOS_TIME,
            DOS_DATE,
            crc,
            local_comp_field,
            local_uncomp_field,
            len(name_bytes),
            len(local_extra),
        )
        local_record = local_header + name_bytes + local_extra + compressed
        local_parts.append(local_record)

        if use_zip64_entry:
            cd_comp_field = 0xFFFFFFFF
            cd_uncomp_field = 0xFFFFFFFF
            cd_offset_field = 0xFFFFFFFF
            cd_extra = struct.pack("<HHQQQ", 0x0001, 24, uncomp_size, comp_size, offset)
        else:
            cd_comp_field = comp_size
            cd_uncomp_field = uncomp_size
            cd_offset_field = offset
            cd_extra = b""

        ext_attrs = ((0o040755 << 16) | 0x10) if is_dir else (0o100644 << 16)
        central_header = struct.pack(
            "<IHHHHHHIIIHHHHHII",
            0x02014B50,
            (3 << 8) | version_needed,  # Unix + version
            version_needed,
            flags,
            method,
            DOS_TIME,
            DOS_DATE,
            crc,
            cd_comp_field,
            cd_uncomp_field,
            len(name_bytes),
            len(cd_extra),
            0,  # comment length
            0,  # disk start
            0,  # internal attrs
            ext_attrs,
            cd_offset_field,
        )
        central_parts.append(central_header + name_bytes + cd_extra)
        offset += len(local_record)

    cd_offset = offset
    cd_blob = b"".join(central_parts)
    cd_size = len(cd_blob)
    entry_count = len(entries)

    use_zip64_eocd = (
        force_zip64
        or entry_count >= 0xFFFF
        or cd_size >= 0xFFFFFFFF
        or cd_offset >= 0xFFFFFFFF
    )

    tail_parts: List[bytes] = []
    if use_zip64_eocd:
        zip64_eocd_offset = cd_offset + cd_size
        zip64_eocd = struct.pack(
            "<IQHHIIQQQQ",
            0x06064B50,
            44,  # size of remaining record
            45,  # version made by
            45,  # version needed
            0,   # disk number
            0,   # cd start disk
            entry_count,
            entry_count,
            cd_size,
            cd_offset,
        )
        zip64_locator = struct.pack(
            "<IIQI",
            0x07064B50,
            0,
            zip64_eocd_offset,
            1,
        )
        eocd = struct.pack(
            "<IHHHHIIH",
            0x06054B50,
            0,
            0,
            0xFFFF,
            0xFFFF,
            0xFFFFFFFF,
            0xFFFFFFFF,
            0,
        )
        tail_parts.extend([zip64_eocd, zip64_locator, eocd])
    else:
        eocd = struct.pack(
            "<IHHHHIIH",
            0x06054B50,
            0,
            0,
            entry_count,
            entry_count,
            cd_size,
            cd_offset,
            0,
        )
        tail_parts.append(eocd)

    return b"".join(local_parts) + cd_blob + b"".join(tail_parts)


def make_fake_mp4_prefix(size: int = 8192) -> bytes:
    """Create a deterministic harmless MP4-like header prefix (never contains ZIP signatures)."""
    ftyp = struct.pack(">I", 24) + b"ftypisom" + struct.pack(">I", 0x200) + b"isomiso2"
    pad_len = max(0, size - len(ftyp))
    # Repeating non-PK pattern so no accidental signature collisions occur
    pattern = bytes((0x11 + (i % 211)) for i in range(pad_len))
    return ftyp + pattern


def make_deterministic_bytes(size: int, seed: int) -> bytes:
    out = bytearray(size)
    state = seed & 0xFFFFFFFF
    for i in range(size):
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        out[i] = (state >> 16) & 0xFF
    return bytes(out)


def find_7z_binary(explicit: Optional[str]) -> Optional[Path]:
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
    return None


def record_expected_files(entries: List[ZipEntrySpec], excluded: Tuple[str, ...] = ()) -> Dict[str, Dict[str, object]]:
    result: Dict[str, Dict[str, object]] = {}
    for entry in entries:
        if entry.is_dir or entry.name.endswith("/"):
            continue
        if entry.name in excluded:
            continue
        result[entry.name] = {
            "size": len(entry.data),
            "sha256": sha256_hex(entry.data),
        }
    return result


def generate_corpus(
    out_dir: Path,
    *,
    include_password: bool = True,
    include_cancel: bool = True,
    include_conflict: bool = True,
    seven_zip_bin: Optional[Path] = None,
    password: str = DEFAULT_PASSWORD,
) -> Dict[str, object]:
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    tiny_png = make_tiny_png(2, 2)

    fixtures: Dict[str, object] = {}

    # 1. Harmless multi-file sample with UTF-8/CJK, valid JPEG/PNG, empty dir, and macOS junk
    harmless_entries = [
        ZipEntrySpec("docs/readme.txt", b"ParcelZip shared synthetic corpus harmless sample.\n", compress=True),
        ZipEntrySpec("docs/\u4e2d\u6587\u8bf4\u660e.txt", "ParcelZip \u8de8\u5e73\u53f0\u6d4b\u8bd5\u6837\u672c\u3002\n".encode("utf-8"), compress=True),
        ZipEntrySpec("media/sample.jpg", TINY_JPEG_BYTES, compress=False),
        ZipEntrySpec("media/sample.png", tiny_png, compress=False),
        ZipEntrySpec("empty-folder/", is_dir=True),
        ZipEntrySpec("__MACOSX/docs/._readme.txt", b"mac-resource-fork-junk", compress=False),
        ZipEntrySpec("docs/.DS_Store", b"\x00\x00\x00\x01Bud1", compress=False),
    ]
    harmless_bytes = build_zip_bytes(harmless_entries, force_zip64=False)
    harmless_path = out_dir / "harmless-sample.zip"
    harmless_path.write_bytes(harmless_bytes)
    fixtures["harmless_sample"] = {
        "file": harmless_path.name,
        "archiveType": "zip",
        "isZip64": False,
        "isDisguised": False,
        "payloadOffset": 0,
        "trailingGarbageBytes": 0,
        "size": len(harmless_bytes),
        "sha256": sha256_hex(harmless_bytes),
        "previewEntry": "media/sample.jpg",
        "emptyDirs": ["empty-folder"],
        "macJunkEntries": ["__MACOSX/docs/._readme.txt", "docs/.DS_Store"],
        "expectedFiles": record_expected_files(
            harmless_entries, excluded=("__MACOSX/docs/._readme.txt", "docs/.DS_Store")
        ),
    }

    # 2. Explicit ZIP64 synthetic fixture (Store + Deflate + empty + UTF-8 + JPEG)
    zip64_entries = [
        ZipEntrySpec("zip64/notes.txt", ("ZIP64 explicit fixture line.\n" * 64).encode("utf-8"), compress=True),
        ZipEntrySpec("zip64/\u56fe\u7247/cover.jpg", TINY_JPEG_BYTES, compress=False),
        ZipEntrySpec("zip64/empty.txt", b"", compress=False),
        ZipEntrySpec("zip64/data.bin", make_deterministic_bytes(16384, seed=6401), compress=True),
    ]
    zip64_bytes = build_zip_bytes(zip64_entries, force_zip64=True)
    zip64_path = out_dir / "zip64-explicit.zip"
    zip64_path.write_bytes(zip64_bytes)
    fixtures["zip64_explicit"] = {
        "file": zip64_path.name,
        "archiveType": "zip",
        "isZip64": True,
        "isDisguised": False,
        "payloadOffset": 0,
        "trailingGarbageBytes": 0,
        "size": len(zip64_bytes),
        "sha256": sha256_hex(zip64_bytes),
        "previewEntry": "zip64/\u56fe\u7247/cover.jpg",
        "expectedFiles": record_expected_files(zip64_entries),
    }

    # 3. Disguised harmless video-seed polyglot (fake MP4 + explicit ZIP64 + trailing bytes)
    mp4_prefix = make_fake_mp4_prefix(8192)
    trailing_garbage = b"PARCELZIP-TRAIL-PAD-9876543210"
    disguised_bytes = mp4_prefix + zip64_bytes + trailing_garbage
    disguised_path = out_dir / "disguised-video-zip64.mp4"
    disguised_path.write_bytes(disguised_bytes)
    fixtures["disguised_video_zip64"] = {
        "file": disguised_path.name,
        "archiveType": "zip",
        "disguiseContainer": "MP4",
        "isZip64": True,
        "isDisguised": True,
        "payloadOffset": len(mp4_prefix),
        "trailingGarbageBytes": len(trailing_garbage),
        "size": len(disguised_bytes),
        "sha256": sha256_hex(disguised_bytes),
        "previewEntry": "zip64/\u56fe\u7247/cover.jpg",
        "expectedFiles": record_expected_files(zip64_entries),
    }

    # 4. Optional conflict fixture (single-root archive for KeepBoth / Skip / Overwrite)
    if include_conflict:
        conflict_entries = [
            ZipEntrySpec("ConflictRoot/item.txt", b"archive-conflict-payload-v1\n", compress=True),
            ZipEntrySpec("ConflictRoot/nested/info.txt", b"nested-conflict-info\n", compress=True),
        ]
        conflict_bytes = build_zip_bytes(conflict_entries, force_zip64=False)
        conflict_path = out_dir / "conflict-sample.zip"
        conflict_path.write_bytes(conflict_bytes)
        fixtures["conflict_sample"] = {
            "file": conflict_path.name,
            "archiveType": "zip",
            "singleRootFolder": "ConflictRoot",
            "size": len(conflict_bytes),
            "sha256": sha256_hex(conflict_bytes),
            "expectedFiles": record_expected_files(conflict_entries),
        }

    # 5. Optional cancel fixture (multi-entry archive sized to reliably emit progress & cancel)
    if include_cancel:
        cancel_entries = [
            ZipEntrySpec(
                f"cancel/chunk_{i:02d}.bin",
                make_deterministic_bytes(128 * 1024, seed=9000 + i),
                compress=False,
            )
            for i in range(16)
        ]
        cancel_bytes = build_zip_bytes(cancel_entries, force_zip64=False)
        cancel_path = out_dir / "cancel-sample.zip"
        cancel_path.write_bytes(cancel_bytes)
        fixtures["cancel_sample"] = {
            "file": cancel_path.name,
            "archiveType": "zip",
            "entryCount": len(cancel_entries),
            "totalUncompressedBytes": sum(len(e.data) for e in cancel_entries),
            "size": len(cancel_bytes),
            "sha256": sha256_hex(cancel_bytes),
        }

    # 6. Optional password fixtures (pure-Python ZipCrypto + disguised ZipCrypto ZIP64 + optional 7z/AES-256)
    if include_password:
        pw_entries = [
            ZipEntrySpec("secret/readme.txt", b"Encrypted corpus verification text.\n", compress=True, encrypt=True),
            ZipEntrySpec("secret/thumb.jpg", TINY_JPEG_BYTES, compress=False, encrypt=True),
            ZipEntrySpec("secret/blob.bin", make_deterministic_bytes(8192, seed=7777), compress=True, encrypt=True),
        ]
        zc_bytes = build_zip_bytes(pw_entries, force_zip64=False, password=password)
        zc_path = out_dir / "encrypted-zipcrypto.zip"
        zc_path.write_bytes(zc_bytes)

        password_fixtures: Dict[str, object] = {
            "zipcrypto": {
                "file": zc_path.name,
                "archiveType": "zip",
                "encryption": "ZipCrypto",
                "password": password,
                "isZip64": False,
                "isDisguised": False,
                "payloadOffset": 0,
                "previewEntry": "secret/thumb.jpg",
                "size": len(zc_bytes),
                "sha256": sha256_hex(zc_bytes),
                "expectedFiles": record_expected_files(pw_entries),
            }
        }

        # Disguised encrypted ZIP64 MP4 polyglot (pure Python, deterministic, portable)
        zc_zip64_bytes = build_zip_bytes(pw_entries, force_zip64=True, password=password)
        enc_mp4_prefix = make_fake_mp4_prefix(6144)
        enc_mp4_trail = b"ENC-TRAIL-01"
        enc_disguised_bytes = enc_mp4_prefix + zc_zip64_bytes + enc_mp4_trail
        enc_disguised_path = out_dir / "disguised-encrypted-zip64.mp4"
        enc_disguised_path.write_bytes(enc_disguised_bytes)
        password_fixtures["disguised_encrypted_zip64"] = {
            "file": enc_disguised_path.name,
            "archiveType": "zip",
            "disguiseContainer": "MP4",
            "encryption": "ZipCrypto",
            "password": password,
            "isZip64": True,
            "isDisguised": True,
            "payloadOffset": len(enc_mp4_prefix),
            "trailingGarbageBytes": len(enc_mp4_trail),
            "previewEntry": "secret/thumb.jpg",
            "size": len(enc_disguised_bytes),
            "sha256": sha256_hex(enc_disguised_bytes),
            "expectedFiles": record_expected_files(pw_entries),
        }

        if seven_zip_bin is not None:
            with tempfile.TemporaryDirectory(prefix="parcelzip-corpus-7z-") as tmp:
                tmp_path = Path(tmp)
                src_root = tmp_path / "secret"
                src_root.mkdir()
                for spec in pw_entries:
                    rel = Path(spec.name)
                    target = tmp_path / rel
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(spec.data)

                aes_path = out_dir / "encrypted-aes256.zip"
                if aes_path.exists():
                    aes_path.unlink()
                subprocess.run(
                    [
                        str(seven_zip_bin),
                        "a",
                        "-tzip",
                        "-mem=AES256",
                        f"-p{password}",
                        "-y",
                        str(aes_path),
                        "secret",
                    ],
                    cwd=str(tmp_path),
                    check=True,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE,
                )
                aes_bytes = aes_path.read_bytes()
                password_fixtures["aes256_zip"] = {
                    "file": aes_path.name,
                    "archiveType": "zip",
                    "encryption": "AES-256",
                    "password": password,
                    "isZip64": False,
                    "isDisguised": False,
                    "payloadOffset": 0,
                    "previewEntry": "secret/thumb.jpg",
                    "size": len(aes_bytes),
                    "sha256": sha256_hex(aes_bytes),
                    "expectedFiles": record_expected_files(pw_entries),
                }

                enc7z_path = out_dir / "encrypted-header.7z"
                if enc7z_path.exists():
                    enc7z_path.unlink()
                subprocess.run(
                    [
                        str(seven_zip_bin),
                        "a",
                        "-t7z",
                        "-mhe=on",
                        f"-p{password}",
                        "-y",
                        str(enc7z_path),
                        "secret",
                    ],
                    cwd=str(tmp_path),
                    check=True,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE,
                )
                enc7z_bytes = enc7z_path.read_bytes()
                password_fixtures["encrypted_header_7z"] = {
                    "file": enc7z_path.name,
                    "archiveType": "7z",
                    "encryption": "7z-AES-256-MHE",
                    "headerEncrypted": True,
                    "password": password,
                    "isZip64": False,
                    "isDisguised": False,
                    "payloadOffset": 0,
                    "previewEntry": "secret/thumb.jpg",
                    "size": len(enc7z_bytes),
                    "sha256": sha256_hex(enc7z_bytes),
                    "expectedFiles": record_expected_files(pw_entries),
                }

        fixtures["password_fixtures"] = password_fixtures

    manifest: Dict[str, object] = {
        "schemaVersion": CORPUS_SCHEMA_VERSION,
        "generator": "shared/tools/generate-test-corpus.py",
        "sevenZipUsed": str(seven_zip_bin) if seven_zip_bin else None,
        "fixtures": fixtures,
    }
    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return manifest


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate ParcelZip portable synthetic test corpus (ZIP64, harmless sample, optional password/cancel/conflict)."
    )
    parser.add_argument(
        "--out",
        required=True,
        type=Path,
        help="Output directory where fixtures and manifest.json will be written.",
    )
    parser.add_argument(
        "--7z",
        dest="seven_zip",
        default=None,
        help="Optional path to 7zz/7z binary to also generate AES-256 ZIP and header-encrypted 7z fixtures.",
    )
    parser.add_argument(
        "--no-auto-7z",
        action="store_true",
        help="Do not auto-discover bundled 7zz/7z; generate pure-Python fixtures only.",
    )
    parser.add_argument(
        "--password",
        default=DEFAULT_PASSWORD,
        help="Password used for optional encrypted synthetic fixtures.",
    )
    parser.add_argument(
        "--skip-optional",
        action="store_true",
        help="Generate only the core harmless + ZIP64 + disguised ZIP64 fixtures.",
    )
    parser.add_argument(
        "--no-password",
        action="store_true",
        help="Skip optional password-protected synthetic fixtures.",
    )
    parser.add_argument(
        "--no-cancel",
        action="store_true",
        help="Skip optional cancellation synthetic fixture.",
    )
    parser.add_argument(
        "--no-conflict",
        action="store_true",
        help="Skip optional conflict-policy synthetic fixture.",
    )
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    include_password = not args.skip_optional and not args.no_password
    include_cancel = not args.skip_optional and not args.no_cancel
    include_conflict = not args.skip_optional and not args.no_conflict

    seven_zip_bin: Optional[Path] = None
    if include_password and not args.no_auto_7z:
        seven_zip_bin = find_7z_binary(args.seven_zip)
    elif include_password and args.seven_zip:
        seven_zip_bin = find_7z_binary(args.seven_zip)

    manifest = generate_corpus(
        args.out,
        include_password=include_password,
        include_cancel=include_cancel,
        include_conflict=include_conflict,
        seven_zip_bin=seven_zip_bin,
        password=args.password,
    )
    print(f"Generated ParcelZip test corpus in {args.out.resolve()} (fixtures: {', '.join(manifest['fixtures'].keys())})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
