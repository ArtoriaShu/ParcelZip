#pragma once
#include <windows.h>
#include <shlobj.h>
#include <string>
#include <string_view>
#include <fstream>
#include <sstream>

namespace parcelzip::shell {

struct ShellPreferences {
    bool flatMenu = false; // false = Scheme B (Submenu), true = Scheme A (Flat + More)
    bool detectDisguised = true;
    std::string language = "system";
    std::wstring appExecutablePath;
};

inline std::wstring Utf8ToWide(const std::string& utf8) {
    if (utf8.empty()) return {};
    int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (len <= 0) return {};
    std::wstring out(len, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), len);
    return out;
}

inline std::string WideToUtf8(std::wstring_view wide) {
    if (wide.empty()) return {};
    int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
    if (len <= 0) return {};
    std::string out(len, '\0');
    WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()), out.data(), len, nullptr, nullptr);
    return out;
}

inline void AppendCodePointUtf8(std::string& out, uint32_t cp) {
    if (cp <= 0x7F) {
        out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
        out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
        out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
        out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
}

inline int HexDigitValue(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

inline std::string ExtractJsonString(const std::string& json, const std::string& key) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return {};
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')) ++pos;
    // Reject non-string values such as null/bool/number instead of skipping into the next key!
    if (pos >= json.size() || json[pos] != '"') return {};
    ++pos;
    std::string val;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '\\' && pos < json.size()) {
            char next = json[pos++];
            if (next == '\\' || next == '"' || next == '/') val.push_back(next);
            else if (next == 'n') val.push_back('\n');
            else if (next == 'r') val.push_back('\r');
            else if (next == 't') val.push_back('\t');
            else if (next == 'u' && pos + 4 <= json.size()) {
                int h0 = HexDigitValue(json[pos]), h1 = HexDigitValue(json[pos + 1]),
                    h2 = HexDigitValue(json[pos + 2]), h3 = HexDigitValue(json[pos + 3]);
                if (h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0) {
                    uint32_t cp = (static_cast<uint32_t>(h0) << 12) | (static_cast<uint32_t>(h1) << 8) |
                                  (static_cast<uint32_t>(h2) << 4) | static_cast<uint32_t>(h3);
                    pos += 4;
                    AppendCodePointUtf8(val, cp);
                }
            }
            else val.push_back(next);
        } else if (c == '"') {
            break;
        } else {
            val.push_back(c);
        }
    }
    return val;
}

inline bool ExtractJsonBool(const std::string& json, const std::string& key, bool defaultVal) {
    std::string needle = "\"" + key + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return defaultVal;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return defaultVal;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')) ++pos;
    if (json.compare(pos, 4, "true") == 0) return true;
    if (json.compare(pos, 5, "false") == 0) return false;
    return defaultVal;
}

inline std::string ResolveLanguageCode(const std::string& configured) {
    if (!configured.empty() && configured != "system") return configured;
    LANGID lid = GetUserDefaultUILanguage();
    WORD primary = PRIMARYLANGID(lid);
    WORD sub = SUBLANGID(lid);
    if (primary == LANG_CHINESE) {
        if (sub == SUBLANG_CHINESE_TRADITIONAL || sub == SUBLANG_CHINESE_HONGKONG || sub == SUBLANG_CHINESE_MACAU)
            return "zh-Hant";
        return "zh-Hans";
    }
    if (primary == LANG_JAPANESE) return "ja";
    if (primary == LANG_KOREAN) return "ko";
    if (primary == LANG_GERMAN) return "de";
    if (primary == LANG_FRENCH) return "fr";
    if (primary == LANG_SPANISH) return "es";
    return "en";
}

inline std::wstring GetDllDirectory(HMODULE hModule) {
    wchar_t buf[MAX_PATH * 4]{};
    DWORD len = GetModuleFileNameW(hModule, buf, static_cast<DWORD>(std::size(buf)));
    if (len == 0) return {};
    std::wstring full(buf, len);
    auto slash = full.find_last_of(L"\\/");
    return slash == std::wstring::npos ? std::wstring{} : full.substr(0, slash);
}

inline ShellPreferences LoadShellPreferences(HMODULE hModule) {
    ShellPreferences prefs;

    PWSTR localAppData = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &localAppData)) && localAppData) {
        std::wstring prefsPath = std::wstring(localAppData) + L"\\ParcelZip\\explorer_prefs.json";
        CoTaskMemFree(localAppData);

        HANDLE hFile = CreateFileW(prefsPath.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                   nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (hFile != INVALID_HANDLE_VALUE) {
            LARGE_INTEGER sz{};
            if (GetFileSizeEx(hFile, &sz) && sz.QuadPart > 0 && sz.QuadPart < 65536) {
                std::string content(static_cast<size_t>(sz.QuadPart), '\0');
                DWORD read = 0;
                if (ReadFile(hFile, content.data(), static_cast<DWORD>(content.size()), &read, nullptr)) {
                    content.resize(read);
                    prefs.flatMenu = (ExtractJsonString(content, "menuStyle") == "flat");
                    prefs.detectDisguised = ExtractJsonBool(content, "detectDisguisedArchivesInMenu", true);
                    auto lang = ExtractJsonString(content, "appLanguage");
                    if (!lang.empty()) prefs.language = lang;
                    auto exeUtf8 = ExtractJsonString(content, "appExecutablePath");
                    if (!exeUtf8.empty()) prefs.appExecutablePath = Utf8ToWide(exeUtf8);
                }
            }
            CloseHandle(hFile);
        }
    }

    // Fallback: locate ParcelZip.exe relative to ShellExt DLL directory
    if (prefs.appExecutablePath.empty() || GetFileAttributesW(prefs.appExecutablePath.c_str()) == INVALID_FILE_ATTRIBUTES) {
        auto dllDir = GetDllDirectory(hModule);
        std::wstring cand1 = dllDir + L"\\ParcelZip.exe";
        std::wstring cand2 = dllDir + L"\\..\\ParcelZip.exe";
        if (GetFileAttributesW(cand1.c_str()) != INVALID_FILE_ATTRIBUTES) prefs.appExecutablePath = cand1;
        else if (GetFileAttributesW(cand2.c_str()) != INVALID_FILE_ATTRIBUTES) prefs.appExecutablePath = cand2;
    }

    return prefs;
}

} // namespace parcelzip::shell
