param(
    [string]$OutputDirectory = (Join-Path $PSScriptRoot "dist"),
    [string]$DotNetPath = "dotnet.exe"
)
$ErrorActionPreference = "Stop"
$output = [System.IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $output -Force | Out-Null
$package = Join-Path $output "Rclone-Mission-Control-v0.1.9-alpha.1.zip"
& (Join-Path $PSScriptRoot "Build-PreviewRelease.ps1") -OutputPath $package -DotNetPath $DotNetPath
$project = Join-Path $PSScriptRoot "installer\MissionControl.Setup.csproj"
$publish = Join-Path $PSScriptRoot "installer\publish"
& $DotNetPath publish $project -c Release -o $publish "-p:MissionControlPackage=$package"
if ($LASTEXITCODE -ne 0) { throw "Installer publish failed with exit code $LASTEXITCODE." }
Copy-Item -LiteralPath (Join-Path $publish "Rclone-Mission-Control-Setup.exe") `
    -Destination (Join-Path $output "Rclone-Mission-Control-v0.1.9-alpha.1-Setup.exe") -Force

$installer = Join-Path $output "Rclone-Mission-Control-v0.1.9-alpha.1-Setup.exe"
$desktop = Join-Path $PSScriptRoot "MissionControl.Desktop.exe"
$expectedProduct = "Rclone Mission Control"
$expectedVersion = "0.1.9-alpha.1"
foreach ($binary in @($desktop, $installer)) {
    $versionInfo = (Get-Item -LiteralPath $binary).VersionInfo
    if ($versionInfo.ProductName -cne $expectedProduct) {
        throw "Release binary '$binary' has product name '$($versionInfo.ProductName)'; expected '$expectedProduct'."
    }
    if ($versionInfo.ProductVersion -cne $expectedVersion) {
        throw "Release binary '$binary' has product version '$($versionInfo.ProductVersion)'; expected '$expectedVersion'."
    }
}
$hash = (Get-FileHash -LiteralPath $package -Algorithm SHA256).Hash
$verification = Start-Process -FilePath $installer -ArgumentList "--verify-package $hash" `
    -WindowStyle Hidden -Wait -PassThru
if ($verification.ExitCode -ne 0) { throw "The EXE does not contain the audited release ZIP." }
Write-Output "Verified embedded package SHA-256: $hash"
