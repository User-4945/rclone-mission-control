function Get-MissionControlVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ProjectRoot
    )

    $versionPath = Join-Path ([System.IO.Path]::GetFullPath($ProjectRoot)) "version.txt"
    if (-not (Test-Path -LiteralPath $versionPath -PathType Leaf)) {
        throw "The project version file is missing: $versionPath"
    }

    $version = [System.IO.File]::ReadAllText(
        $versionPath,
        [System.Text.Encoding]::UTF8
    ).Trim()
    if ($version -cnotmatch '^\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?$') {
        throw "version.txt does not contain a supported semantic version: '$version'"
    }

    return $version
}
