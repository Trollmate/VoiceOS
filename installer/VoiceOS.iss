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
;    /DAppVersion=1.2.3 stamp a version other than the default
;
;  No speech model and no CUDA libraries are bundled: the app downloads the
;  model that suits the PC, and on NVIDIA PCs the CUDA build of whisper.cpp,
;  from their official sources. That keeps the installer, and every update,
;  small, and it never redistributes NVIDIA's DLLs. The same goes for the
;  voice: voiceos-speak.exe ships here, its Kokoro model is downloaded on
;  request.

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

;  whisper.cpp CPU binaries (tools\setup.ps1 -Cpu). Kept in runtime\ beside the
;  executable, which is where WhisperServer.RuntimeDirectory looks for them.
;  CUDA files are excluded even if a developer's runtime\ holds them.
Source: "{#RuntimeDir}\*.exe"; DestDir: "{app}\runtime"; Excludes: "voiceos-speak.exe"; Flags: ignoreversion
Source: "{#RuntimeDir}\*.dll"; DestDir: "{app}\runtime"; Excludes: "cublas*,cudart*,nvrtc*,nvblas*,ggml-cuda.dll"; Flags: ignoreversion

;  The voice that reads AI replies aloud (Rust, built by the release workflow
;  and copied into runtime\ first). Found the same way as whisper-server.exe.
;  Its path ends up in Claude Code's settings once connected, so it must not
;  move between versions. Skipped, not fatal, in a local build made without it.
Source: "{#RuntimeDir}\voiceos-speak.exe"; DestDir: "{app}\runtime"; Flags: ignoreversion skipifsourcedoesntexist

Source: "..\README.md"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "..\THIRD-PARTY-NOTICES.md"; DestDir: "{app}"; Flags: ignoreversion

[InstallDelete]
;  An older install shipped the CUDA build here. Mixing its DLLs with the new
;  binaries would load mismatched libraries, so the old ones go first. A model
;  left in runtime\ by such an install is kept and still found.
Type: files; Name: "{app}\runtime\*.dll"
Type: files; Name: "{app}\runtime\*.exe"
Type: filesandordirs; Name: "{app}\tools"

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
;  The in-app updater runs setup silently after quitting; this brings it back.
Filename: "{app}\{#AppExeName}"; Flags: nowait skipifnotsilent

[Code]
const
  RunKey = 'Software\Microsoft\Windows\CurrentVersion\Run';
  ApprovalKey = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

{  whisper-server and voiceos-speak are child processes with no window, so
   CloseApplications does not see them. If one is still holding its files the
   install fails on a locked file, so both are stopped first. The voice also
   ends by itself once the app is gone; this covers the moment in between. }
procedure StopWhisperServer;
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM whisper-server.exe',
       '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM voiceos-speak.exe',
       '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

{  A connected Claude Code would otherwise keep calling a program that is no
   longer there after every reply. Removes only VoiceOS's own entry from its
   settings, and does nothing if it was never connected. }
procedure DisconnectClaudeCode;
var
  ResultCode: Integer;
  Speak: String;
begin
  Speak := ExpandConstant('{app}\runtime\voiceos-speak.exe');
  if FileExists(Speak) then
    Exec(Speak, 'disconnect-claude', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  {  The updater quits the app before starting setup, but it may still be
     shutting down; AppMutex already made an interactive user close it. }
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM VoiceOS.exe',
       '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  StopWhisperServer;
  Result := '';
end;

{  Uninstall leaves nothing behind that would start the app or point at it. The
   startup entry is removed whether the installer wrote it or the app did. }
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    StopWhisperServer;
    DisconnectClaudeCode;
  end;

  if CurUninstallStep = usPostUninstall then
  begin
    RegDeleteValue(HKEY_CURRENT_USER, RunKey, '{#AppName}');
    RegDeleteValue(HKEY_CURRENT_USER, ApprovalKey, '{#AppName}');

    if DirExists(ExpandConstant('{userappdata}\VoiceOS')) or DirExists(ExpandConstant('{localappdata}\VoiceOS')) then
      if MsgBox('Remove your VoiceOS settings, dictation history and downloaded models as well?',
                mbConfirmation, MB_YESNO) = IDYES then
      begin
        DelTree(ExpandConstant('{userappdata}\VoiceOS'), True, True, True);
        DelTree(ExpandConstant('{localappdata}\VoiceOS'), True, True, True);
      end;
  end;
end;
