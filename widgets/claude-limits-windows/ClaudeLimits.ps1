<#
.SYNOPSIS
    Claude-Nutzungslimits als Symbol in der Windows-Taskleiste.

.DESCRIPTION
    Das Symbol im Infobereich der Taskleiste zeigt, wie viel Prozent deines
    Claude-Kontingents verbraucht sind. Die Zahl ist das am stärksten
    ausgelastete Fenster, die Farbe grün (unter 60 %), gelb (unter 85 %) oder
    rot. Ein Linksklick öffnet die Details mit jedem Fenster und seinem
    Reset-Zeitpunkt, ein Rechtsklick das Menü.

    Zwei Quellen, die jeweils neuere gewinnt:
      live         dieselbe Abfrage, die /usage in Claude Code macht, mit deiner
                   Claude-Code-Anmeldung aus .credentials.json. Die Datei wird
                   nur gelesen; der Schlüssel geht nur an api.anthropic.com.
      Claude Code  die Limits, die Claude Code bei jeder Antwort an die
                   Statuszeile gibt und statusline.ps1 nach usage-limits.json
                   schreibt.

.PARAMETER IntervallMinuten
    Wie oft live abgefragt wird (Standard: alle 5 Minuten).

.PARAMETER OhneLiveAbfrage
    Nur die Werte aus der Statuszeile von Claude Code zeigen und die Anmeldung
    nicht lesen.
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 120)]
    [int]$IntervallMinuten = 5,
    [switch]$OhneLiveAbfrage
)

# ---------------------------------------------------------------------------
# Daten: lesen, umrechnen, zusammenführen (ohne Oberfläche, einzeln testbar)
# ---------------------------------------------------------------------------

$script:UsageUrl = 'https://api.anthropic.com/api/oauth/usage'
$script:German = [Globalization.CultureInfo]::GetCultureInfo('de-DE')
$script:WindowNames = [ordered]@{
    five_hour        = '5-Stunden-Fenster'
    seven_day        = 'Woche · alle Modelle'
    seven_day_opus   = 'Woche · Opus'
    seven_day_sonnet = 'Woche · Sonnet'
}

function Get-ClaudeDir {
    if ($env:CLAUDE_CONFIG_DIR) { return $env:CLAUDE_CONFIG_DIR }
    return (Join-Path $env:USERPROFILE '.claude')
}

# Liest eine Eigenschaft, ohne zu scheitern, wenn sie fehlt.
function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

