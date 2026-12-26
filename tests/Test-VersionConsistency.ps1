[CmdletBinding()]
param(
    [string]$DotNetPath = "dotnet.exe"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $projectRoot "version.ps1")
$expectedVersion = Get-MissionControlVersion -ProjectRoot $projectRoot

$dotnetCommand = Get-Command $DotNetPath -ErrorAction SilentlyContinue
if (-not $dotnetCommand -or -not (Test-Path -LiteralPath $dotnetCommand.Source -PathType Leaf)) {
    throw ".NET SDK was not found. Pass its dotnet.exe path with -DotNetPath."
}

foreach ($relativeProject in @(
    "desktop\MissionControl.Desktop.csproj",
    "installer\MissionControl.Setup.csproj"
)) {
    $projectPath = Join-Path $projectRoot $relativeProject
    [xml]$projectXml = Get-Content -LiteralPath $projectPath -Raw -Encoding UTF8
    $localVersionNodes = @($projectXml.SelectNodes("/Project/PropertyGroup/Version"))
    $localInformationNodes = @($projectXml.SelectNodes("/Project/PropertyGroup/InformationalVersion"))
    if ($localVersionNodes.Count -gt 0 -or $localInformationNodes.Count -gt 0) {
        throw "$relativeProject overrides the centralized product version."
    }

    $evaluatedVersion = @(& $dotnetCommand.Source msbuild $projectPath `
        -nologo -getProperty:Version 2>&1)
    if ($LASTEXITCODE -ne 0) {
        throw "Could not evaluate the product version for $relativeProject.`n$($evaluatedVersion -join [Environment]::NewLine)"
    }
    $evaluatedVersion = ($evaluatedVersion -join "").Trim()
    if ($evaluatedVersion -cne $expectedVersion) {
        throw "$relativeProject evaluates version '$evaluatedVersion'; expected '$expectedVersion'."
    }
}

$installerSource = Get-Content -LiteralPath (Join-Path $projectRoot "Install-MissionControl.ps1") `
    -Raw -Encoding UTF8
foreach ($requiredMetadataUse in @(
    'version=$productVersion',
    'SetValue("DisplayVersion",$productVersion)'
)) {
    if (-not $installerSource.Contains($requiredMetadataUse)) {
        throw "Install-MissionControl.ps1 does not use the centralized version for '$requiredMetadataUse'."
    }
}

Write-Output "PASS: desktop, setup, install manifest and Installed Apps metadata use v$expectedVersion."
