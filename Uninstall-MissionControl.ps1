[CmdletBinding(SupportsShouldProcess,ConfirmImpact="High")]
param(
    [string]$StartupDirectory = [Environment]::GetFolderPath("Startup"),
    [string]$ProgramsPath = [Environment]::GetFolderPath([Environment+SpecialFolder]::Programs)
)
$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$manifestPath = Join-Path $root "mission-control-install.json"
if (Test-Path -LiteralPath (Join-Path $root "rclone.exe")) { throw "Refusing to uninstall inside an Rclone installation." }
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($manifest.product -cne "Rclone Mission Control") { throw "Unrecognized installation." }
# Derive allowable paths from the installed package's literal payload list, never execute the installer.
$tokens=$null
$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root "Install-MissionControl.ps1"),[ref]$tokens,[ref]$errors)
$list=$ast.Find({param($node) $node -is [Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -ceq '$appFiles'},$true)
if ($errors.Count -or -not $list) { throw "Cannot verify the package file list." }
$allowed=@($list.Right.FindAll({param($node) $node -is [Management.Automation.Language.StringConstantExpressionAst]},$true) | ForEach-Object Value)
$targets=foreach($file in $manifest.files) {
    $name=[string]$file.path
    if ($name -cnotin $allowed -or $name -match '(^|[\\/])\.\.([\\/]|$)|:|^[/\\]') {throw "Unexpected manifest path."}
    $path=Join-Path $root $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {continue}
    $item=Get-Item -LiteralPath $path
    while($item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw "Linked uninstall path."}
        if($item.FullName -eq $root){break}
        $item=Get-Item -LiteralPath (Split-Path $item.FullName -Parent)
    }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $file.sha256) {Write-Warning "Keeping edited file $name";continue}
    $path
}
if ($PSCmdlet.ShouldProcess($root,"Remove verified Mission Control application files")) {
    $startupManager = Join-Path $root "Set-MissionControlStartup.ps1"
    if (Test-Path -LiteralPath $startupManager -PathType Leaf) {
        try {
            & $startupManager -Action Disable -StartupDirectory $StartupDirectory -Confirm:$false
        }
        catch {
            Write-Warning "Keeping the Startup Apps shortcut because Mission Control could not verify ownership: $($_.Exception.Message)"
        }
    }

    if ($programsPath) {
        $startMenuShortcut = Join-Path $programsPath "Rclone Mission Control.lnk"
        if (Test-Path -LiteralPath $startMenuShortcut -PathType Leaf) {
            try {
                if (-not ("MissionControlStartup.ShellLink" -as [type])) {
                    throw "Unicode-safe shortcut inspection is unavailable."
                }
                $shortcut = [MissionControlStartup.ShellLink]::Read($startMenuShortcut)
                $expectedTarget = Join-Path $root "MissionControl.Desktop.exe"
                if ([string]::Equals(
                    [IO.Path]::GetFullPath([string]$shortcut[0]),
                    [IO.Path]::GetFullPath($expectedTarget),
                    [StringComparison]::OrdinalIgnoreCase
                )) {
                    [IO.File]::Delete($startMenuShortcut)
                }
                else {
                    Write-Warning "Keeping the Start menu shortcut because it does not target this installation."
                }
            }
            catch {
                Write-Warning "Keeping the Start menu shortcut because Mission Control could not verify ownership: $($_.Exception.Message)"
            }
        }
    }

    foreach($path in $targets){[IO.File]::Delete($path)}
    [IO.File]::Delete($manifestPath)
    $subkey = "Software\Microsoft\Windows\CurrentVersion\Uninstall\RcloneMissionControl"
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($subkey)
    if ($key) {
        try { $ownsEntry = $key.GetValue("InstallLocation") -eq $root } finally { $key.Dispose() }
        if ($ownsEntry) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKey($subkey) }
    }
}