# ISO-8601-Text, Unix-Sekunden oder DateTime -> lokale Zeit; sonst $null.
function ConvertTo-LocalTime($Value) {
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    if ($Value -is [datetime]) { return $Value.ToLocalTime() }
    if ($Value -is [string]) {
        $parsed = [DateTimeOffset]::MinValue
        $styles = [Globalization.DateTimeStyles]::AssumeUniversal
        if ([DateTimeOffset]::TryParse($Value, [Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$parsed)) {
            return $parsed.LocalDateTime
        }
        return $null
    }
    try { return [DateTimeOffset]::FromUnixTimeSeconds([long][double]$Value).LocalDateTime } catch { return $null }
}

function New-LimitRow([string]$Name, $Percent, $ResetsAt) {
    return [pscustomobject]@{ Name = $Name; Percent = [double]$Percent; ResetsAt = $ResetsAt }
}

# Antwort von /api/oauth/usage:
#   { "five_hour": { "utilization": 23, "resets_at": "2026-12-02T15:00:00Z" },
#     "seven_day": {...}, "seven_day_opus": {...}, "seven_day_sonnet": {...},
#     "model_scoped": [ { "display_name": "Fable", "utilization": 5, "resets_at": "..." } ] }
function ConvertFrom-UsageResponse([string]$Json) {
    $data = $Json | ConvertFrom-Json
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($key in $script:WindowNames.Keys) {
        $window = Get-Prop $data $key
        $used = Get-Prop $window 'utilization'
        if ($null -ne $used) {
            $rows.Add((New-LimitRow $script:WindowNames[$key] $used (ConvertTo-LocalTime (Get-Prop $window 'resets_at'))))
        }
    }
    foreach ($model in @(Get-Prop $data 'model_scoped')) {
        $used = Get-Prop $model 'utilization'
        $label = Get-Prop $model 'display_name'
        if ($null -eq $used -or -not $label) { continue }
        $name = 'Woche · ' + $label
        if (@($rows | Where-Object { $_.Name -eq $name }).Count -gt 0) { continue }
        $rows.Add((New-LimitRow $name $used (ConvertTo-LocalTime (Get-Prop $model 'resets_at'))))
    }
    return , $rows.ToArray()
}

# usage-limits.json, wie statusline.ps1 sie schreibt:
#   { "written_at": <Unix-Sekunden>,
#     "rate_limits": { "five_hour": { "used_percentage": 23, "resets_at": <Unix-Sekunden> }, "seven_day": {...} } }
function ConvertFrom-BridgeFile([string]$Json) {
    $data = $Json | ConvertFrom-Json
    $limits = Get-Prop $data 'rate_limits'
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($key in @('five_hour', 'seven_day')) {
        $window = Get-Prop $limits $key
        $used = Get-Prop $window 'used_percentage'
        if ($null -ne $used) {
            $rows.Add((New-LimitRow $script:WindowNames[$key] $used (ConvertTo-LocalTime (Get-Prop $window 'resets_at'))))
        }
    }
    return [pscustomobject]@{ Rows = $rows.ToArray(); At = (ConvertTo-LocalTime (Get-Prop $data 'written_at')); Source = 'Claude Code' }
}

# Führt beide Quellen zusammen: die neuere überschreibt gleichnamige Fenster.
function Merge-Sources($Live, $Bridge) {
    $sources = @(@($Live, $Bridge) | Where-Object { $null -ne $_ -and $null -ne $_.At } | Sort-Object At)
    if ($sources.Count -eq 0) { return $null }
    $byName = [ordered]@{}
    foreach ($source in $sources) {
        foreach ($row in $source.Rows) { $byName[$row.Name] = $row }
    }
    $newest = $sources[$sources.Count - 1]
    return [pscustomobject]@{ Rows = @($byName.Values); At = $newest.At; Source = $newest.Source }
}

# Ein Fenster, dessen Reset vorbei ist, steht wieder bei 0 %.
function Get-CurrentRows($Rows, [datetime]$Now) {
    $current = foreach ($row in @($Rows)) {
        if ($null -ne $row.ResetsAt -and $row.ResetsAt -le $Now) {
            [pscustomobject]@{ Name = $row.Name; Percent = 0.0; ResetsAt = $null; IsReset = $true }
        } else {
            [pscustomobject]@{ Name = $row.Name; Percent = $row.Percent; ResetsAt = $row.ResetsAt; IsReset = $false }
        }
    }
    return , @($current)
}

function Get-Severity([double]$Percent) {
    if ($Percent -ge 85) { return 'rot' }
    if ($Percent -ge 60) { return 'gelb' }
    return 'gruen'
}

function Get-MaxPercent($Rows) {
    $max = $null
    foreach ($row in @($Rows)) { if ($null -eq $max -or $row.Percent -gt $max) { $max = $row.Percent } }
    return $max
}

function Get-ShortName([string]$Name) {
    if ($Name -eq '5-Stunden-Fenster') { return '5 Std.' }
    if ($Name -eq 'Woche · alle Modelle') { return 'Woche' }
    return ($Name -replace '^Woche · ', '')
}

# Text beim Überfahren des Symbols; Windows erlaubt höchstens 63 Zeichen.
function Get-TooltipText($Rows) {
    if (@($Rows).Count -eq 0) { return 'Claude-Limits: noch keine Daten' }
    $parts = foreach ($row in @($Rows)) { '{0} {1:0} %' -f (Get-ShortName $row.Name), $row.Percent }
    $text = 'Claude · ' + ($parts -join ' · ')
    if ($text.Length -gt 63) { $text = $text.Substring(0, 62) + '…' }
    return $text
}

function Format-Reset($ResetsAt, [datetime]$Now) {
    if ($null -eq $ResetsAt) { return '' }
    if ($ResetsAt.Date -eq $Now.Date) {
        $day = 'heute'
    } elseif ($ResetsAt.Date -eq $Now.Date.AddDays(1)) {
        $day = 'morgen'
    } else {
        $day = $ResetsAt.ToString('ddd dd.MM.', $script:German)
    }
    $left = $ResetsAt - $Now
    if ($left.TotalHours -ge 24) {
        $rest = '{0} T. {1} Std.' -f [int][math]::Floor($left.TotalDays), $left.Hours
    } elseif ($left.TotalMinutes -ge 60) {
        $rest = '{0} Std. {1} Min.' -f [int][math]::Floor($left.TotalHours), $left.Minutes
    } else {
        $rest = '{0} Min.' -f [int][math]::Max(1, [math]::Ceiling($left.TotalMinutes))
    }
    return 'Reset {0} {1} · in {2}' -f $day, $ResetsAt.ToString('HH:mm'), $rest
}

function Format-Stand($At, [string]$Source, [datetime]$Now) {
    if ($null -eq $At) { return 'Noch keine Daten' }
    if ($At.Date -eq $Now.Date) { $when = $At.ToString('HH:mm') } else { $when = $At.ToString('dd.MM. HH:mm') }
    return 'Stand {0} · {1}' -f $when, $Source
}

# Beim Einbinden mit ". .\ClaudeLimits.ps1" (Tests) hier aufhören.
if ($MyInvocation.InvocationName -eq '.') { return }

# ---------------------------------------------------------------------------
# Laufzeit: nur eine Instanz, Fenster verstecken, Protokoll
# ---------------------------------------------------------------------------

$createdNew = $false
$script:Mutex = [System.Threading.Mutex]::new($true, 'Local\ClaudeLimitsWidget', [ref]$createdNew)
if (-not $createdNew) { return }

$script:LogFile = Join-Path $env:LOCALAPPDATA 'ClaudeLimits\widget.log'
function Write-Log([string]$Text) {
    try {
        $dir = Split-Path -Parent $script:LogFile
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ((Test-Path -LiteralPath $script:LogFile) -and (Get-Item -LiteralPath $script:LogFile).Length -gt 256KB) {
            Remove-Item -LiteralPath $script:LogFile -Force
        }
        Add-Content -LiteralPath $script:LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Text) -Encoding UTF8
    } catch { }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Net.Http
Add-Type -Namespace ClaudeLimits -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
'@

$console = [ClaudeLimits.Native]::GetConsoleWindow()
if ($console -ne [IntPtr]::Zero) { [void][ClaudeLimits.Native]::ShowWindow($console, 0) }
[void][ClaudeLimits.Native]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$screenGraphics = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$script:Scale = $screenGraphics.DpiX / 96.0
$screenGraphics.Dispose()
function Px([double]$Value) { return [single]($Value * $script:Scale) }

$script:ClaudeDir = Get-ClaudeDir
$script:CredFile = Join-Path $script:ClaudeDir '.credentials.json'
$script:BridgeFile = Join-Path $script:ClaudeDir 'usage-limits.json'

$script:Live = $null
$script:Bridge = $null
$script:BridgeStamp = [datetime]::MinValue
$script:View = [pscustomobject]@{ Rows = @(); At = $null; Source = '' }
$script:Note = ''
$script:LoggedNote = ''
$script:Pending = $null
$script:NextLive = Get-Date
$script:LastMinute = ''
$script:IconHandle = [IntPtr]::Zero
$script:HiddenAt = [datetime]::MinValue
$script:RefreshRect = [System.Drawing.RectangleF]::Empty
$script:CloseRect = [System.Drawing.RectangleF]::Empty
$script:Http = New-Object System.Net.Http.HttpClient
$script:Http.Timeout = [TimeSpan]::FromSeconds(20)

Write-Log "Gestartet (Intervall $IntervallMinuten Min., Live-Abfrage $(if ($OhneLiveAbfrage) { 'aus' } else { 'an' }))."

# ---------------------------------------------------------------------------
# Quellen abfragen
# ---------------------------------------------------------------------------

function Get-AccessToken {
    if (-not (Test-Path -LiteralPath $script:CredFile)) {
        $script:Note = 'Keine Claude-Code-Anmeldung gefunden. Zeige die Werte aus der Statuszeile.'
        return $null
    }
    try {
        $cred = [IO.File]::ReadAllText($script:CredFile) | ConvertFrom-Json
    } catch {
        $script:Note = 'Anmeldedatei von Claude Code nicht lesbar.'
        return $null
    }
    $oauth = Get-Prop $cred 'claudeAiOauth'
    $token = Get-Prop $oauth 'accessToken'
    if (-not $token) {
        $script:Note = 'Claude Code ist nicht mit einem Claude-Abo angemeldet.'
        return $null
    }
    $expiresAt = Get-Prop $oauth 'expiresAt'
    if ($expiresAt) {
        $expiry = [DateTimeOffset]::FromUnixTimeMilliseconds([long][double]$expiresAt).LocalDateTime
        if ($expiry -lt (Get-Date).AddMinutes(1)) {
            $script:Note = 'Anmeldung abgelaufen. Öffne Claude Code einmal, dann geht es live weiter.'
            return $null
        }
    }
    return [string]$token
}

function Start-LiveQuery {
    if ($OhneLiveAbfrage -or $null -ne $script:Pending) { return }
    $script:NextLive = (Get-Date).AddMinutes($IntervallMinuten)
    $token = Get-AccessToken
    if (-not $token) { return }
    $request = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, $script:UsageUrl)
    $request.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
    [void]$request.Headers.TryAddWithoutValidation('anthropic-beta', 'oauth-2025-04-20')
    [void]$request.Headers.TryAddWithoutValidation('User-Agent', 'claude-limits-widget/1.0')
    $script:Pending = $script:Http.SendAsync($request)
}

