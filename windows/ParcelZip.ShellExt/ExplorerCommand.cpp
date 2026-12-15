#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <shobjidl_core.h>
#include <shlwapi.h>
#include <objbase.h>
#include <sddl.h>
#include <aclapi.h>
#include <atomic>
#include <memory>
#include <string>
#include <vector>

#include "LocalizedMenuStrings.hpp"
#include "PolyglotQuickDetect.hpp"
#include "VolumeDeduplicator.hpp"
#include "SharedPrefsReader.hpp"

#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "user32.lib")

namespace {

// {8A4E6F1D-9B2C-4E7A-A1D3-5C8F2E4B7A90}
constexpr CLSID CLSID_ParcelZipExplorerCommand =
    { 0x8A4E6F1D, 0x9B2C, 0x4E7A, { 0xA1, 0xD3, 0x5C, 0x8F, 0x2E, 0x4B, 0x7A, 0x90 } };

HMODULE g_hModule = nullptr;
std::atomic<long> g_dllRefCount{ 0 };

HRESULT AllocCoTaskMemString(const std::wstring& s, LPWSTR* ppStr) {
    if (!ppStr) return E_POINTER;
    size_t bytes = (s.size() + 1) * sizeof(wchar_t);
    auto* buf = static_cast<wchar_t*>(CoTaskMemAlloc(bytes));
    if (!buf) return E_OUTOFMEMORY;
    memcpy(buf, s.c_str(), bytes);
    *ppStr = buf;
    return S_OK;
}

std::vector<std::wstring> ExtractPathsFromItemArray(IShellItemArray* psiItemArray) {
    std::vector<std::wstring> paths;
    if (!psiItemArray) return paths;
    DWORD count = 0;
    if (FAILED(psiItemArray->GetCount(&count))) return paths;
    paths.reserve(count);
    for (DWORD i = 0; i < count; ++i) {
        IShellItem* item = nullptr;
        if (SUCCEEDED(psiItemArray->GetItemAt(i, &item)) && item) {
            PWSTR pszPath = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &pszPath)) && pszPath) {
                paths.emplace_back(pszPath);
                CoTaskMemFree(pszPath);
            }
            item->Release();
        }
    }
    return paths;
}

std::string EscapeJsonString(std::string_view s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (char c : s) {
        if (c == '\\') out += "\\\\";
        else if (c == '"') out += "\\\"";
        else if (c == '\n') out += "\\n";
        else if (c == '\r') out += "\\r";
        else if (c == '\t') out += "\\t";
        else out.push_back(c);
    }
    return out;
}

bool GetCurrentUserSid(std::vector<BYTE>& outSidBuf, std::wstring& outSidString) {
    HANDLE hToken = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &hToken)) return false;
    DWORD needed = 0;
    GetTokenInformation(hToken, TokenUser, nullptr, 0, &needed);
    if (needed == 0) {
        CloseHandle(hToken);
        return false;
    }
    std::vector<BYTE> tokenBuf(needed);
    BOOL ok = GetTokenInformation(hToken, TokenUser, tokenBuf.data(), needed, &needed);
    CloseHandle(hToken);
    if (!ok) return false;

    auto* user = reinterpret_cast<TOKEN_USER*>(tokenBuf.data());
    if (!user->User.Sid || !IsValidSid(user->User.Sid)) return false;
    DWORD sidLen = GetLengthSid(user->User.Sid);
    outSidBuf.resize(sidLen);
    memcpy(outSidBuf.data(), user->User.Sid, sidLen);

    LPWSTR strSid = nullptr;
    if (!ConvertSidToStringSidW(user->User.Sid, &strSid) || !strSid) return false;
    outSidString.assign(strSid);
    LocalFree(strSid);
    return true;
}

bool VerifyPipeOwnedByCurrentUser(HANDLE hPipe, PSID expectedSid) {
    if (!expectedSid || !IsValidSid(expectedSid)) return false;
    PSID ownerSid = nullptr;
    PSECURITY_DESCRIPTOR sd = nullptr;
    DWORD status = GetSecurityInfo(
        hPipe,
        SE_KERNEL_OBJECT,
        OWNER_SECURITY_INFORMATION,
        &ownerSid,
        nullptr,
        nullptr,
        nullptr,
        &sd);
    bool match = (status == ERROR_SUCCESS && ownerSid && EqualSid(ownerSid, expectedSid) != FALSE);
    if (sd) LocalFree(sd);
    return match;
}

