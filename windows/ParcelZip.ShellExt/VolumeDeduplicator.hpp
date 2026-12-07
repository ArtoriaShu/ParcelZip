#pragma once
#include "PolyglotQuickDetect.hpp"
#include <unordered_set>

namespace parcelzip::shell {

inline std::vector<std::wstring> PrimaryCandidates(const std::wstring& path) {
    auto slash = path.find_last_of(L"\\/");
    auto dot = path.find_last_of(L'.');
    if (dot == std::wstring::npos || (slash != std::wstring::npos && dot < slash)) {
        return { path };
    }
    std::wstring base = path.substr(0, dot);
    std::wstring ext = path.substr(dot + 1);
    std::wstring lower = ToLowerW(ext);

    if (ext.size() == 3 && IsAllDigits(ext)) {
        return { base + L".001" };
    }
    if (ext.size() == 3 && (lower[0] == L'z' || lower[0] == L'r') && IsAllDigits(std::wstring_view(ext).substr(1))) {
        return { base + (lower[0] == L'z' ? L".zip" : L".rar") };
    }
    if (lower == L"rar") {
        auto dot2 = base.find_last_of(L'.');
        if (dot2 != std::wstring::npos && (slash == std::wstring::npos || dot2 > slash)) {
            std::wstring part = base.substr(dot2 + 1);
            std::wstring partLower = ToLowerW(part);
            if (partLower.size() > 4 && partLower.compare(0, 4, L"part") == 0 && IsAllDigits(std::wstring_view(part).substr(4))) {
                std::wstring digits = part.substr(4);
                size_t firstNonZero = digits.find_first_not_of(L'0');
                if (firstNonZero != std::wstring::npos && digits.substr(firstNonZero) == L"1") {
                    return { path };
                }
                std::wstring stem = base.substr(0, dot2);
                std::wstring prefix = part.substr(0, 4);
                std::vector<std::wstring> res;
                for (size_t w = digits.size(); w >= 1; --w) {
                    res.push_back(stem + L"." + prefix + std::wstring(w - 1, L'0') + L"1." + ext);
                }
                return res;
            }
        }
    }
    return { path };
}

inline std::vector<std::wstring> PrimaryVolumes(const std::vector<std::wstring>& paths) {
    std::unordered_set<std::wstring> selectedLower;
    for (const auto& p : paths) selectedLower.insert(ToLowerW(p));

    std::unordered_set<std::wstring> seenLower;
    std::vector<std::wstring> result;
    for (const auto& p : paths) {
        auto candidates = PrimaryCandidates(p);
        std::wstring chosen = p;
        bool matched = false;
        for (const auto& c : candidates) {
            if (selectedLower.count(ToLowerW(c))) {
                chosen = c;
                matched = true;
                break;
            }
        }
        if (!matched) {
            for (const auto& c : candidates) {
                DWORD attrs = GetFileAttributesW(c.c_str());
                if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0) {
                    chosen = c;
                    matched = true;
                    break;
                }
            }
        }
        if (!matched && !candidates.empty()) chosen = candidates[0];

        auto key = ToLowerW(chosen);
        if (seenLower.insert(key).second) {
            result.push_back(chosen);
        }
    }
    return result;
}

} // namespace parcelzip::shell
