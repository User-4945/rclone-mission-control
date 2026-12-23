Option Explicit

Dim fso, shell, folder, scriptPath, powershellPath, command, argument, selectedAction

Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

folder = fso.GetParentFolderName(WScript.ScriptFullName)
scriptPath = fso.BuildPath(folder, "Invoke-MissionControlSignIn.ps1")
powershellPath = shell.ExpandEnvironmentStrings("%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe")

If Not fso.FileExists(scriptPath) Or Not fso.FileExists(powershellPath) Then
    WScript.Quit 1
End If

command = Quote(powershellPath) & " -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File " & Quote(scriptPath)
selectedAction = False

For Each argument In WScript.Arguments
    Select Case LCase(CStr(argument))
        Case "-launchdesktop", "/launchdesktop"
            command = command & " -LaunchDesktop"
            selectedAction = True
        Case "-mountdrives", "/mountdrives"
            command = command & " -MountDrives"
            selectedAction = True
        Case "-minimized", "/minimized"
            command = command & " -Minimized"
        Case Else
            WScript.Quit 2
    End Select
Next

If Not selectedAction Then
    WScript.Quit 2
End If

shell.Run command, 0, False

Function Quote(value)
    Quote = Chr(34) & value & Chr(34)
End Function