# Holt eine fertige Antwort ab; $true, wenn sich etwas geändert hat.
function Complete-LiveQuery {
    $task = $script:Pending
    if ($null -eq $task -or -not $task.IsCompleted) { return $false }
    $script:Pending = $null
    if ($task.IsFaulted -or $task.IsCanceled) {
        $script:Note = 'Live-Abfrage gescheitert (keine Verbindung?).'
        if ($task.IsFaulted) { Write-Log "Live-Abfrage: $($task.Exception.GetBaseException().Message)" }
        return $true
    }
    $response = $task.Result
    try {
        $code = [int]$response.StatusCode
        $body = $response.Content.ReadAsStringAsync().Result
    } finally {
        $response.Dispose()
    }
    if ($code -eq 200) {
        try {
            $rows = ConvertFrom-UsageResponse $body
            $script:Live = [pscustomobject]@{ Rows = $rows; At = (Get-Date); Source = 'live' }
            $script:Note = ''
            if (@($rows).Count -eq 0) { $script:Note = 'Für diese Anmeldung meldet Claude keine Limits.' }
        } catch {
            $script:Note = 'Antwort der Live-Abfrage nicht verstanden.'
            Write-Log "Antwort nicht lesbar: $($_.Exception.Message)"
        }
    } elseif ($code -eq 401 -or $code -eq 403) {
        $script:Note = 'Anmeldung abgelehnt. Öffne Claude Code einmal, dann geht es live weiter.'
    } elseif ($code -eq 429) {
        $script:Note = 'Live-Abfrage gedrosselt, nächster Versuch in 15 Minuten.'
        $script:NextLive = (Get-Date).AddMinutes([math]::Max(15, $IntervallMinuten))
    } else {
        $script:Note = "Live-Abfrage: HTTP $code."
    }
    return $true
}

