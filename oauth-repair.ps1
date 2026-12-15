$ErrorActionPreference = "Stop"
Add-Type -AssemblyName PresentationFramework -ErrorAction Stop

$ProjectRoot = $PSScriptRoot
$CommonScript = Join-Path $ProjectRoot "rclone-common.ps1"
if (-not (Test-Path -LiteralPath $CommonScript -PathType Leaf)) {
    throw "Rclone helper module not found: $CommonScript"
}
. $CommonScript

$Settings = Get-ControlCenterSettings -ProjectRoot $ProjectRoot
$RcloneExe = Resolve-RcloneExecutable -ProjectRoot $ProjectRoot -Settings $Settings
if (-not $RcloneExe) {
    [System.Windows.MessageBox]::Show(
        "Rclone executable was not found. Add Rclone to PATH or configure rcloneExecutable in settings.json.",
        "Rclone Recovery Centre",
        [System.Windows.MessageBoxButton]::OK,
        [System.Windows.MessageBoxImage]::Error
    ) | Out-Null
    exit 1
}

$Remotes = @(Get-ConfiguredRemotes -RcloneExecutable $RcloneExe)
if ($Remotes.Count -eq 0) {
    [System.Windows.MessageBox]::Show(
        "No remotes are configured. Run rclone config to add a remote first.",
        "Rclone Recovery Centre",
        [System.Windows.MessageBoxButton]::OK,
        [System.Windows.MessageBoxImage]::Information
    ) | Out-Null
    exit 0
}

[xml]$Xaml = @"
<Window
    xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="Rclone Recovery Centre"
    Width="560"
    Height="590"
    MinWidth="460"
    MinHeight="480"
    WindowStartupLocation="CenterScreen"
    ResizeMode="CanResize"
    Background="#121b2c">
    <Grid Margin="20">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Grid.Row="0">
            <TextBlock
                Text="Rclone OAuth Recovery Centre"
                FontSize="23"
                FontWeight="Bold"
                Foreground="White"/>
            <TextBlock
                Margin="0,8,0,18"
                Text="Choose a discovered remote. Sign-in is operator-initiated and verified with a fresh health check."
                TextWrapping="Wrap"
                Foreground="#C5D2E8"/>
        </StackPanel>
        <ListBox Grid.Row="1" Name="RemoteList" FontSize="15" MinHeight="140"/>
        <StackPanel
            Grid.Row="2"
            Orientation="Horizontal"
            HorizontalAlignment="Right"
            Margin="0,16,0,0">
            <Button
                Name="ReconnectAllButton"
                MinWidth="132"
                Height="38"
                Margin="0,0,10,0"
                Content="Reconnect all"/>
            <Button
                Name="ReconnectButton"
                MinWidth="142"
                Height="38"
                Margin="0,0,10,0"
                Content="Reconnect selected"/>
            <Button
                Name="CancelButton"
                MinWidth="82"
                Height="38"
                Content="Cancel"/>
        </StackPanel>
    </Grid>
</Window>
"@

$Reader = New-Object System.Xml.XmlNodeReader $Xaml
$Window = [Windows.Markup.XamlReader]::Load($Reader)
$RemoteList = $Window.FindName("RemoteList")
$ReconnectButton = $Window.FindName("ReconnectButton")
$ReconnectAllButton = $Window.FindName("ReconnectAllButton")
$CancelButton = $Window.FindName("CancelButton")
foreach ($Remote in $Remotes) {
    [void]$RemoteList.Items.Add($Remote.Name)
}

function Start-OAuthRecovery {
    param(
        [string]$SelectedName,
        [switch]$All
    )

    $scriptPath = Join-Path $ProjectRoot "oauth-reconnect.ps1"
    if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) {
        throw "OAuth recovery worker not found: $scriptPath"
    }

    $arguments = @(
        "-NoLogo"
        "-NoProfile"
        "-ExecutionPolicy Bypass"
        "-WindowStyle Hidden"
        "-File"
        ('"{0}"' -f $scriptPath)
    )
    if ($All) {
        $arguments += "-AllRemotes"
    }
    else {
        $escapedName = $SelectedName.Replace('"', '\"')
        $arguments += "-RemoteName"
        $arguments += ('"{0}"' -f $escapedName)
    }

    Start-Process -FilePath "powershell.exe" `
        -ArgumentList ($arguments -join " ") `
        -WorkingDirectory $ProjectRoot `
        -WindowStyle Hidden | Out-Null
}

$ReconnectButton.Add_Click({
    if ($null -eq $RemoteList.SelectedItem) {
        [System.Windows.MessageBox]::Show(
            "Select a configured remote before reconnecting.",
            "Rclone Recovery Centre",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        ) | Out-Null
        return
    }

    try {
        Start-OAuthRecovery -SelectedName ([string]$RemoteList.SelectedItem)
        [System.Windows.MessageBox]::Show(
            "Recovery started. Complete sign-in in the Rclone window. Mission Control will verify the result.",
            "Rclone Recovery Centre",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        ) | Out-Null
        $Window.Close()
    }
    catch {
        [System.Windows.MessageBox]::Show(
            "Could not start OAuth recovery: $(Protect-DiagnosticText -Text $_.Exception.Message)",
            "Rclone Recovery Centre",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        ) | Out-Null
    }
})

$ReconnectAllButton.Add_Click({
    $confirmation = [System.Windows.MessageBox]::Show(
        "Reconnect every configured remote in sequence? Each account may require browser sign-in.",
        "Confirm reconnect all",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Warning
    )
    if ($confirmation -ne [System.Windows.MessageBoxResult]::Yes) {
        return
    }

    try {
        Start-OAuthRecovery -All
        [System.Windows.MessageBox]::Show(
            "Recovery started. Complete each sign-in in sequence. Mission Control will verify the result.",
            "Rclone Recovery Centre",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Information
        ) | Out-Null
        $Window.Close()
    }
    catch {
        [System.Windows.MessageBox]::Show(
            "Could not start OAuth recovery: $(Protect-DiagnosticText -Text $_.Exception.Message)",
            "Rclone Recovery Centre",
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::Error
        ) | Out-Null
    }
})

$CancelButton.Add_Click({ $Window.Close() })
[void]$Window.ShowDialog()
