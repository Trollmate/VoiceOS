; NSIS installer for VoiceOS.
;
; This one is here because it can be built from macOS or Linux as well as from
; Windows -- makensis is a cross-platform program, and Inno Setup is not. The
; Inno script beside it produces a slightly more polished installer if you are
; building on Windows anyway; the two are interchangeable.
;
; Build:  makensis voiceos.nsi
; Input:  stage\voiceos-win.exe   (plus anything else in stage\)
; Output: Output\VoiceOS-Setup.exe

Unicode true
Name "VoiceOS"
OutFile "Output\VoiceOS-Setup.exe"

; Per-user, into the user's own program folder. No administrator prompt, and one
; person's installation cannot disturb another's.
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\VoiceOS"
InstallDirRegKey HKCU "Software\VoiceOS" "InstallDir"

; LZMA crashes this build of makensis on a binary this size; zlib is a few
; megabytes larger and always works.
SetCompressor /SOLID zlib
ShowInstDetails show
ShowUninstDetails show

!include "MUI2.nsh"

!define MUI_ABORTWARNING
!define MUI_FINISHPAGE_RUN "$INSTDIR\voiceos-win.exe"
!define MUI_FINISHPAGE_RUN_TEXT "Start VoiceOS"
!define MUI_FINISHPAGE_SHOWREADME "$INSTDIR\README.md"
!define MUI_FINISHPAGE_SHOWREADME_TEXT "Read how to set it up"

!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"

Section "VoiceOS" SecMain
    SectionIn RO
    SetOutPath "$INSTDIR"

    File "stage\voiceos-win.exe"
    File "stage\README.md"
    ; whisper-cli.exe and any DLLs beside it, when they were staged. Without
    ; them the program still installs and opens; its Models page says the engine
    ; is missing and offers to find it.
    File /nonfatal "stage\whisper-cli.exe"
    File /nonfatal "stage\*.dll"

    CreateDirectory "$SMPROGRAMS\VoiceOS"
    CreateShortcut "$SMPROGRAMS\VoiceOS\VoiceOS.lnk" "$INSTDIR\voiceos-win.exe"
    CreateShortcut "$DESKTOP\VoiceOS.lnk" "$INSTDIR\voiceos-win.exe"

    WriteRegStr HKCU "Software\VoiceOS" "InstallDir" "$INSTDIR"

    ; So it appears in Settings, Apps, and can be removed like anything else.
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "DisplayName" "VoiceOS"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "DisplayIcon" "$INSTDIR\voiceos-win.exe"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "DisplayVersion" "0.1.0"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "Publisher" "VoiceOS"
    WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "UninstallString" "$INSTDIR\Uninstall.exe"
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "NoModify" 1
    WriteRegDWORD HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS" \
        "NoRepair" 1

    WriteUninstaller "$INSTDIR\Uninstall.exe"
SectionEnd

Section /o "Start VoiceOS when I sign in" SecStartup
    CreateShortcut "$SMSTARTUP\VoiceOS.lnk" "$INSTDIR\voiceos-win.exe"
SectionEnd

Section "Uninstall"
    Delete "$INSTDIR\voiceos-win.exe"
    Delete "$INSTDIR\whisper-cli.exe"
    Delete "$INSTDIR\README.md"
    Delete "$INSTDIR\*.dll"
    Delete "$INSTDIR\Uninstall.exe"
    RMDir "$INSTDIR"

    Delete "$SMPROGRAMS\VoiceOS\VoiceOS.lnk"
    RMDir "$SMPROGRAMS\VoiceOS"
    Delete "$DESKTOP\VoiceOS.lnk"
    Delete "$SMSTARTUP\VoiceOS.lnk"

    DeleteRegKey HKCU "Software\VoiceOS"
    DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\VoiceOS"

    ; Settings and downloaded models are deliberately left alone. They are large,
    ; they belong to the user, and reinstalling should not mean waiting for
    ; another download. %APPDATA%\VoiceOS removes them.
SectionEnd
