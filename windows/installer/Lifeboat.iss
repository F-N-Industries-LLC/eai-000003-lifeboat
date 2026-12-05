; Lifeboat for Windows: the installer (Inno Setup 6).
;
;   iscc /DAppVersion=1.0.0 /DArch=x64   installer\Lifeboat.iss
;   iscc /DAppVersion=1.0.0 /DArch=arm64 installer\Lifeboat.iss
;
; It installs for the current user only and never asks for administrator rights: the two
; executables go to %LOCALAPPDATA%\Programs\Lifeboat, and everything Lifeboat writes into Windows
; (its registration as a browser, the pairing host for each Chromium browser) is under
; HKEY_CURRENT_USER. The app writes and removes those entries itself (Lifeboat.exe --register and
; --unregister), so that the installer and the app can never disagree about them.
;
; Your data (%LOCALAPPDATA%\Lifeboat) is not touched by installing, updating or uninstalling.

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef Arch
  #define Arch "x64"
#endif
#ifndef SourceDir
  ; Where "dotnet publish src\Lifeboat.App -p:PublishProfile=win-<arch>" puts Lifeboat.exe and lifeboat-host.exe.
  #define SourceDir "..\publish\win-" + Arch
#endif

[Setup]
AppId={{6F0B8E0C-4C39-4B4F-9A55-2D8E7C1B5A41}
AppName=Lifeboat
AppVersion={#AppVersion}
AppVerName=Lifeboat {#AppVersion}
AppPublisher=Lifeboat
VersionInfoVersion={#AppVersion}
VersionInfoDescription=Lifeboat Setup
; Per user, no administrator rights, and no way to ask for them.
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Lifeboat
DisableDirPage=yes
DisableProgramGroupPage=yes
DefaultGroupName=Lifeboat
UninstallDisplayName=Lifeboat
UninstallDisplayIcon={app}\Lifeboat.exe
SetupIconFile=..\src\Lifeboat.App\Assets\Lifeboat.ico
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
OutputDir=Output
OutputBaseFilename=Lifeboat-{#AppVersion}-{#Arch}-setup
; Windows 10 version 1809 or later.
MinVersion=10.0.17763
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
; Lifeboat is asked to stop by itself before files are replaced (see PrepareToInstall below).
CloseApplications=no
; Default apps and the Start menu's browser list are told that something changed.
ChangesAssociations=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; Flags: unchecked

[Files]
Source: "{#SourceDir}\Lifeboat.exe"; DestDir: "{app}"; Flags: ignoreversion
; The native messaging host. Browsers start it from this folder: its path is written into each browser's manifest.
Source: "{#SourceDir}\lifeboat-host.exe"; DestDir: "{app}"; Flags: ignoreversion
; WPF's C++/CLI assemblies and the loader they need. Windows loads these only from files of their own,
; never from inside Lifeboat.exe, so they are published and installed beside it.
Source: "{#SourceDir}\DirectWriteForwarder.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\System.Printing.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\ijwhost.dll"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Lifeboat"; Filename: "{app}\Lifeboat.exe"
Name: "{userdesktop}\Lifeboat"; Filename: "{app}\Lifeboat.exe"; Tasks: desktopicon

[Run]
; Lists Lifeboat in Settings > Default apps and lets the browser extension find the pairing host.
; It does not make Lifeboat the default browser: Windows leaves that choice to you, in Settings.
Filename: "{app}\Lifeboat.exe"; Parameters: "--register"; StatusMsg: "Registering Lifeboat with Windows..."; Flags: runhidden waituntilterminated
Filename: "{app}\Lifeboat.exe"; Description: "Start Lifeboat"; Flags: nowait postinstall skipifsilent

[UninstallRun]
; Stop the running app, then take every registration away again (including start at sign-in).
Filename: "{app}\Lifeboat.exe"; Parameters: "--quit"; RunOnceId: "LifeboatQuit"; Flags: runhidden waituntilterminated
Filename: "{app}\Lifeboat.exe"; Parameters: "--unregister"; RunOnceId: "LifeboatUnregister"; Flags: runhidden waituntilterminated

[UninstallDelete]
; The native messaging manifest the app wrote beside the host, should --unregister not have removed it.
Type: files; Name: "{app}\com.lifeboat.host.json"
Type: dirifempty; Name: "{app}"

[Messages]
FinishedLabel=Lifeboat is installed. It lives in the notification area, next to the clock.%n%nTo let Lifeboat catch links from other apps, choose it as your default browser in Windows Settings. Lifeboat's settings have a button that opens the right page; Windows does not let an app make that choice for you.
FinishedLabelNoIcons=Lifeboat is installed. It lives in the notification area, next to the clock.%n%nTo let Lifeboat catch links from other apps, choose it as your default browser in Windows Settings. Lifeboat's settings have a button that opens the right page; Windows does not let an app make that choice for you.

[Code]
// An update replaces Lifeboat.exe, which cannot be done while it runs. Ask the running app to stop
// and wait until it has: every change it holds is already on disk.
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Exe: String;
  ExitCode: Integer;
begin
  Result := '';
  Exe := ExpandConstant('{app}\Lifeboat.exe');
  if FileExists(Exe) then
  begin
    if Exec(Exe, '--quit', '', SW_HIDE, ewWaitUntilTerminated, ExitCode) and (ExitCode <> 0) then
      Result := 'Lifeboat is still running and did not stop when asked. Quit Lifeboat from its icon in the notification area, then run Setup again.';
  end;
end;