function Update-Bridge {
    if (-not (Test-Path -LiteralPath $script:BridgeFile)) { return $false }
    try {
        $stamp = (Get-Item -LiteralPath $script:BridgeFile).LastWriteTime
        if ($stamp -eq $script:BridgeStamp) { return $false }
        $bridge = ConvertFrom-BridgeFile ([IO.File]::ReadAllText($script:BridgeFile))
        if ($null -eq $bridge.At) { $bridge.At = $stamp }
        $script:Bridge = $bridge
        $script:BridgeStamp = $stamp
        return $true
    } catch {
        return $false
    }
}

# ---------------------------------------------------------------------------
# Symbol in der Taskleiste
# ---------------------------------------------------------------------------

$script:Colors = @{
    gruen = @{ Back = [System.Drawing.Color]::FromArgb(46, 125, 50);  Fore = [System.Drawing.Color]::White }
    gelb  = @{ Back = [System.Drawing.Color]::FromArgb(249, 168, 37); Fore = [System.Drawing.Color]::Black }
    rot   = @{ Back = [System.Drawing.Color]::FromArgb(198, 40, 40);  Fore = [System.Drawing.Color]::White }
    grau  = @{ Back = [System.Drawing.Color]::FromArgb(117, 117, 117); Fore = [System.Drawing.Color]::White }
}

