; Inno Setup script for VoiceOS on Windows.
;
; Produces a single .exe you can hand to anyone. It installs for the current
; user only, into %LOCALAPPDATA%, which means no administrator prompt and no
; chance of one person's install disturbing another's.
;
; Build it with:  iscc voiceos.iss
; Or use build.ps1, which compiles the program and stages the files first.

#define AppName "VoiceOS"
#define AppVersion "0.1.0"
#define AppPublisher "VoiceOS"
#define AppExe "voiceos-win.exe"

[Setup]
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
; A stable identifier. Changing it makes Windows treat the next build as a
; different program and leaves the old one installed alongside.
AppId={{8E4B1C2A-7F3D-4A56-9B21-0C5D7E9A1B34}
DefaultDirName={localappdata}\Programs\VoiceOS
DefaultGroupName=VoiceOS
DisableProgramGroupPage=yes
OutputBaseFilename=VoiceOS-Setup-{#AppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; Per-user, so no administrator prompt appears.
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayIcon={app}\{#AppExe}

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Shortcuts:"
Name: "startup"; Description: "Start VoiceOS when I sign in"; GroupDescription: "Startup:"; Flags: unchecked

[Files]
; The program itself.
Source: "stage\{#AppExe}"; DestDir: "{app}"; Flags: ignoreversion
; whisper.cpp, which does the actual transcribing. Staged beside the program so
; it is found without any configuration.
Source: "stage\whisper-cli.exe"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
Source: "stage\*.dll"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist
; No speech models are shipped. They are downloaded from inside the program, on
; its Models page, which is where a first run sends you.
Source: "..\..\win\README.md"; DestDir: "{app}"; DestName: "README.md"; Flags: ignoreversion isreadme

[Icons]
Name: "{group}\VoiceOS"; Filename: "{app}\{#AppExe}"
Name: "{userdesktop}\VoiceOS"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon
Name: "{userstartup}\VoiceOS"; Filename: "{app}\{#AppExe}"; Tasks: startup

[Run]
Filename: "{app}\{#AppExe}"; Description: "Start VoiceOS"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; The program is removed, but downloaded models and settings are left alone:
; they are large, they are the user's, and reinstalling should not mean waiting
; for another download. Delete %APPDATA%\VoiceOS by hand to remove them.
Type: dirifempty; Name: "{app}"
