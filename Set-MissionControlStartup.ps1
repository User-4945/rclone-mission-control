[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet("Status","Enable","Disable")][string]$Action,
    [switch]$LaunchDesktop,
    [switch]$MountDrives,
    [switch]$Minimized,
    [string]$StartupDirectory = [Environment]::GetFolderPath("Startup")
)
$ErrorActionPreference = "Stop"
$path = Join-Path $StartupDirectory "Rclone Mission Control.lnk"
$identity = "Rclone Mission Control - Windows sign-in"
$shell = New-Object -ComObject WScript.Shell
$exists = Test-Path -LiteralPath $path -PathType Leaf
$link = $shell.CreateShortcut($path)
if ($exists -and $link.Description -cne $identity) {
    throw "The shortcut name is in use by another entry. No changes were made."
}
if ($Action -eq "Status") {
    return [pscustomobject]@{Enabled=$exists;Path=$path;Arguments=$link.Arguments}
}
if ($Action -eq "Disable") {
    if ($exists -and $PSCmdlet.ShouldProcess($path,"Remove Mission Control sign-in shortcut")) {
        [IO.File]::Delete($path)
    }
    return
}
if (-not $LaunchDesktop -and -not $MountDrives) {throw "Select desktop launch or automatic mounting."}
if ($Minimized -and -not $LaunchDesktop) {throw "Start minimized requires desktop launch."}
$script = Join-Path $PSScriptRoot "Invoke-MissionControlSignIn.ps1"
if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {throw "Sign-in script missing."}
if ($PSCmdlet.ShouldProcess($path,"Create or repair Mission Control sign-in shortcut")) {
    $link.TargetPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $flags = @()
    if ($LaunchDesktop) {$flags += "-LaunchDesktop"}
    if ($MountDrives) {$flags += "-MountDrives"}
    if ($Minimized) {$flags += "-Minimized"}
    $link.Arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '" ' + ($flags -join " ")
    $link.Description = $identity
    $link.WorkingDirectory = $PSScriptRoot
    $link.IconLocation = (Join-Path $PSScriptRoot "mission-control.ico") + ",0"
    $link.Save()
}
