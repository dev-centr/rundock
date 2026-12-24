; FreeCLI CLI Shims (SH-n) hooks for the Rundock NSIS installer.
; Registers `rundock` in %USERPROFILE%\.local\bin and never appends $INSTDIR to PATH.
; Spec: FreeCLI/docs standard-cli-shims.adoc

!macro NSIS_HOOK_PREINSTALL
!macroend

!macro NSIS_HOOK_POSTINSTALL
  DetailPrint "Registering rundock in the FreeCLI CLI shim directory..."
  ClearErrors
  nsExec::ExecToLog /TIMEOUT=30000 '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -InputFormat None -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$INSTDIR\register-osh-shim.ps1" -Action Register -TargetExe "$INSTDIR\engine\rundock.exe" -StubExe "$INSTDIR\engine\osh-shim.exe" -Scope User -PackageVersion "${VERSION}"'
  Pop $0
  DetailPrint "Shim registration exit code: $0"
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  DetailPrint "Removing the rundock FreeCLI CLI shim..."
  ClearErrors
  nsExec::ExecToLog /TIMEOUT=30000 '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -InputFormat None -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$INSTDIR\register-osh-shim.ps1" -Action Unregister -Scope User'
  Pop $0
  DetailPrint "Shim removal exit code: $0"
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
!macroend
