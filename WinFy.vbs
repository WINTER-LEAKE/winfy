' WinFy legacy launcher (fallback if WinFy.exe is unavailable)
Option Explicit
Dim fso, shell, baseDir, cmd
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
shell.CurrentDirectory = baseDir
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -Sta -File """ & baseDir & "\WinFy.ps1"""
shell.Run cmd, 1, False
