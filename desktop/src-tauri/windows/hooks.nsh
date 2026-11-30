; OpenShellOrg CLI Shims (SH-n) hooks for the Rundock NSIS installer.
; Registers `rundock` in %USERPROFILE%\.local\bin and never appends $INSTDIR to PATH.
; Spec: openshellorg/docs standard-cli-shims.adoc

!macro NSIS_HOOK_PREINSTALL
!macroend

!macro NSIS_HOOK_POSTINSTALL
  DetailPrint "Registering rundock in the OpenShellOrg CLI shim directory..."
  ClearErrors
  ExecWait '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$INSTDIR\register-osh-shim.ps1" -Action Register -TargetExe "$INSTDIR\engine\rundock.exe" -StubExe "$INSTDIR\engine\osh-shim.exe" -Scope User -PackageVersion "${VERSION}"' $0
  DetailPrint "Shim registration exit code: $0"
!macroend

!macro NSIS_HOOK_PREUNINSTALL
  DetailPrint "Removing the rundock OpenShellOrg CLI shim..."
  ClearErrors
  ExecWait '"$SYSDIR\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$INSTDIR\register-osh-shim.ps1" -Action Unregister -Scope User' $0
  DetailPrint "Shim removal exit code: $0"
!macroend

!macro NSIS_HOOK_POSTUNINSTALL
!macroend
