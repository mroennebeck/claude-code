<#
.SYNOPSIS
    Installiert das Claude-Limits-Widget für die Windows-Taskleiste (oder entfernt es).

.DESCRIPTION
    - kopiert ClaudeLimits.ps1 und statusline.ps1 nach %LOCALAPPDATA%\ClaudeLimits
    - legt eine Verknüpfung in den Autostart, damit das Symbol nach jeder Anmeldung da ist
    - trägt statusline.ps1 als Statuszeile in %USERPROFILE%\.claude\settings.json ein,
      wenn dort noch keine eigene Statuszeile steht (vorher wird eine Sicherung angelegt)
    - startet das Widget

.PARAMETER Deinstallieren
    Widget beenden, Autostart und Statuszeile entfernen, Ordner löschen.

.PARAMETER OhneStatuszeile
    settings.json nicht anfassen. Das Widget zeigt dann nur die Live-Werte.
#>
[CmdletBinding()]
param(
    [switch]$Deinstallieren,
    [switch]$OhneStatuszeile
)
$ErrorActionPreference = 'Stop'

$target = Join-Path $env:LOCALAPPDATA 'ClaudeLimits'
$widget = Join-Path $target 'ClaudeLimits.ps1'
$statusScript = Join-Path $target 'statusline.ps1'
$shortcut = Join-Path ([Environment]::GetFolderPath('Startup')) 'Claude-Limits.lnk'
if ($env:CLAUDE_CONFIG_DIR) { $claudeDir = $env:CLAUDE_CONFIG_DIR } else { $claudeDir = Join-Path $env:USERPROFILE '.claude' }
$settingsPath = Join-Path $claudeDir 'settings.json'
$statusCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f ($statusScript -replace '\\', '/')

function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Stop-Widget {
    $running = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" |
        Where-Object { $_.CommandLine -and $_.CommandLine -like '*ClaudeLimits.ps1*' }
    foreach ($process in @($running)) {
        Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue
    }
    if (@($running).Count -gt 0) { Start-Sleep -Milliseconds 800 }
}

# Startet PowerShell ohne sichtbares Fenster, auch wenn Windows Terminal die
# Standardkonsole ist (dort wirkt -WindowStyle Hidden allein nicht).
function Get-Launch {
    $psArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $widget
    $conhost = Join-Path $env:WINDIR 'System32\conhost.exe'
    if ([Environment]::OSVersion.Version.Build -ge 18362 -and (Test-Path -LiteralPath $conhost)) {
        return @{ File = $conhost; Arguments = "--headless powershell.exe $psArgs" }
    }
    return @{ File = (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'); Arguments = $psArgs }
}

function Read-Settings {
    if (-not (Test-Path -LiteralPath $settingsPath)) { return [pscustomobject]@{} }
    $text = [IO.File]::ReadAllText($settingsPath)
    if ($text.Trim() -eq '') { return [pscustomobject]@{} }
    return ($text | ConvertFrom-Json)
}

function Write-Settings($Settings) {
    if (-not (Test-Path -LiteralPath $claudeDir)) { New-Item -ItemType Directory -Path $claudeDir -Force | Out-Null }
    if (Test-Path -LiteralPath $settingsPath) {
        Copy-Item -LiteralPath $settingsPath -Destination "$settingsPath.vor-claude-limits.bak" -Force
    }
    $json = $Settings | ConvertTo-Json -Depth 64
    [IO.File]::WriteAllText($settingsPath, $json, [Text.UTF8Encoding]::new($false))
}

function Test-OurStatusLine($Settings) {
    $line = Get-Prop $Settings 'statusLine'
    return ("$(Get-Prop $line 'command')" -like '*ClaudeLimits*statusline.ps1*')
}

if ($Deinstallieren) {
    Stop-Widget
    if (Test-Path -LiteralPath $shortcut) { Remove-Item -LiteralPath $shortcut -Force }
    try {
        $settings = Read-Settings
        if (Test-OurStatusLine $settings) {
            $settings.PSObject.Properties.Remove('statusLine')
            Write-Settings $settings
            Write-Host 'Statuszeile aus settings.json entfernt (Sicherung: settings.json.vor-claude-limits.bak).'
        }
    } catch {
        Write-Warning "settings.json nicht geändert: $($_.Exception.Message)"
    }
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    $bridge = Join-Path $claudeDir 'usage-limits.json'
    if (Test-Path -LiteralPath $bridge) { Remove-Item -LiteralPath $bridge -Force }
    Write-Host 'Claude-Limits ist entfernt.' -ForegroundColor Green
    return
}

# 1. Dateien
Stop-Widget
New-Item -ItemType Directory -Path $target -Force | Out-Null
foreach ($file in @('ClaudeLimits.ps1', 'statusline.ps1')) {
    $source = Join-Path $PSScriptRoot $file
    if (-not (Test-Path -LiteralPath $source)) { throw "$file fehlt neben install.ps1." }
    if ((Resolve-Path -LiteralPath $source).Path -ne (Join-Path $target $file)) {
        Copy-Item -LiteralPath $source -Destination $target -Force
    }
}
Get-ChildItem -LiteralPath $target -Filter '*.ps1' | Unblock-File
Write-Host "Dateien liegen in $target."

# 2. Autostart
$launch = Get-Launch
$shell = New-Object -ComObject WScript.Shell
$link = $shell.CreateShortcut($shortcut)
$link.TargetPath = $launch.File
$link.Arguments = $launch.Arguments
$link.WorkingDirectory = $target
$link.WindowStyle = 7
$link.Description = 'Claude-Nutzungslimits in der Taskleiste'
$link.Save()
Write-Host 'Autostart eingerichtet: das Symbol erscheint nach jeder Anmeldung.'

# 3. Statuszeile von Claude Code
if (-not $OhneStatuszeile) {
    try {
        $settings = Read-Settings
        $existing = Get-Prop $settings 'statusLine'
        if ($null -eq $existing -or (Test-OurStatusLine $settings)) {
            $line = [pscustomobject]@{ type = 'command'; command = $statusCommand }
            if ($null -eq $existing) {
                $settings | Add-Member -NotePropertyName 'statusLine' -NotePropertyValue $line
            } else {
                $settings.statusLine = $line
            }
            Write-Settings $settings
            Write-Host 'Statuszeile in Claude Code eingetragen: sie zeigt die Limits und liefert sie dem Widget.'
        } else {
            Write-Warning ('Du hast schon eine eigene Statuszeile in settings.json; sie bleibt, wie sie ist. ' +
                'Das Widget zeigt dann die Live-Werte. Siehe README für die Verbindung beider.')
        }
    } catch {
        Write-Warning "settings.json konnte nicht gelesen werden und bleibt unverändert: $($_.Exception.Message)"
    }
}

# 4. Starten
Start-Process -FilePath $launch.File -ArgumentList $launch.Arguments -WorkingDirectory $target -WindowStyle Hidden
Write-Host ''
Write-Host 'Fertig. Das Symbol sitzt rechts in der Taskleiste neben der Uhr.' -ForegroundColor Green
Write-Host 'Siehst du es nicht: Pfeil ^ neben der Uhr öffnen und das Symbol in die Leiste ziehen.'
