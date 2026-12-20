' WinFy Spicetify Guard - run the guard with no console window.
' Exit code is propagated so Task Scheduler can report failures.
Option Explicit
Dim fso, sh, here, ps1, cmd, code
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
here = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = fso.BuildPath(here, "spicetify-guard.ps1")
cmd = "powershell.exe -NoProfile -NoLogo -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1 & """ -DelaySeconds 45"
code = sh.Run(cmd, 0, True)
WScript.Quit code
