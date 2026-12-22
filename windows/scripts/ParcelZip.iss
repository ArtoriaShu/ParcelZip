#define MyAppName "ParcelZip"
#ifndef MyAppVersion
  #define MyAppVersion "1.7.1"
#endif
#define MyAppPublisher "ParcelZip"
#define MyAppURL "https://github.com/ArtoriaShu/ParcelZip"
#define MyAppExeName "ParcelZip.exe"
#ifndef SourceDir
  #define SourceDir "..\dist\publish-selfcontained-x64"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist\release"
#endif

[Setup]
AppId={{7E4D9C2A-3B1F-4A85-9C6D-1E2F3A4B5C6D}
AppMutex=Local\ParcelZip.SingleInstance.Mutex.v1
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir={#OutputDir}
OutputBaseFilename=ParcelZip-{#MyAppVersion}-windows-x64-setup
SetupIconFile=..\ParcelZip.App\Assets\AppIcon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Windows 10 2004 (build 19041) is the oldest build we test against: WebView2 Evergreen, Win32 long paths,
; GetSystemMetricsForDpi / PerMonitorV2 and the sparse-package Explorer menu all assume it.
MinVersion=10.0.19041
; Per-user by default (no UAC). Choosing "Install for all users" in the privileges dialog installs into
; Program Files, but Explorer menu / file-association / sparse-package registrations are always per-user (HKCU):
; uninstall's --uninstall-cleanup can only remove them for the account that runs the uninstaller. Other accounts
; that used ParcelZip keep inert verbs until they open Settings → Explorer integration and disable it, or run
; "ParcelZip.exe --uninstall-cleanup" themselves before the uninstall.

[Languages]
Name: "chinesesimplified"; MessagesFile: "Languages\ChineseSimplified.isl"
Name: "chinesetraditional"; MessagesFile: "Languages\ChineseTraditional.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Upgrades: drop runtime assemblies / native DLLs from the previous version before copying the new set, so a
; renamed or removed dependency can never be loaded side by side with the new build. Every one of them is
; re-installed from [Files]. Locked files (rare: the app is closed via AppMutex) are replaced by [Files] with
; restartreplace. The Explorer extension lives under {app}\ShellExt and is intentionally NOT touched here,
; because explorer.exe keeps it loaded.
; Guarded by IsExistingParcelZipInstall so choosing an unrelated existing folder can never lose foreign DLLs.
Type: files; Name: "{app}\*.dll"; Check: IsExistingParcelZipInstall
Type: files; Name: "{app}\*.deps.json"; Check: IsExistingParcelZipInstall
Type: files; Name: "{app}\*.runtimeconfig.json"; Check: IsExistingParcelZipInstall
; Stale WebUI scripts/styles from older versions must not linger next to the new bundle.
Type: filesandordirs; Name: "{app}\WebUI"; Check: IsExistingParcelZipInstall

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs restartreplace uninsrestartdelete

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; Removes the current user's Explorer menu, sparse package, file associations, caches and WebView2 profile.
Filename: "{app}\{#MyAppExeName}"; Parameters: "--uninstall-cleanup"; Flags: runhidden waituntilterminated skipifdoesntexist; RunOnceId: "ParcelZipUninstallCleanup"

[UninstallDelete]
; Created at runtime (sparse-package logos copied next to the exe by ShellIntegrationService), so the uninstaller
; does not know about them from [Files].
Type: files; Name: "{app}\Assets\Square44x44Logo.png"
Type: files; Name: "{app}\Assets\Square150x150Logo.png"
Type: files; Name: "{app}\Assets\StoreLogo.png"
Type: dirifempty; Name: "{app}\Assets"
Type: dirifempty; Name: "{app}"

[CustomMessages]
english.WebView2Missing=ParcelZip needs the Microsoft Edge WebView2 Runtime to display its window, but it was not found on this PC.%n%nYes: open Microsoft's official WebView2 download page and continue setup.%nNo: continue setup without it (install the runtime later).%nCancel: exit setup.
chinesesimplified.WebView2Missing=ParcelZip 需要 Microsoft Edge WebView2 运行时来显示界面，但在此电脑上未检测到。%n%n是：打开微软官方 WebView2 下载页面并继续安装。%n否：暂不安装运行时，继续安装（之后再安装）。%n取消：退出安装程序。
chinesetraditional.WebView2Missing=ParcelZip 需要 Microsoft Edge WebView2 執行階段來顯示介面，但在此電腦上未偵測到。%n%n是：開啟微軟官方 WebView2 下載頁面並繼續安裝。%n否：暫不安裝執行階段，繼續安裝（之後再安裝）。%n取消：結束安裝程式。
japanese.WebView2Missing=ParcelZip の画面表示には Microsoft Edge WebView2 ランタイムが必要ですが、この PC では見つかりませんでした。%n%nはい: Microsoft 公式の WebView2 ダウンロード ページを開いてセットアップを続行します。%nいいえ: ランタイムなしでセットアップを続行します (後でインストール)。%nキャンセル: セットアップを終了します。
korean.WebView2Missing=ParcelZip 화면을 표시하려면 Microsoft Edge WebView2 런타임이 필요하지만 이 PC에서 찾을 수 없습니다.%n%n예: Microsoft 공식 WebView2 다운로드 페이지를 열고 설치를 계속합니다.%n아니요: 런타임 없이 설치를 계속합니다(나중에 설치).%n취소: 설치를 종료합니다.
german.WebView2Missing=ParcelZip benötigt die Microsoft Edge WebView2 Runtime zur Anzeige seines Fensters, sie wurde auf diesem PC jedoch nicht gefunden.%n%nJa: Die offizielle WebView2-Downloadseite von Microsoft öffnen und die Installation fortsetzen.%nNein: Ohne Runtime fortfahren (später installieren).%nAbbrechen: Setup beenden.
french.WebView2Missing=ParcelZip a besoin du runtime Microsoft Edge WebView2 pour afficher sa fenêtre, mais il est introuvable sur ce PC.%n%nOui : ouvrir la page de téléchargement officielle WebView2 de Microsoft et poursuivre l'installation.%nNon : poursuivre sans le runtime (à installer plus tard).%nAnnuler : quitter l'installation.
spanish.WebView2Missing=ParcelZip necesita Microsoft Edge WebView2 Runtime para mostrar su ventana, pero no se encontró en este equipo.%n%nSí: abrir la página oficial de descarga de WebView2 de Microsoft y continuar la instalación.%nNo: continuar sin el runtime (instalarlo más tarde).%nCancelar: salir de la instalación.

[Code]
const
  WebView2ClientKey = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';
  WebView2DownloadUrl = 'https://developer.microsoft.com/microsoft-edge/webview2/';

{ Only clean up a folder that really holds a previous ParcelZip (upgrade), never an arbitrary chosen directory. }
function IsExistingParcelZipInstall: Boolean;
begin
  Result := FileExists(ExpandConstant('{app}\{#MyAppExeName}'));
end;

{ True when the given key holds a real Evergreen WebView2 version in "pv" (not empty, not 0.0.0.0). }
function HasWebView2Version(RootKey: Integer; SubKey: String): Boolean;
var
  Version: String;
begin
  Result := RegQueryStringValue(RootKey, SubKey, 'pv', Version)
    and (Trim(Version) <> '') and (Trim(Version) <> '0.0.0.0');
end;

{ Per-machine installs register under WOW6432Node on 64-bit Windows (32-bit EdgeUpdate); per-user installs under HKCU.
  Both views of HKLM are probed so neither registry redirection mode can hide an existing runtime. }
function IsWebView2RuntimeInstalled: Boolean;
begin
  Result :=
    HasWebView2Version(HKLM32, 'SOFTWARE\' + WebView2ClientKey) or
    HasWebView2Version(HKLM64, 'SOFTWARE\WOW6432Node\' + WebView2ClientKey) or
    HasWebView2Version(HKLM64, 'SOFTWARE\' + WebView2ClientKey) or
    HasWebView2Version(HKCU, 'SOFTWARE\' + WebView2ClientKey) or
    HasWebView2Version(HKCU, 'SOFTWARE\WOW6432Node\' + WebView2ClientKey);
end;

function InitializeSetup: Boolean;
var
  Answer, ErrorCode: Integer;
begin
  Result := True;
  if IsWebView2RuntimeInstalled then Exit;
  { Never block: offline / managed installs may deploy the runtime separately. Silent installs continue (IDNO). }
  Answer := SuppressibleMsgBox(CustomMessage('WebView2Missing'), mbConfirmation, MB_YESNOCANCEL, IDNO);
  if Answer = IDYES then
    ShellExec('open', WebView2DownloadUrl, '', '', SW_SHOWNORMAL, ewNoWait, ErrorCode)
  else if Answer = IDCANCEL then
    Result := False;
end;
