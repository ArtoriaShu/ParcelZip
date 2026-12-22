#pragma once
// Sub-millisecond polyglot & archive detector for Windows Explorer Shell Extension.
// Pure Win32 C++20, zero external dependencies, safe to run inside explorer.exe.

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <cstdint>
#include <cstring>
#include <string>
#include <string_view>
#include <vector>
#include <algorithm>

namespace parcelzip::shell {

inline uint16_t ReadU16LE(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

inline uint32_t ReadU32LE(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

inline uint64_t ReadU64LE(const uint8_t* p) {
    return static_cast<uint64_t>(ReadU32LE(p)) |
           (static_cast<uint64_t>(ReadU32LE(p + 4)) << 32);
}

inline std::wstring ToLowerW(std::wstring_view s) {
    std::wstring out(s);
    for (auto& ch : out) {
        if (ch >= L'A' && ch <= L'Z') ch = static_cast<wchar_t>(ch - L'A' + L'a');
    }
    return out;
}

inline std::wstring GetExtensionLower(std::wstring_view path) {
    auto slash = path.find_last_of(L"\\/");
    auto dot = path.find_last_of(L'.');
    if (dot == std::wstring_view::npos || (slash != std::wstring_view::npos && dot < slash)) {
        return {};
    }
    return ToLowerW(path.substr(dot + 1));
}

inline bool IsAllDigits(std::wstring_view s) {
    if (s.empty()) return false;
    for (wchar_t c : s) {
        if (c < L'0' || c > L'9') return false;
    }
    return true;
}

inline bool IsSplitArchiveFilename(std::wstring_view path) {
    auto slash = path.find_last_of(L"\\/");
    auto name = (slash == std::wstring_view::npos) ? path : path.substr(slash + 1);
    auto lower = ToLowerW(name);
    auto ext = GetExtensionLower(lower);

    if (ext.size() == 3 && IsAllDigits(ext)) return true;
    if (ext.size() == 3 && (ext[0] == L'z' || ext[0] == L'r') && IsAllDigits(std::wstring_view(ext).substr(1))) return true;

    if (ext == L"rar") {
        auto stem = lower.substr(0, lower.size() - 4);
        auto dot = stem.find_last_of(L'.');
        if (dot != std::wstring::npos) {
            auto part = stem.substr(dot + 1);
            if (part.size() > 4 && part.compare(0, 4, L"part") == 0 && IsAllDigits(std::wstring_view(part).substr(4))) {
                return true;
            }
        }
    }
    return false;
}

inline bool IsKnownArchivePath(std::wstring_view path) {
    static constexpr const wchar_t* kExts[] = {
        L"zip", L"zipx", L"7z", L"rar",
        L"tar", L"tgz", L"tbz", L"tbz2", L"txz", L"tlz", L"taz", L"tzst",
        L"gz", L"gzip", L"bz", L"bz2", L"bzip2", L"xz", L"lz", L"lzma", L"lzma86", L"zst", L"lz4", L"br", L"z",
        L"cbz", L"cb7", L"cbr", L"cbt",
        L"jar", L"war", L"ear", L"apk", L"aab", L"ipa", L"epub", L"xpi", L"crx",
        L"appx", L"msix", L"vsix", L"nupkg", L"whl", L"ova", L"xip",
        L"iso", L"img", L"udf", L"dmg", L"cab", L"arj", L"lzh", L"lha", L"pma",
        L"cpio", L"ar", L"rpm", L"deb", L"udeb", L"xar", L"pkg",
        L"wim", L"swm", L"esd", L"ppkg", L"msi", L"msp", L"msm", L"chm", L"nsis",
        L"vhd", L"vhdx", L"vmdk", L"vdi", L"qcow", L"qcow2",
        L"squashfs", L"cramfs", L"hfs", L"hfsx", L"apfs", L"ntfs", L"fat", L"ext", L"ext2", L"ext3", L"ext4"
    };
    auto ext = GetExtensionLower(path);
    for (const auto* e : kExts) {
        if (ext == e) return true;
    }
    return IsSplitArchiveFilename(path);
}

inline bool ReadAtOffset(HANDLE hFile, uint64_t offset, uint8_t* buffer, DWORD count, DWORD* outRead) {
    LARGE_INTEGER li{};
    li.QuadPart = static_cast<LONGLONG>(offset);
    if (!SetFilePointerEx(hFile, li, nullptr, FILE_BEGIN)) return false;
    return ReadFile(hFile, buffer, count, outRead, nullptr) != FALSE;
}

inline bool VerifyZipLocalHeader(HANDLE hFile, uint64_t offset, uint64_t fileSize) {
    if (offset > fileSize || fileSize - offset < 4) return false;
    uint8_t b[30]{};
    DWORD n = 0;
    if (!ReadAtOffset(hFile, offset, b, 30, &n) || n < 4) return false;
    if (b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x05 && b[3] == 0x06) return true;
    if (n < 30 || b[0] != 0x50 || b[1] != 0x4B || b[2] != 0x03 || b[3] != 0x04) return false;
    uint16_t ver = ReadU16LE(b + 4) & 0x00FF;
    uint16_t method = ReadU16LE(b + 8);
    uint16_t nameLen = ReadU16LE(b + 26);
    bool validMethod = (method == 0 || method == 1 || method == 6 || method == 8 || method == 9 ||
                        method == 12 || method == 14 || method == 93 || (method >= 95 && method <= 99));
    return ver <= 80 && validMethod && nameLen > 0 && nameLen <= 4096;
}

inline bool IsNonArchiveZipContainerPath(std::wstring_view path) {
    static constexpr const wchar_t* kDocZipExts[] = {
        L"docx", L"docm", L"dotx", L"dotm",
        L"xlsx", L"xlsm", L"xltx", L"xltm", L"xlsb",
        L"pptx", L"pptm", L"potx", L"potm", L"ppsx", L"ppsm",
        L"odt", L"ods", L"odp", L"odg", L"odf", L"ott", L"ots", L"otp",
        L"vsdx", L"vsdm", L"pages", L"numbers", L"key",
        L"3mf", L"kra", L"ora", L"sketch", L"xd", L"xmind", L"mmap", L"mm"
    };
    auto ext = GetExtensionLower(path);
    for (const auto* e : kDocZipExts) {
        if (ext == e) return true;
    }
    return false;
}

inline bool QuickDetectDisguisedArchive(const std::wstring& path) {
    // Skip UNC / network paths in Explorer right-click pre-check to avoid stalls
    if (path.size() >= 2 && path[0] == L'\\' && path[1] == L'\\') return false;
    // Never flag Office / OpenDocument / design ZIP containers as disguised hidden archives
    if (IsNonArchiveZipContainerPath(path)) return false;

    DWORD attrs = GetFileAttributesW(path.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) return false;

    // Never open cloud-only OneDrive / Cloud Files placeholders (would trigger download & freeze Explorer!)
    constexpr DWORD kCloudPlaceholderMask = 0x00001000u | 0x00040000u | 0x00400000u; // OFFLINE | RECALL_ON_OPEN | RECALL_ON_DATA_ACCESS
    if ((attrs & kCloudPlaceholderMask) != 0) return false;

    HANDLE hFile = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hFile == INVALID_HANDLE_VALUE) return false;

    LARGE_INTEGER sizeLi{};
    if (!GetFileSizeEx(hFile, &sizeLi) || sizeLi.QuadPart < 22) {
        CloseHandle(hFile);
        return false;
    }
    const uint64_t fileSize = static_cast<uint64_t>(sizeLi.QuadPart);

    // 1. Check direct magic at offset 0 (renamed archive with wrong extension)
    uint8_t head[64]{};
    DWORD headRead = 0;
    if (ReadAtOffset(hFile, 0, head, 64, &headRead) && headRead >= 8) {
        bool directArchive =
            (head[0] == 0x50 && head[1] == 0x4B && ((head[2] == 0x03 && head[3] == 0x04) || (head[2] == 0x05 && head[3] == 0x06))) ||
            (head[0] == 0x37 && head[1] == 0x7A && head[2] == 0xBC && head[3] == 0xAF && head[4] == 0x27 && head[5] == 0x1C) ||
            (head[0] == 0x52 && head[1] == 0x61 && head[2] == 0x72 && head[3] == 0x21 && head[4] == 0x1A && head[5] == 0x07 &&
             (head[6] == 0x00 || (head[6] == 0x01 && head[7] == 0x00))) ||
            (head[0] == 0x1F && head[1] == 0x8B) ||
            (head[0] == 0x42 && head[1] == 0x5A && head[2] == 0x68) ||
            (head[0] == 0xFD && head[1] == 0x37 && head[2] == 0x7A && head[3] == 0x58 && head[4] == 0x5A && head[5] == 0x00);
        if (directArchive) {
            CloseHandle(hFile);
            return true;
        }
    }

    // TAR "ustar" at offset 257
    if (fileSize >= 265) {
        uint8_t ustar[5]{};
        DWORD n = 0;
        if (ReadAtOffset(hFile, 257, ustar, 5, &n) && n == 5 && std::memcmp(ustar, "ustar", 5) == 0) {
            CloseHandle(hFile);
            return true;
        }
    }
    // ISO9660 "CD001" at offset 0x8001
    if (fileSize >= 0x8006) {
        uint8_t iso[5]{};
        DWORD n = 0;
        if (ReadAtOffset(hFile, 0x8001, iso, 5, &n) && n == 5 && std::memcmp(iso, "CD001", 5) == 0) {
            CloseHandle(hFile);
            return true;
        }
    }
    // DMG "koly" trailer (last 512 bytes)
    if (fileSize >= 512) {
        uint8_t koly[4]{};
        DWORD n = 0;
        if (ReadAtOffset(hFile, fileSize - 512, koly, 4, &n) && n == 4 && std::memcmp(koly, "koly", 4) == 0) {
            CloseHandle(hFile);
            return true;
        }
    }

    // 2. O(1) ZIP / ZIP64 EOCD tail inspection (handles multi-GB MP4 prefixes in < 0.2ms)
    const DWORD maxTail = static_cast<DWORD>(std::min<uint64_t>(fileSize, 70000ULL));
    const uint64_t tailStart = fileSize - maxTail;
    std::vector<uint8_t> tail(maxTail);
    DWORD tailRead = 0;
    if (ReadAtOffset(hFile, tailStart, tail.data(), maxTail, &tailRead) && tailRead >= 22) {
        for (int i = static_cast<int>(tailRead) - 22; i >= 0; --i) {
            if (tail[i] == 0x50 && tail[i + 1] == 0x4B && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
                uint16_t commentLen = ReadU16LE(&tail[i + 20]);
                if (i + 22 + commentLen <= static_cast<int>(tailRead)) {
                    uint64_t eocdAbs = tailStart + static_cast<uint64_t>(i);
                    uint64_t cdSize = ReadU32LE(&tail[i + 12]);
                    uint64_t cdOff = ReadU32LE(&tail[i + 16]);
                    uint64_t cdAnchor = eocdAbs;

                    if (i >= 20 && tail[i - 20] == 0x50 && tail[i - 19] == 0x4B && tail[i - 18] == 0x06 && tail[i - 17] == 0x07) {
                        int locIdx = i - 20;
                        uint64_t locAbs = tailStart + static_cast<uint64_t>(locIdx);
                        bool foundZ64 = false;
                        if (locIdx >= 56 && tail[locIdx - 56] == 0x50 && tail[locIdx - 55] == 0x4B && tail[locIdx - 54] == 0x06 && tail[locIdx - 53] == 0x06) {
                            cdAnchor = tailStart + static_cast<uint64_t>(locIdx - 56);
                            cdSize = ReadU64LE(&tail[locIdx - 56 + 40]);
                            cdOff = ReadU64LE(&tail[locIdx - 56 + 48]);
                            foundZ64 = true;
                        }
                        if (!foundZ64 && locIdx >= 56) {
                            int scanMin = locIdx > 4096 ? locIdx - 4096 : 0;
                            for (int z = locIdx - 56; z >= scanMin; --z) {
                                if (tail[z] == 0x50 && tail[z + 1] == 0x4B && tail[z + 2] == 0x06 && tail[z + 3] == 0x06) {
                                    uint64_t recSize = ReadU64LE(&tail[z + 4]);
                                    uint64_t candAbs = tailStart + static_cast<uint64_t>(z);
                                    if (candAbs <= locAbs && locAbs - candAbs >= 12 && (locAbs - candAbs - 12) == recSize) {
                                        cdAnchor = candAbs;
                                        cdSize = ReadU64LE(&tail[z + 40]);
                                        cdOff = ReadU64LE(&tail[z + 48]);
                                        break;
                                    }
                                }
                            }
                        }
                    }

                    if (cdSize <= cdAnchor) {
                        uint64_t cdActual = cdAnchor - cdSize;
                        uint8_t cdSig[4]{};
                        DWORD sigRead = 0;
                        bool validCd = (cdSize == 0) ||
                            (ReadAtOffset(hFile, cdActual, cdSig, 4, &sigRead) && sigRead == 4 &&
                             cdSig[0] == 0x50 && cdSig[1] == 0x4B && cdSig[2] == 0x01 && cdSig[3] == 0x02);
                        if (validCd && cdActual >= cdOff) {
                            uint64_t impliedPrefix = cdActual - cdOff;
                            if (VerifyZipLocalHeader(hFile, impliedPrefix, fileSize)) {
                                CloseHandle(hFile);
                                return true;
                            }
                            // Fallback for disguised ZIPs whose CD offsets are already absolute (impliedPrefix == 0 points at disguise container):
                            if (impliedPrefix == 0 && cdSize >= 46) {
                                uint8_t cdEntry[46]{};
                                DWORD cdRead = 0;
                                if (ReadAtOffset(hFile, cdActual, cdEntry, 46, &cdRead) && cdRead == 46 &&
                                    cdEntry[0] == 0x50 && cdEntry[1] == 0x4B && cdEntry[2] == 0x01 && cdEntry[3] == 0x02) {
                                    uint64_t localOff = ReadU32LE(cdEntry + 42);
                                    if (localOff == 0xFFFFFFFFULL) {
                                        uint16_t nameLen = ReadU16LE(cdEntry + 28);
                                        uint16_t extraLen = ReadU16LE(cdEntry + 30);
                                        if (extraLen >= 12 && extraLen <= 4096 && cdActual + 46 + nameLen + extraLen <= cdAnchor) {
                                            std::vector<uint8_t> extra(extraLen);
                                            DWORD exRead = 0;
                                            if (ReadAtOffset(hFile, cdActual + 46 + nameLen, extra.data(), extraLen, &exRead) && exRead == extraLen) {
                                                size_t pos = 0;
                                                while (pos + 4 <= exRead) {
                                                    uint16_t hid = ReadU16LE(extra.data() + pos);
                                                    uint16_t hsz = ReadU16LE(extra.data() + pos + 2);
                                                    pos += 4;
                                                    if (pos + hsz > exRead) break;
                                                    if (hid == 0x0001) {
                                                        size_t zOff = pos;
                                                        if (ReadU32LE(cdEntry + 24) == 0xFFFFFFFFU) zOff += 8;
                                                        if (ReadU32LE(cdEntry + 20) == 0xFFFFFFFFU) zOff += 8;
                                                        if (zOff + 8 <= pos + hsz) localOff = ReadU64LE(extra.data() + zOff);
                                                        break;
                                                    }
                                                    pos += hsz;
                                                }
                                            }
                                        }
                                    }
                                    if (localOff > 0 && VerifyZipLocalHeader(hFile, localOff, fileSize)) {
                                        CloseHandle(hFile);
                                        return true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // 3. Fast 64 KB head scan for image-seed 7z / RAR polyglots
    const DWORD scanLen = static_cast<DWORD>(std::min<uint64_t>(fileSize, 65536ULL));
    std::vector<uint8_t> chunk(scanLen);
    DWORD chunkRead = 0;
    if (ReadAtOffset(hFile, 0, chunk.data(), scanLen, &chunkRead) && chunkRead >= 32) {
        for (DWORD i = 1; i + 8 <= chunkRead; ++i) {
            if (chunk[i] == 0x37 && chunk[i + 1] == 0x7A && chunk[i + 2] == 0xBC &&
                chunk[i + 3] == 0xAF && chunk[i + 4] == 0x27 && chunk[i + 5] == 0x1C &&
                i + 32 <= chunkRead && chunk[i + 6] == 0) {
                uint64_t nextOff = ReadU64LE(&chunk[i + 12]);
                uint64_t nextSize = ReadU64LE(&chunk[i + 20]);
                uint64_t afterHdr = static_cast<uint64_t>(i) + 32ULL;
                if (nextSize > 0 && afterHdr <= fileSize &&
                    nextOff <= fileSize - afterHdr &&
                    nextSize <= fileSize - afterHdr - nextOff) {
                    CloseHandle(hFile);
                    return true;
                }
            }
            if (chunk[i] == 0x52 && chunk[i + 1] == 0x61 && chunk[i + 2] == 0x72 &&
                chunk[i + 3] == 0x21 && chunk[i + 4] == 0x1A && chunk[i + 5] == 0x07 &&
                (chunk[i + 6] == 0x00 || (chunk[i + 6] == 0x01 && chunk[i + 7] == 0x00))) {
                CloseHandle(hFile);
                return true;
            }
        }
    }

    CloseHandle(hFile);
    return false;
}

} // namespace parcelzip::shell