function New-RoundedPath([System.Drawing.RectangleF]$Rect, [single]$Radius) {
    $d = [single]($Radius * 2)
    $path = [System.Drawing.Drawing2D.GraphicsPath]::new()
    $path.AddArc([single]$Rect.X, [single]$Rect.Y, $d, $d, [single]180, [single]90)
    $path.AddArc([single]($Rect.Right - $d), [single]$Rect.Y, $d, $d, [single]270, [single]90)
    $path.AddArc([single]($Rect.Right - $d), [single]($Rect.Bottom - $d), $d, $d, [single]0, [single]90)
    $path.AddArc([single]$Rect.X, [single]($Rect.Bottom - $d), $d, $d, [single]90, [single]90)
    $path.CloseFigure()
    return $path
}

# Zeichnet die Zahl auf ein farbiges Feld und gibt das Handle des Symbols zurück.
function New-BadgeIcon([string]$Text, [string]$Severity) {
    $size = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width
    if ($size -lt 16) { $size = 16 }
    $colors = $script:Colors[$Severity]
    $bitmap = [System.Drawing.Bitmap]::new($size, $size)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear([System.Drawing.Color]::Transparent)
        $box = [System.Drawing.RectangleF]::new(0, 0, $size - 1, $size - 1)
        $path = New-RoundedPath $box ([single][math]::Max(3, $size / 5))
        $back = [System.Drawing.SolidBrush]::new($colors.Back)
        $g.FillPath($back, $path)
        $format = [System.Drawing.StringFormat]::new([System.Drawing.StringFormat]::GenericTypographic)
        $format.Alignment = [System.Drawing.StringAlignment]::Center
        $format.LineAlignment = [System.Drawing.StringAlignment]::Center
        $em = [single]($size * 0.8)
        while ($true) {
            $font = [System.Drawing.Font]::new('Segoe UI', $em, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
            $measured = $g.MeasureString($Text, $font, [System.Drawing.PointF]::Empty, $format)
            if ($measured.Width -le ($size - 1) -or $em -le 6) { break }
            $font.Dispose()
            $em = [single]($em - 0.5)
        }
        $fore = [System.Drawing.SolidBrush]::new($colors.Fore)
        $g.DrawString($Text, $font, $fore, [System.Drawing.RectangleF]::new(0, 0, $size, $size + 1), $format)
        $fore.Dispose(); $font.Dispose(); $format.Dispose(); $back.Dispose(); $path.Dispose()
    } finally {
        $g.Dispose()
    }
    $handle = $bitmap.GetHicon()
    $bitmap.Dispose()
    return $handle
}

function Set-TrayIcon([string]$Text, [string]$Severity) {
    $handle = New-BadgeIcon $Text $Severity
    $script:Notify.Icon = [System.Drawing.Icon]::FromHandle($handle)
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][ClaudeLimits.Native]::DestroyIcon($script:IconHandle) }
    $script:IconHandle = $handle
}