// Runs one overlapped pipe operation, waiting at most timeoutMs. On timeout the IRP is cancelled and drained before
// returning, so the stack OVERLAPPED and buffers outlive the kernel's use of them.
template <typename Op>
BOOL OverlappedIoWithTimeout(HANDLE h, HANDLE hEvent, OVERLAPPED& ov, DWORD timeoutMs, Op&& op, DWORD& transferred) {
    BOOL ok = op(&ov);
    if (ok) return TRUE;
    if (GetLastError() != ERROR_IO_PENDING) return FALSE;
    if (WaitForSingleObject(hEvent, timeoutMs) == WAIT_OBJECT_0) {
        return GetOverlappedResult(h, &ov, &transferred, FALSE);
    }
    CancelIoEx(h, &ov);
    DWORD cancelledBytes = 0;
    GetOverlappedResult(h, &ov, &cancelledBytes, TRUE);
    return FALSE;
}

bool TrySendViaNamedPipe(const std::string& action, const std::vector<std::wstring>& paths) {
    std::vector<BYTE> userSidBuf;
    std::wstring userSidStr;
    if (!GetCurrentUserSid(userSidBuf, userSidStr)) return false;
    std::wstring pipeName = L"\\\\.\\pipe\\ParcelZip.SingleInstance.CommandPipe.v1." + userSidStr;

    // Use FILE_FLAG_OVERLAPPED + bounded timeouts so a busy ParcelZip.exe can NEVER freeze explorer.exe!
    // GENERIC_READ is needed for the server's "OK\n" acknowledgement (see SingleInstanceIpc.cs).
    HANDLE hPipe = INVALID_HANDLE_VALUE;
    for (int attempt = 0; attempt < 3; ++attempt) {
        hPipe = CreateFileW(
            pipeName.c_str(),
            GENERIC_READ | GENERIC_WRITE | READ_CONTROL,
            0,
            nullptr,
            OPEN_EXISTING,
            FILE_FLAG_OVERLAPPED,
            nullptr);
        if (hPipe != INVALID_HANDLE_VALUE) break;
        if (GetLastError() != ERROR_PIPE_BUSY || attempt == 2) return false;
        WaitNamedPipeW(pipeName.c_str(), 150);
    }
    if (hPipe == INVALID_HANDLE_VALUE) return false;

    if (!VerifyPipeOwnedByCurrentUser(hPipe, reinterpret_cast<PSID>(userSidBuf.data()))) {
        CloseHandle(hPipe);
        return false;
    }

    std::string json = "{\"action\":\"" + EscapeJsonString(action) + "\",\"paths\":[";
    for (size_t i = 0; i < paths.size(); ++i) {
        if (i > 0) json.push_back(',');
        json.push_back('"');
        json += EscapeJsonString(parcelzip::shell::WideToUtf8(paths[i]));
        json.push_back('"');
    }
    json += "]}\n"; // '\n' terminates the frame so the server can reply without waiting for EOF.

    HANDLE hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!hEvent) {
        CloseHandle(hPipe);
        return false;
    }

    OVERLAPPED ov{};
    ov.hEvent = hEvent;
    // The Explorer invocation can grant the running app foreground access before it opens the window.
    ULONG serverProcessId = 0;
    if (GetNamedPipeServerProcessId(hPipe, &serverProcessId)) {
        AllowSetForegroundWindow(serverProcessId);
    }
    DWORD written = 0;
    BOOL ok = OverlappedIoWithTimeout(hPipe, hEvent, ov, 400, [&](OVERLAPPED* pov) {
        return WriteFile(hPipe, json.data(), static_cast<DWORD>(json.size()), &written, pov);
    }, written);
    bool delivered = false;
    if (ok != FALSE && written == json.size()) {
        // Only an explicit "OK" means the running instance queued the command. A primary that is shutting down
        // closes the pipe without one, and the caller then launches ParcelZip.exe so the request is not lost.
        char ack[16]{};
        DWORD ackRead = 0;
        ov = OVERLAPPED{};
        ov.hEvent = hEvent;
        ResetEvent(hEvent);
        BOOL readOk = OverlappedIoWithTimeout(hPipe, hEvent, ov, 1500, [&](OVERLAPPED* pov) {
            return ReadFile(hPipe, ack, static_cast<DWORD>(sizeof(ack) - 1), &ackRead, pov);
        }, ackRead);
        delivered = readOk != FALSE && ackRead >= 2 && ack[0] == 'O' && ack[1] == 'K';
    }
    CloseHandle(hEvent);
    CloseHandle(hPipe);
    return delivered;
}

