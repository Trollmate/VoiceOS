;  VoiceOS installer (Inno Setup 6).
;
;  Build it with tools\build-installer.ps1, which publishes a self-contained
;  copy of the app first - the point of that being that the installed result
;  needs no .NET runtime on the machine, so it behaves like any other Windows
;  application rather than something with a prerequisite.
;
;  Needs Inno Setup 6.3 or later, for ArchitecturesAllowed=x64compatible.
;
;  Compile options (pass with ISCC /D):
;    /DExcludeModel     leave the ~1.6 GB speech model out of the installer
;    /DAppVersion=1.2.3 stamp a version other than the default

#define AppName        "VoiceOS"
#define AppPublisher   "Trollmate"
#define AppExeName     "VoiceOS.exe"

#ifndef AppVersion
  #define AppVersion   "1.0.0"
#endif

;  Where build-installer.ps1 stages the published application, and where the
;  whisper binaries and model live in the source tree.
#ifndef StageDir
  #define StageDir     "..\build\installer-stage"
#endif
#ifndef RuntimeDir
  #define RuntimeDir   "..\runtime"
#endif

[Setup]
;  Identifies the application to Windows for upgrades and for the entry in
;  Settings > Apps. Never change it, or an upgrade installs alongside itself.
AppId={{A7F3C21B-6D48-4E9A-B15C-2F0E8D3A9C74}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
VersionInfoVersion={#AppVersion}

;  Per-user by default, so installing needs no administrator and the app can
;  write its own startup entry afterwards. {autopf} follows that choice:
;  Local\Programs for a user install, Program Files for an elevated one.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes

;  The app is win-x64 and the whisper runtime is native, so there is no 32-bit
;  story to tell.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

;  Makes Windows show it as a proper installed application: an icon in
;  Settings > Apps, a publisher, a size, and an uninstaller.
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExeName}
SetupIconFile=..\src\VoiceOS\Assets\tray.ico
WizardStyle=modern
DisableWelcomePage=no
Compression=lzma2/max
SolidCompression=no
OutputDir=..\build
OutputBaseFilename={#AppName}-{#AppVersion}-setup

;  The running app holds this; Inno offers to close it rather than failing to
;  overwrite files that are in use.
AppMutex=Global\VoiceOS.SingleInstance
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a &desktop shortcut"; GroupDescription: "Shortcuts:"; Flags: unchecked
Name: "startupentry"; Description: "Start {#AppName} when Windows starts"; GroupDescription: "Startup:"

[Files]
;  The published application. Self-contained, so this includes the runtime.
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

;  whisper.cpp binaries. Kept in runtime\ beside the executable, which is where
;  WhisperServer.RuntimeDirectory looks for them.
Source: "{#RuntimeDir}\*.exe"; DestDir: "{app}\runtime"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#RuntimeDir}\*.dll"; DestDir: "{app}\runtime"; Flags: ignoreversion skipifsourcedoesntexist

;  The speech model. Already dense binary, so compressing it only costs build
;  time. Omit it with /DExcludeModel and fetch it later with tools\setup.ps1.
#ifndef ExcludeModel
Source: "{#RuntimeDir}\*.bin"; DestDir: "{app}\runtime"; Flags: ignoreversion nocompression skipifsourcedoesntexist
#endif

;  So a model can still be downloaded after installing.
Source: "..\tools\setup.ps1"; DestDir: "{app}\tools"; Flags: ignoreversion skipifsourcedoesntexist
Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist

[Icons]
;  AppUserModelID keeps the taskbar button, the pinned shortcut and the running
;  window as one thing rather than three.
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; AppUserModelID: "{#AppPublisher}.{#AppName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; AppUserModelID: "{#AppPublisher}.{#AppName}"; Tasks: desktopicon

[Registry]
;  The same value the in-app "Start with Windows" checkbox writes, so the two
;  agree instead of fighting.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "{#AppName}"; ValueData: """{app}\{#AppExeName}"""; Flags: uninsdeletevalue; Tasks: startupentry

[Run]
Filename: "{app}\{#AppExeName}"; Description: "Start {#AppName} now"; Flags: nowait postinstall skipifsilent

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  ApprovalKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

{  whisper-server is a child process with no window, so CloseApplications does
   not see it. If it is still holding the runtime DLLs the install fails on a
   locked file, so it is stopped first. }
procedure StopWhisperServer;
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM whisper-server.exe',
       '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  StopWhisperServer;
  Result := '';
end;

{  A model is what makes the app usable; without one it installs fine and then
   cannot transcribe, so say so plainly rather than leaving it to be discovered. }
procedure CurStepChanged(CurStep: TSetupStep);
var
  Models: TFindRec;
begin
  if CurStep = ssPostInstall then
  begin
    if not FindFirst(ExpandConstant('{app}\runtime\*.bin'), Models) then
      MsgBox('VoiceOS is installed, but no speech model was included.' + #13#10#13#10 +
             'Run tools\setup.ps1 from the installation folder to download one, ' +
             'or pick a model under Settings in the dashboard.',
             mbInformation, MB_OK)
    else
      FindClose(Models);
  end;
end;

{  Uninstall leaves nothing behind that would start the app or point at it. The
   startup entry is removed whether the installer wrote it or the app did. }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    StopWhisperServer;

  if CurUninstallStep = usPostUninstall then
  begin
    RegDeleteValue(HKEY_CURRENT_USER, RunKey, '{#AppName}');
    RegDeleteValue(HKEY_CURRENT_USER, ApprovalKey, '{#AppName}');

    if DirExists(ExpandConstant('{userappdata}\VoiceOS')) then
      if MsgBox('Remove your VoiceOS settings and dictation history as well?',
                mbConfirmation, MB_YESNO) = IDYES then
        DelTree(ExpandConstant('{userappdata}\VoiceOS'), True, True, True);
  end;
end;
