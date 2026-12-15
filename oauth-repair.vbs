Option Explicit

Dim fso, shell, scriptPath, command

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

scriptPath = fso.BuildPath(fso.GetParentFolderName(WScript.ScriptFullName), "oauth-repair.ps1")

If Not fso.FileExists(scriptPath) Then
    MsgBox "OAuth Recovery Centre script not found: " & scriptPath, vbExclamation, "Rclone Mission Control"
    WScript.Quit 1
End If

command = "powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File " & Chr(34) & scriptPath & Chr(34)
shell.Run command, 0, False