void DispatchActionToApp(const std::string& action, const std::vector<std::wstring>& paths, const std::wstring& exePath) {
    if (paths.empty()) return;

    // Fast path: send directly over Named Pipe if ParcelZip is already running
    if (TrySendViaNamedPipe(action, paths)) return;
    if (exePath.empty()) return;

    // Write UTF-8 paths list file so arbitrarily many/long Unicode paths launch safely
    wchar_t tempDir[MAX_PATH]{};
    DWORD tempLen = GetTempPathW(MAX_PATH, tempDir);
    if (tempLen == 0 || tempLen >= MAX_PATH) return;

    GUID guid{};
    CoCreateGuid(&guid);
    wchar_t guidStr[64]{};
    swprintf_s(guidStr, L"%08lX%04X%04X%02X%02X", guid.Data1, guid.Data2, guid.Data3, guid.Data4[0], guid.Data4[1]);
    std::wstring listFile = std::wstring(tempDir) + L"pz-cmd-" + guidStr + L".txt";

    HANDLE hFile = CreateFileW(listFile.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_TEMPORARY, nullptr);
    if (hFile == INVALID_HANDLE_VALUE) return;

    std::string body;
    for (const auto& p : paths) {
        body += parcelzip::shell::WideToUtf8(p);
        body.push_back('\n');
    }
    DWORD written = 0;
    BOOL writeOk = WriteFile(hFile, body.data(), static_cast<DWORD>(body.size()), &written, nullptr);
    CloseHandle(hFile);
    if (!writeOk || written != body.size()) {
        DeleteFileW(listFile.c_str());
        return;
    }

    std::wstring cmdLine = L"\"" + exePath + L"\" --command " + parcelzip::shell::Utf8ToWide(action) +
                           L" --paths-file \"" + listFile + L"\"";
    std::vector<wchar_t> cmdBuf(cmdLine.begin(), cmdLine.end());
    cmdBuf.push_back(L'\0');

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(exePath.c_str(), cmdBuf.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    } else {
        DeleteFileW(listFile.c_str());
    }
}

struct SubCommandSpec {
    std::wstring title;
    std::string action; // empty => separator
    std::vector<std::wstring> paths;
    std::wstring iconPath;
};

class LeafExplorerCommand final : public IExplorerCommand {
public:
    explicit LeafExplorerCommand(SubCommandSpec spec, std::wstring exePath)
        : m_spec(std::move(spec)), m_exePath(std::move(exePath)) {
        g_dllRefCount.fetch_add(1);
    }
    ~LeafExplorerCommand() {
        g_dllRefCount.fetch_sub(1);
    }

