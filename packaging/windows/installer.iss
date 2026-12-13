; =============================================================================
; installer.iss — the Windows app's installer (Inno Setup 6)
; =============================================================================
; After packaging\windows\make-zip.ps1 (it needs windows-receiver\build-release):
;   "C:\Program Files (x86)\Inno Setup 6\ISCC.exe" /DAppVersion=1.1.4 packaging\windows\installer.iss
; → dist\ExternalDisplay-<version>-Setup.exe: for this Windows user, without
; an administrator (under %LOCALAPPDATA%\Programs: the app keeps its settings and
; pairings next to itself, and a newer version installed over it keeps them),
; with a Start menu entry, a desktop icon if wanted, and Apps → Uninstall.
; Not signed: Windows says "Windows protected your PC" once (More info → Run
; anyway; docs/INSTALL.md).
; =============================================================================
#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif

[Setup]
AppId={{F5190C42-3191-45A8-8F7C-096B4CC1E6A2}
AppName=External Display
AppVersion={#AppVersion}
AppVerName=External Display {#AppVersion}
DefaultDirName={localappdata}\Programs\External Display
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
OutputDir=..\..\dist
OutputBaseFilename=ExternalDisplay-{#AppVersion}-Setup
UninstallDisplayIcon={app}\ExternalDisplayReceiver.exe
; The Setup's own icon: the app's (packaging/icon/make-icons.sh)
SetupIconFile=..\..\windows-receiver\res\ExternalDisplay.ico
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Tasks]
Name: "desktopicon"; Description: "A &desktop icon"

[Files]
Source: "..\..\windows-receiver\build-release\ExternalDisplayReceiver.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\docs\INSTALL.md"; DestDir: "{app}"; DestName: "Read me first.txt"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\External Display"; Filename: "{app}\ExternalDisplayReceiver.exe"
Name: "{autodesktop}\External Display"; Filename: "{app}\ExternalDisplayReceiver.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ExternalDisplayReceiver.exe"; Description: "Start External Display now"; Flags: nowait postinstall skipifsilent
