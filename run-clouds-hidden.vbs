Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

folder = fso.GetParentFolderName(WScript.ScriptFullName)

shell.Run Chr(34) & folder & "\mount-clouds.bat" & Chr(34), 0, False