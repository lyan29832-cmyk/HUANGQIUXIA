Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("Wscript.Shell")
folder = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = fso.BuildPath(folder, "ScanRename.ps1")
cmd = "powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -File """ & ps1 & """"
code = shell.Run(cmd, 0, True)
If code = 1 Then
  MsgBox "The tool did not open. See startup-error.log in this folder.", 16, "ScanRename"
End If