# Windows 11 legt neue Symbole in den Überlauf. Dieses eine holt das Skript
# in die sichtbare Leiste, wie der Schalter unter Einstellungen > Taskleiste.
function Set-IconPromoted {
    try {
        foreach ($key in Get-ChildItem -Path 'HKCU:\Control Panel\NotifyIconSettings' -ErrorAction Stop) {
            $props = Get-ItemProperty -LiteralPath $key.PSPath
            $exe = Get-Prop $props 'ExecutablePath'
            $tip = Get-Prop $props 'InitialTooltip'
            if ("$exe" -match '(powershell|pwsh)\.exe$' -and "$tip" -like 'Claude*' -and (Get-Prop $props 'IsPromoted') -ne 1) {
                Set-ItemProperty -LiteralPath $key.PSPath -Name 'IsPromoted' -Value 1 -Type DWord
                Write-Log 'Symbol in der Taskleiste sichtbar gemacht.'
            }
        }
    } catch { }
}

# ---------------------------------------------------------------------------
# Details beim Linksklick
# ---------------------------------------------------------------------------

$isDark = $false
try {
    $isDark = (Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0
} catch { }
if ($isDark) {
    $script:Theme = @{ Back = [System.Drawing.Color]::FromArgb(32, 32, 32); Fore = [System.Drawing.Color]::FromArgb(242, 242, 242)
                       Dim = [System.Drawing.Color]::FromArgb(170, 170, 170); Track = [System.Drawing.Color]::FromArgb(64, 64, 64)
                       Line = [System.Drawing.Color]::FromArgb(56, 56, 56); Link = [System.Drawing.Color]::FromArgb(118, 185, 237) }
} else {
    $script:Theme = @{ Back = [System.Drawing.Color]::FromArgb(249, 249, 249); Fore = [System.Drawing.Color]::FromArgb(26, 26, 26)
                       Dim = [System.Drawing.Color]::FromArgb(96, 96, 96); Track = [System.Drawing.Color]::FromArgb(222, 222, 222)
                       Line = [System.Drawing.Color]::FromArgb(229, 229, 229); Link = [System.Drawing.Color]::FromArgb(0, 95, 184) }
}
$script:FontTitle = [System.Drawing.Font]::new('Segoe UI Semibold', 11)
$script:FontText = [System.Drawing.Font]::new('Segoe UI', 9.5)
$script:FontBold = [System.Drawing.Font]::new('Segoe UI Semibold', 9.5)
$script:FontSmall = [System.Drawing.Font]::new('Segoe UI', 8.5)
$script:Brushes = @{}
foreach ($name in @('Fore', 'Dim', 'Track', 'Link')) { $script:Brushes[$name] = [System.Drawing.SolidBrush]::new($script:Theme[$name]) }
foreach ($name in @('gruen', 'gelb', 'rot')) { $script:Brushes[$name] = [System.Drawing.SolidBrush]::new($script:Colors[$name].Back) }

$script:Form = New-Object System.Windows.Forms.Form
$script:Form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$script:Form.ShowInTaskbar = $false
$script:Form.TopMost = $true
$script:Form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$script:Form.BackColor = $script:Theme.Back
$script:Form.KeyPreview = $true
$script:Form.Width = [int](Px 340)
$script:Form.Height = [int](Px 200)
$script:Form.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($script:Form, $true, $null)

function Get-PopupHeight {
    $rows = [math]::Max(1, @($script:View.Rows).Count)
    $height = 52 + $rows * 62 + 46
    if ($script:Note) { $height += 40 }
    return [int](Px $height)
}

function Draw-Popup([System.Drawing.Graphics]$G) {
    $G.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $G.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $now = Get-Date
    $width = [single]$script:Form.ClientSize.Width
    $pad = Px 18
    $inner = [single]($width - 2 * $pad)

    $G.DrawString('Claude · Nutzungslimits', $script:FontTitle, $script:Brushes.Fore, $pad, (Px 14))
    $closeSize = $G.MeasureString('×', $script:FontTitle)
    $script:CloseRect = [System.Drawing.RectangleF]::new($width - $pad - $closeSize.Width, (Px 14), $closeSize.Width, $closeSize.Height)
    $G.DrawString('×', $script:FontTitle, $script:Brushes.Dim, $script:CloseRect.X, $script:CloseRect.Y)

    $y = Px 52
    $rows = @($script:View.Rows)
    if ($rows.Count -eq 0) {
        $G.DrawString('Noch keine Daten. Siehe Hinweis unten.', $script:FontText, $script:Brushes.Dim, $pad, $y)
        $y += Px 62
    }
    foreach ($row in $rows) {
        $G.DrawString($row.Name, $script:FontText, $script:Brushes.Fore, $pad, $y)
        $percent = '{0:0} %' -f $row.Percent
        $percentSize = $G.MeasureString($percent, $script:FontBold)
        $G.DrawString($percent, $script:FontBold, $script:Brushes.Fore, ($width - $pad - $percentSize.Width), $y)

        $barY = [single]($y + (Px 24))
        $barHeight = Px 6
        $G.FillRectangle($script:Brushes.Track, $pad, $barY, $inner, $barHeight)
        $fill = [single]([math]::Min(1.0, [math]::Max(0.0, $row.Percent / 100.0)) * $inner)
        if ($fill -gt 0) { $G.FillRectangle($script:Brushes[(Get-Severity $row.Percent)], $pad, $barY, $fill, $barHeight) }

        if ($row.IsReset) { $sub = 'zurückgesetzt, noch nicht neu gemessen' } else { $sub = Format-Reset $row.ResetsAt $now }
        $G.DrawString($sub, $script:FontSmall, $script:Brushes.Dim, $pad, [single]($barY + (Px 10)))
        $y += Px 62
    }

    if ($script:Note) {
        $G.DrawString($script:Note, $script:FontSmall, $script:Brushes.Dim, [System.Drawing.RectangleF]::new($pad, $y, $inner, (Px 36)))
        $y += Px 40
    }

    $line = [System.Drawing.Pen]::new($script:Theme.Line)
    $G.DrawLine($line, $pad, $y, ($width - $pad), $y)
    $line.Dispose()
    $footY = [single]($y + (Px 12))
    $G.DrawString((Format-Stand $script:View.At $script:View.Source $now), $script:FontSmall, $script:Brushes.Dim, $pad, $footY)
    $linkText = 'Aktualisieren'
    if ($null -ne $script:Pending) { $linkText = 'Frage ab …' }
    $linkSize = $G.MeasureString($linkText, $script:FontSmall)
    $script:RefreshRect = [System.Drawing.RectangleF]::new(($width - $pad - $linkSize.Width), $footY, $linkSize.Width, $linkSize.Height)
    $G.DrawString($linkText, $script:FontSmall, $script:Brushes.Link, $script:RefreshRect.X, $script:RefreshRect.Y)
}

function Show-Popup {
    $script:Form.Height = Get-PopupHeight
    $area = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
    $script:Form.Left = [int]($area.Right - $script:Form.Width - (Px 12))
    $script:Form.Top = [int]($area.Bottom - $script:Form.Height - (Px 12))
    $script:Form.Show()
    $script:Form.Activate()
    $script:Form.Invalidate()
}

# ---------------------------------------------------------------------------
# Ablauf
# ---------------------------------------------------------------------------

function Update-View {
    $now = Get-Date
    $merged = Merge-Sources $script:Live $script:Bridge
    if ($null -eq $merged) {
        $script:View = [pscustomobject]@{ Rows = @(); At = $null; Source = '' }
    } else {
        $script:View = [pscustomobject]@{ Rows = (Get-CurrentRows $merged.Rows $now); At = $merged.At; Source = $merged.Source }
    }
    $max = Get-MaxPercent $script:View.Rows
    if ($null -eq $max) {
        Set-TrayIcon '?' 'grau'
    } elseif ($max -ge 100) {
        Set-TrayIcon '!' 'rot'
    } else {
        Set-TrayIcon ('{0:0}' -f [math]::Floor($max)) (Get-Severity $max)
    }
    $script:Notify.Text = Get-TooltipText $script:View.Rows
    if ($script:Note -ne $script:LoggedNote) {
        if ($script:Note) { Write-Log "Hinweis: $($script:Note)" }
        $script:LoggedNote = $script:Note
    }
    if ($script:Form.Visible) {
        $script:Form.Height = Get-PopupHeight
        $script:Form.Invalidate()
    }
}

function Request-Refresh {
    $script:NextLive = Get-Date
    $script:BridgeStamp = [datetime]::MinValue
    Invoke-Tick
    if ($script:Form.Visible) { $script:Form.Invalidate() }
}

function Invoke-Tick {
    try {
        $changed = Complete-LiveQuery
        if (Update-Bridge) { $changed = $true }
        if ($null -eq $script:Pending -and (Get-Date) -ge $script:NextLive) { Start-LiveQuery }
        $minute = (Get-Date).ToString('yyyyMMddHHmm')
        if ($changed -or $minute -ne $script:LastMinute) {
            $script:LastMinute = $minute
            Update-View
        }
    } catch {
        Write-Log "Fehler: $($_.Exception.Message)"
    }
}

$script:Notify = New-Object System.Windows.Forms.NotifyIcon
$script:Notify.Text = 'Claude-Limits'
Set-TrayIcon '?' 'grau'
$script:Notify.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$itemRefresh = $menu.Items.Add('Jetzt aktualisieren')
$itemRefresh.Add_Click({ Request-Refresh })
$itemWeb = $menu.Items.Add('Nutzung auf claude.ai öffnen')
$itemWeb.Add_Click({ Start-Process 'https://claude.ai/settings/usage' })
$itemLog = $menu.Items.Add('Protokoll öffnen')
$itemLog.Add_Click({ if (Test-Path -LiteralPath $script:LogFile) { Start-Process -FilePath 'notepad.exe' -ArgumentList "`"$($script:LogFile)`"" } })
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$itemExit = $menu.Items.Add('Beenden')
$itemExit.Add_Click({ [System.Windows.Forms.Application]::Exit() })
$script:Notify.ContextMenuStrip = $menu

$script:Notify.Add_MouseClick({
    param($sender, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    if ($script:Form.Visible) { $script:Form.Hide(); return }
    # Der Klick aufs Symbol schließt das Fenster schon über Deactivate.
    if (((Get-Date) - $script:HiddenAt).TotalMilliseconds -lt 400) { return }
    Show-Popup
})
$script:Form.Add_Deactivate({ $script:Form.Hide(); $script:HiddenAt = Get-Date })
$script:Form.Add_KeyDown({ param($sender, $e) if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape) { $script:Form.Hide() } })
$script:Form.Add_Paint({
    param($sender, $e)
    try { Draw-Popup $e.Graphics } catch { Write-Log "Zeichnen: $($_.Exception.Message)" }
})
$script:Form.Add_MouseClick({
    param($sender, $e)
    $point = [System.Drawing.PointF]::new($e.X, $e.Y)
    if ($script:CloseRect.Contains($point)) { $script:Form.Hide() }
    elseif ($script:RefreshRect.Contains($point)) { Request-Refresh }
})

$script:Timer = New-Object System.Windows.Forms.Timer
$script:Timer.Interval = 2000
$script:Timer.Add_Tick({ Invoke-Tick })
$script:Timer.Start()

$script:PromoteTimer = New-Object System.Windows.Forms.Timer
$script:PromoteTimer.Interval = 8000
$script:PromoteTimer.Add_Tick({ $script:PromoteTimer.Stop(); Set-IconPromoted })
$script:PromoteTimer.Start()

Invoke-Tick

try {
    [System.Windows.Forms.Application]::Run()
} finally {
    $script:Timer.Stop()
    $script:Notify.Visible = $false
    $script:Notify.Dispose()
    if ($script:IconHandle -ne [IntPtr]::Zero) { [void][ClaudeLimits.Native]::DestroyIcon($script:IconHandle) }
    $script:Http.Dispose()
    $script:Mutex.ReleaseMutex()
    Write-Log 'Beendet.'
}
