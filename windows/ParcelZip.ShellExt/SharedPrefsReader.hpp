#pragma once
#include <windows.h>
#include <shlobj.h>
#include <string>
#include <string_view>

namespace parcelzip::shell {

// Preferences the IExplorerCommand (Win11 modern menu) actually consumes. The "menuStyle" flat/submenu choice is
// deliberately absent: the modern menu is always a single "ParcelZip" root with sub-commands (one stable CLSID in
// the SparsePackage manifest), and the flat layout only exists for the classic HKCU\...\shell verbs that
// ShellIntegrationService writes from C#.
struct ShellPreferences {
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

inline bool ParseHex4(const std::string& s, size_t pos, uint32_t& outVal) {
    if (pos + 4 > s.size()) return false;
    int h0 = HexDigitValue(s[pos]), h1 = HexDigitValue(s[pos + 1]),
        h2 = HexDigitValue(s[pos + 2]), h3 = HexDigitValue(s[pos + 3]);
    if (h0 < 0 || h1 < 0 || h2 < 0 || h3 < 0) return false;
    outVal = (static_cast<uint32_t>(h0) << 12) | (static_cast<uint32_t>(h1) << 8) |
             (static_cast<uint32_t>(h2) << 4) | static_cast<uint32_t>(h3);
    return true;
}

inline size_t FindJsonKeyValueStart(const std::string& json, const std::string& key) {
    size_t pos = 0;
    int depth = 0;
    while (pos < json.size()) {
        char c = json[pos];
        if (c == '{' || c == '[') {
            ++depth;
            ++pos;
        } else if (c == '}' || c == ']') {
            --depth;
            ++pos;
        } else if (c == '"') {
            size_t start = ++pos;
            std::string str;
            while (pos < json.size()) {
                char sc = json[pos++];
                if (sc == '\\' && pos < json.size()) {
                    str.push_back(json[pos++]);
                } else if (sc == '"') {
                    break;
                } else {
                    str.push_back(sc);
                }
            }
            (void)start;
            size_t look = pos;
            while (look < json.size() && (json[look] == ' ' || json[look] == '\t' || json[look] == '\r' || json[look] == '\n')) ++look;
            if (depth == 1 && look < json.size() && json[look] == ':' && str == key) {
                ++look;
                while (look < json.size() && (json[look] == ' ' || json[look] == '\t' || json[look] == '\r' || json[look] == '\n')) ++look;
                return look;
            }
        } else {
            ++pos;
        }
    }
    return std::string::npos;
}

inline std::string ExtractJsonString(const std::string& json, const std::string& key) {
    auto pos = FindJsonKeyValueStart(json, key);
    if (pos == std::string::npos || pos >= json.size() || json[pos] != '"') return {};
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
            else if (next == 'u') {
                uint32_t cp = 0;
                if (ParseHex4(json, pos, cp)) {
                    pos += 4;
                    if (cp >= 0xD800 && cp <= 0xDBFF && pos + 6 <= json.size() && json[pos] == '\\' && json[pos + 1] == 'u') {
                        uint32_t low = 0;
                        if (ParseHex4(json, pos + 2, low) && low >= 0xDC00 && low <= 0xDFFF) {
                            pos += 6;
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
                        }
                    }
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
    auto pos = FindJsonKeyValueStart(json, key);
    if (pos == std::string::npos) return defaultVal;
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
    if (len == 0 || len >= std::size(buf)) return {};
    std::wstring full(buf, len);
    auto slash = full.find_last_of(L"\\/");
    return slash == std::wstring::npos ? std::wstring{} : full.substr(0, slash);
}

// RAII SRWLOCK guards: copies of std::string / std::vector made under a lock may throw std::bad_alloc, and the
// lock must still be released on that path (callers catch exceptions at the COM boundary).
class SrwExclusiveGuard {
public:
    explicit SrwExclusiveGuard(SRWLOCK& lock) : m_lock(lock) { AcquireSRWLockExclusive(&m_lock); }
    ~SrwExclusiveGuard() { ReleaseSRWLockExclusive(&m_lock); }
    SrwExclusiveGuard(const SrwExclusiveGuard&) = delete;
    SrwExclusiveGuard& operator=(const SrwExclusiveGuard&) = delete;
private:
    SRWLOCK& m_lock;
};

class SrwSharedGuard {
public:
    explicit SrwSharedGuard(SRWLOCK& lock) : m_lock(lock) { AcquireSRWLockShared(&m_lock); }
    ~SrwSharedGuard() { ReleaseSRWLockShared(&m_lock); }
    SrwSharedGuard(const SrwSharedGuard&) = delete;
    SrwSharedGuard& operator=(const SrwSharedGuard&) = delete;
private:
    SRWLOCK& m_lock;
};

inline std::wstring ResolvePrefsFilePath() {
    std::wstring path;
    PWSTR localAppData = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &localAppData)) && localAppData) {
        path = std::wstring(localAppData) + L"\\ParcelZip\\explorer_prefs.json";
    }
    if (localAppData) CoTaskMemFree(localAppData);
    return path;
}

inline void ParsePrefsJson(const std::string& content, ShellPreferences& prefs) {
    prefs.detectDisguised = ExtractJsonBool(content, "detectDisguisedArchivesInMenu", true);
    auto lang = ExtractJsonString(content, "appLanguage");
    if (!lang.empty()) prefs.language = lang;
    auto exeUtf8 = ExtractJsonString(content, "appExecutablePath");
    if (!exeUtf8.empty()) prefs.appExecutablePath = Utf8ToWide(exeUtf8);
}

// Parsed explorer_prefs.json, reused while the file's LastWriteTime and size are unchanged so GetIcon /
// EnumSubCommands (called on every right click, often on Explorer's UI thread) do not re-read and re-parse it.
struct PrefsCache {
    SRWLOCK lock = SRWLOCK_INIT;
    bool valid = false;
    FILETIME lastWrite{};
    ULONGLONG size = 0;
    ShellPreferences parsed;
    std::wstring prefsPath;
    bool prefsPathResolved = false;
};

inline PrefsCache& GetPrefsCache() {
    static PrefsCache cache;
    return cache;
}

inline ShellPreferences LoadPrefsFileCached() {
    auto& cache = GetPrefsCache();
    std::wstring prefsPath;
    {
        SrwExclusiveGuard guard(cache.lock);
        if (!cache.prefsPathResolved) {
            cache.prefsPath = ResolvePrefsFilePath();
            cache.prefsPathResolved = !cache.prefsPath.empty();
        }
        prefsPath = cache.prefsPath;
    }

    ShellPreferences prefs;
    if (prefsPath.empty()) return prefs;

    WIN32_FILE_ATTRIBUTE_DATA attrs{};
    if (!GetFileAttributesExW(prefsPath.c_str(), GetFileExInfoStandard, &attrs)) {
        SrwExclusiveGuard guard(cache.lock);
        cache.valid = false;
        return prefs;
    }
    const ULONGLONG size = (static_cast<ULONGLONG>(attrs.nFileSizeHigh) << 32) | attrs.nFileSizeLow;

    {
        SrwSharedGuard guard(cache.lock);
        if (cache.valid && cache.size == size && CompareFileTime(&cache.lastWrite, &attrs.ftLastWriteTime) == 0) {
            prefs = cache.parsed;
            return prefs;
        }
    }

    HANDLE hFile = CreateFileW(prefsPath.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                               nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hFile == INVALID_HANDLE_VALUE) return prefs;
    struct FileCloser {
        HANDLE h;
        ~FileCloser() { CloseHandle(h); }
    } closer{ hFile };
    bool parsedOk = false;
    FILETIME readWrite = attrs.ftLastWriteTime;
    ULONGLONG readSize = size;
    BY_HANDLE_FILE_INFORMATION info{};
    if (GetFileInformationByHandle(hFile, &info)) {
        readWrite = info.ftLastWriteTime;
        readSize = (static_cast<ULONGLONG>(info.nFileSizeHigh) << 32) | info.nFileSizeLow;
    }
    if (readSize > 0 && readSize < 65536) {
        std::string content(static_cast<size_t>(readSize), '\0');
        DWORD read = 0;
        if (ReadFile(hFile, content.data(), static_cast<DWORD>(content.size()), &read, nullptr)) {
            content.resize(read);
            ParsePrefsJson(content, prefs);
            parsedOk = (read == readSize);
        }
    }

    if (parsedOk) {
        SrwExclusiveGuard guard(cache.lock);
        cache.parsed = prefs;
        cache.lastWrite = readWrite;
        cache.size = readSize;
        cache.valid = true;
    }
    return prefs;
}

inline ShellPreferences LoadShellPreferences(HMODULE hModule) {
    ShellPreferences prefs = LoadPrefsFileCached();

    // The registered DLL belongs to a specific copy of ParcelZip. Prefer that copy
    // even when older versions left another executable path in shared preferences.
    auto dllDir = GetDllDirectory(hModule);
    if (!dllDir.empty()) {
        std::wstring sameDirectory = dllDir + L"\\ParcelZip.exe";
        std::wstring parentDirectory = dllDir + L"\\..\\ParcelZip.exe";
        if (GetFileAttributesW(sameDirectory.c_str()) != INVALID_FILE_ATTRIBUTES) prefs.appExecutablePath = sameDirectory;
        else if (GetFileAttributesW(parentDirectory.c_str()) != INVALID_FILE_ATTRIBUTES) prefs.appExecutablePath = parentDirectory;
    }

    return prefs;
}

} // namespace parcelzip::shell
