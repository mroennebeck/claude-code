<#
.SYNOPSIS
    Statuszeile für Claude Code, die nebenbei die Nutzungslimits für das
    Taskleisten-Widget speichert.

.DESCRIPTION
    Claude Code gibt der Statuszeile bei jeder Aktualisierung ein JSON-Objekt,
    darin unter "rate_limits" das 5-Stunden-Fenster und die Woche
    (used_percentage, resets_at in Unix-Sekunden). Dieses Skript schreibt sie
    nach %USERPROFILE%\.claude\usage-limits.json und gibt eine kurze
    Statuszeile aus: Modell · 5 Std. 23 % · Woche 41 %.
#>
$ErrorActionPreference = 'SilentlyContinue'
[Console]::InputEncoding = [Text.Encoding]::UTF8
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$raw = [Console]::In.ReadToEnd()
try { $data = $raw | ConvertFrom-Json } catch { exit 0 }
if ($null -eq $data) { exit 0 }

function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

$limits = Get-Prop $data 'rate_limits'
$fiveHour = Get-Prop (Get-Prop $limits 'five_hour') 'used_percentage'
$week = Get-Prop (Get-Prop $limits 'seven_day') 'used_percentage'

if ($null -ne $fiveHour -or $null -ne $week) {
    if ($env:CLAUDE_CONFIG_DIR) { $dir = $env:CLAUDE_CONFIG_DIR } else { $dir = Join-Path $env:USERPROFILE '.claude' }
    $target = Join-Path $dir 'usage-limits.json'
    $temp = "$target.tmp"
    $record = [ordered]@{
        written_at  = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        rate_limits = $limits
    }
    try {
        [IO.File]::WriteAllText($temp, ($record | ConvertTo-Json -Depth 8 -Compress), [Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temp -Destination $target -Force
    } catch { }
}

$parts = @()
$model = Get-Prop (Get-Prop $data 'model') 'display_name'
if ($model) { $parts += $model }
if ($null -ne $fiveHour) { $parts += ('5 Std. {0:0} %' -f [double]$fiveHour) }
if ($null -ne $week) { $parts += ('Woche {0:0} %' -f [double]$week) }
[Console]::Out.Write(($parts -join ' · '))
