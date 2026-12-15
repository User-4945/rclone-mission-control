Option Explicit

Dim fso, shell, http, scriptPath, command

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

scriptPath = fso.GetParentFolderName(WScript.ScriptFullName) & "\Start-MissionControl.ps1"

On Error Resume Next
Set http = CreateObject("MSXML2.ServerXMLHTTP.6.0")
http.setTimeouts 1000, 1000, 1000, 1000
http.Open "GET", "http://localhost:8080/", False
http.Send
If Err.Number = 0 Then
    If http.Status > 0 Then
        WScript.Quit
    End If
End If
Err.Clear
On Error GoTo 0

If Not fso.FileExists(scriptPath) Then
    WScript.Quit 1
End If

command = "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File " & Chr(34) & scriptPath & Chr(34)
shell.Run command, 0, False