    // IUnknown
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == __uuidof(IExplorerCommand)) {
            *ppv = static_cast<IExplorerCommand*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return m_ref.fetch_add(1) + 1; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = m_ref.fetch_sub(1) - 1;
        if (r == 0) delete this;
        return r;
    }

    // IExplorerCommand
    HRESULT STDMETHODCALLTYPE GetTitle(IShellItemArray*, LPWSTR* ppszName) override {
        if (!ppszName) return E_POINTER;
        if (m_spec.action.empty()) {
            *ppszName = nullptr;
            return E_NOTIMPL;
        }
        return AllocCoTaskMemString(m_spec.title, ppszName);
    }
    HRESULT STDMETHODCALLTYPE GetIcon(IShellItemArray*, LPWSTR* ppszIcon) override {
        if (!ppszIcon) return E_POINTER;
        if (m_spec.iconPath.empty()) {
            *ppszIcon = nullptr;
            return E_NOTIMPL;
        }
        return AllocCoTaskMemString(m_spec.iconPath, ppszIcon);
    }
    HRESULT STDMETHODCALLTYPE GetToolTip(IShellItemArray*, LPWSTR* ppszInfotip) override {
        if (!ppszInfotip) return E_POINTER;
        *ppszInfotip = nullptr;
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE GetCanonicalName(GUID* pguidCommandName) override {
        if (!pguidCommandName) return E_POINTER;
        *pguidCommandName = GUID_NULL;
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE GetState(IShellItemArray*, BOOL, EXPCMDSTATE* pCmdState) override {
        if (!pCmdState) return E_POINTER;
        *pCmdState = ECS_ENABLED;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Invoke(IShellItemArray* psiItemArray, IBindCtx*) override {
        try {
            if (m_spec.action.empty()) return S_OK;
            auto targetPaths = !m_spec.paths.empty() ? m_spec.paths : ExtractPathsFromItemArray(psiItemArray);
            DispatchActionToApp(m_spec.action, targetPaths, m_exePath);
            return S_OK;
        } catch (const std::bad_alloc&) {
            return E_OUTOFMEMORY;
        } catch (...) {
            return E_FAIL;
        }
    }
    HRESULT STDMETHODCALLTYPE GetFlags(EXPCMDFLAGS* pFlags) override {
        if (!pFlags) return E_POINTER;
        *pFlags = m_spec.action.empty() ? ECF_ISSEPARATOR : ECF_DEFAULT;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE EnumSubCommands(IEnumExplorerCommand** ppEnum) override {
        if (ppEnum) *ppEnum = nullptr;
        return E_NOTIMPL;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
    SubCommandSpec m_spec;
    std::wstring m_exePath;
};

class CommandEnumerator final : public IEnumExplorerCommand {
public:
    CommandEnumerator(std::vector<SubCommandSpec> specs, std::wstring exePath)
        : m_specs(std::move(specs)), m_exePath(std::move(exePath)) {
        g_dllRefCount.fetch_add(1);
    }
    ~CommandEnumerator() {
        g_dllRefCount.fetch_sub(1);
    }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == __uuidof(IEnumExplorerCommand)) {
            *ppv = static_cast<IEnumExplorerCommand*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return m_ref.fetch_add(1) + 1; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = m_ref.fetch_sub(1) - 1;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE Next(ULONG celt, IExplorerCommand** pUICommand, ULONG* pceltFetched) override {
        if (!pUICommand) return E_POINTER;
        if (celt > 1 && !pceltFetched) return E_INVALIDARG;
        ULONG fetched = 0;
        const size_t startIndex = m_index;
        try {
            while (fetched < celt && m_index < m_specs.size()) {
                pUICommand[fetched] = new LeafExplorerCommand(m_specs[m_index], m_exePath);
                ++m_index;
                ++fetched;
            }
            if (pceltFetched) *pceltFetched = fetched;
            return fetched == celt ? S_OK : S_FALSE;
        } catch (const std::bad_alloc&) {
            for (ULONG i = 0; i < fetched; ++i) {
                pUICommand[i]->Release();
                pUICommand[i] = nullptr;
            }
            m_index = startIndex;
            if (pceltFetched) *pceltFetched = 0;
            return E_OUTOFMEMORY;
        } catch (...) {
            for (ULONG i = 0; i < fetched; ++i) {
                pUICommand[i]->Release();
                pUICommand[i] = nullptr;
            }
            m_index = startIndex;
            if (pceltFetched) *pceltFetched = 0;
            return E_FAIL;
        }
    }
    HRESULT STDMETHODCALLTYPE Skip(ULONG celt) override {
        size_t remaining = m_specs.size() - m_index;
        if (static_cast<size_t>(celt) <= remaining) {
            m_index += static_cast<size_t>(celt);
            return S_OK;
        }
        m_index = m_specs.size();
        return S_FALSE;
    }
    HRESULT STDMETHODCALLTYPE Reset() override {
        m_index = 0;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Clone(IEnumExplorerCommand** ppenum) override {
        if (!ppenum) return E_POINTER;
        *ppenum = nullptr;
        try {
            auto* clone = new CommandEnumerator(m_specs, m_exePath);
            clone->m_index = m_index;
            *ppenum = clone;
            return S_OK;
        } catch (const std::bad_alloc&) {
            return E_OUTOFMEMORY;
        } catch (...) {
            return E_FAIL;
        }
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
    std::vector<SubCommandSpec> m_specs;
    std::wstring m_exePath;
    size_t m_index = 0;
};

class RootParcelZipCommand final : public IExplorerCommand {
public:
    RootParcelZipCommand() { g_dllRefCount.fetch_add(1); }
    ~RootParcelZipCommand() { g_dllRefCount.fetch_sub(1); }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == __uuidof(IExplorerCommand)) {
            *ppv = static_cast<IExplorerCommand*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return m_ref.fetch_add(1) + 1; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = m_ref.fetch_sub(1) - 1;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE GetTitle(IShellItemArray*, LPWSTR* ppszName) override {
        return AllocCoTaskMemString(L"ParcelZip", ppszName);
    }
    HRESULT STDMETHODCALLTYPE GetIcon(IShellItemArray*, LPWSTR* ppszIcon) override {
        if (!ppszIcon) return E_POINTER;
        *ppszIcon = nullptr;
        try {
            auto prefs = parcelzip::shell::LoadShellPreferences(g_hModule);
            if (prefs.appExecutablePath.empty()) {
                return E_NOTIMPL;
            }
            return AllocCoTaskMemString(prefs.appExecutablePath + L",0", ppszIcon);
        } catch (const std::bad_alloc&) {
            return E_OUTOFMEMORY;
        } catch (...) {
            return E_FAIL;
        }
    }
    HRESULT STDMETHODCALLTYPE GetToolTip(IShellItemArray*, LPWSTR* ppszInfotip) override {
        if (!ppszInfotip) return E_POINTER;
        *ppszInfotip = nullptr;
        return E_NOTIMPL;
    }
    HRESULT STDMETHODCALLTYPE GetCanonicalName(GUID* pguidCommandName) override {
        if (!pguidCommandName) return E_POINTER;
        *pguidCommandName = CLSID_ParcelZipExplorerCommand;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE GetState(IShellItemArray* psiItemArray, BOOL fOkToBeSlow, EXPCMDSTATE* pCmdState) override {
        if (!pCmdState) return E_POINTER;
        try {
            // Resolving SIGDN_FILESYSPATH for a huge selection (or items on slow network shares) can stall the
            // Explorer UI thread. Ask Explorer to retry on a background thread with fOkToBeSlow = TRUE instead.
            DWORD count = 0;
            if (psiItemArray && SUCCEEDED(psiItemArray->GetCount(&count)) && !fOkToBeSlow && count > kFastStateMaxItems) {
                *pCmdState = ECS_ENABLED;
                return E_PENDING;
            }
            auto paths = ExtractPathsFromItemArray(psiItemArray);
            const bool empty = paths.empty();
            // Cache selection for EnumSubCommands (which may run on another thread than a slow GetState).
            {
                parcelzip::shell::SrwExclusiveGuard guard(m_pathsLock);
                m_lastPaths = std::move(paths);
            }
            *pCmdState = empty ? ECS_HIDDEN : ECS_ENABLED;
            return S_OK;
        } catch (const std::bad_alloc&) {
            *pCmdState = ECS_HIDDEN;
            return E_OUTOFMEMORY;
        } catch (...) {
            *pCmdState = ECS_HIDDEN;
            return E_FAIL;
        }
    }
    HRESULT STDMETHODCALLTYPE Invoke(IShellItemArray*, IBindCtx*) override { return S_OK; }
    HRESULT STDMETHODCALLTYPE GetFlags(EXPCMDFLAGS* pFlags) override {
        if (!pFlags) return E_POINTER;
        *pFlags = ECF_HASSUBCOMMANDS;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE EnumSubCommands(IEnumExplorerCommand** ppEnum) override {
        if (!ppEnum) return E_POINTER;
        *ppEnum = nullptr;
        try {
            // Modern (IExplorerCommand) menu is always the submenu layout; prefs "menuStyle" is classic-only.
            auto prefs = parcelzip::shell::LoadShellPreferences(g_hModule);
            auto langCode = parcelzip::shell::ResolveLanguageCode(prefs.language);
            const auto& str = parcelzip::l10n::ForLanguage(langCode);

            std::vector<std::wstring> lastPaths;
            {
                parcelzip::shell::SrwSharedGuard guard(m_pathsLock);
                lastPaths = m_lastPaths;
            }

            std::vector<std::wstring> archiveCandidates;
            bool disguised = false;
            int probes = 0;

            for (const auto& p : lastPaths) {
                DWORD attrs = GetFileAttributesW(p.c_str());
                if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) continue;

                if (parcelzip::shell::IsKnownArchivePath(p)) {
                    archiveCandidates.push_back(p);
                } else if (prefs.detectDisguised && probes < 5) {
                    ++probes;
                    if (parcelzip::shell::QuickDetectDisguisedArchive(p)) {
                        archiveCandidates.push_back(p);
                        disguised = true;
                    }
                }
            }

            auto primaryArchives = parcelzip::shell::PrimaryVolumes(archiveCandidates);
            std::vector<SubCommandSpec> specs;

            if (!primaryArchives.empty()) {
                if (disguised) {
                    specs.push_back({ str.open_disguised, "open", primaryArchives, {} });
                    specs.push_back({ str.smart_extract_disguised, "smart_extract", primaryArchives, {} });
                    specs.push_back({ str.repair_disguised, "repair_archive", primaryArchives, {} });
                    specs.push_back({ str.test_disguised, "test_integrity", primaryArchives, {} });
                } else {
                    specs.push_back({ str.open, "open", primaryArchives, {} });
                    specs.push_back({ str.smart_extract, "smart_extract", primaryArchives, {} });
                    specs.push_back({ str.extract_here, "extract_here", primaryArchives, {} });
                    specs.push_back({ str.extract_to_folder, "extract_to_folder", primaryArchives, {} });
                    specs.push_back({ str.extract_to_custom, "extract_to_custom", primaryArchives, {} });
                    specs.push_back({ str.test_integrity, "test_integrity", primaryArchives, {} });
                    specs.push_back({ str.repair_archive, "repair_archive", primaryArchives, {} });
                }
            }

            if (disguised || archiveCandidates.size() < lastPaths.size()) {
                if (!specs.empty()) specs.push_back({ {}, {}, {}, {} }); // separator
                specs.push_back({ str.compress_zip, "compress_zip", lastPaths, {} });
                specs.push_back({ str.compress_7z, "compress_7z", lastPaths, {} });
                specs.push_back({ str.compress_store_zip, "compress_store_zip", lastPaths, {} });
                specs.push_back({ str.add_to_archive, "add_to_archive", lastPaths, {} });
            }

            *ppEnum = new CommandEnumerator(std::move(specs), prefs.appExecutablePath);
            return S_OK;
        } catch (...) {
            return E_FAIL;
        }
    }

private:
    // Above this many selected items GetState defers to Explorer's background pass (E_PENDING).
    static constexpr DWORD kFastStateMaxItems = 256;

    std::atomic<ULONG> m_ref{ 1 };
    SRWLOCK m_pathsLock = SRWLOCK_INIT;
    std::vector<std::wstring> m_lastPaths;
};

class ClassFactory final : public IClassFactory {
public:
    ClassFactory() { g_dllRefCount.fetch_add(1); }
    ~ClassFactory() { g_dllRefCount.fetch_sub(1); }

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IClassFactory) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return m_ref.fetch_add(1) + 1; }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG r = m_ref.fetch_sub(1) - 1;
        if (r == 0) delete this;
        return r;
    }

    HRESULT STDMETHODCALLTYPE CreateInstance(IUnknown* pUnkOuter, REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (pUnkOuter) return CLASS_E_NOAGGREGATION;
        try {
            auto* cmd = new RootParcelZipCommand();
            HRESULT hr = cmd->QueryInterface(riid, ppv);
            cmd->Release();
            return hr;
        } catch (const std::bad_alloc&) {
            return E_OUTOFMEMORY;
        } catch (...) {
            return E_FAIL;
        }
    }
    HRESULT STDMETHODCALLTYPE LockServer(BOOL fLock) override {
        if (fLock) g_dllRefCount.fetch_add(1);
        else g_dllRefCount.fetch_sub(1);
        return S_OK;
    }

private:
    std::atomic<ULONG> m_ref{ 1 };
};

} // namespace

BOOL APIENTRY DllMain(HMODULE hModule, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_hModule = hModule;
        DisableThreadLibraryCalls(hModule);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv) {
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (rclsid != CLSID_ParcelZipExplorerCommand) return CLASS_E_CLASSNOTAVAILABLE;
    try {
        auto* factory = new ClassFactory();
        HRESULT hr = factory->QueryInterface(riid, ppv);
        factory->Release();
        return hr;
    } catch (const std::bad_alloc&) {
        return E_OUTOFMEMORY;
    } catch (...) {
        return E_FAIL;
    }
}

STDAPI DllCanUnloadNow() {
    return g_dllRefCount.load() == 0 ? S_OK : S_FALSE;
}
