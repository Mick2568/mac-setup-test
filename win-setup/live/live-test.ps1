#requires -Version 5.1
# Windows DNS 檢查與修復實測：只在 GitHub Actions 的 Windows 測試機執行。
# 會安裝官方 Clash Verge（2.5.10／2.6.0）、寫測試設定、暫時安裝斷網守護與名稱解析規則；
# 一般電腦與 Mick 的電腦不可執行。用法：powershell -ExecutionPolicy Bypass -File win-setup\live\live-test.ps1
[CmdletBinding()]
param(
    [string]$SourceDir = '',
    [string]$JsonFile = '',
    [string]$GuardExe = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }

# 如果不是 GitHub Actions 測試機，什麼都不做就結束。
if ($env:GITHUB_ACTIONS -ne 'true') {
    Write-Host '只能在 GitHub Actions 的 Windows 测试机执行。'
    exit 2
}

# ---------- 路徑、版本與狀態 ----------
$script:RepoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$script:LiveDir = (Resolve-Path -LiteralPath $PSScriptRoot).Path
function Resolve-InputPath([string]$Value, [string]$Default) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return (Resolve-Path -LiteralPath $Default).Path }
    return (Resolve-Path -LiteralPath $Value).Path
}
$script:SourceDir = Resolve-InputPath $SourceDir (Join-Path $script:RepoRoot 'win-setup\src')
$script:JsonFile = Resolve-InputPath $JsonFile (Join-Path $script:RepoRoot 'net-guard\src\Json.cs')
$script:GuardSource = Resolve-InputPath $GuardExe (Join-Path $script:RepoRoot 'worker\downloads\TWMac-NetGuard.exe')
$script:LiveDnsSource = Join-Path $script:LiveDir 'LiveDns.cs'
$script:ClashVersion = if ([string]::IsNullOrWhiteSpace($env:LIVE_CLASH_VERSION)) { '2.6.0' } else { $env:LIVE_CLASH_VERSION.Trim() }
# 2.6.0 指紋取自 win-setup/src/Pins.cs；2.5.10 取自官方 GitHub v2.5.10 發布頁 asset digest。
$script:ClashFiles = @{
    '2.5.10' = @{
        File = 'Clash.Verge_2.5.10_x64-setup.exe'
        Url = 'https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.5.10/Clash.Verge_2.5.10_x64-setup.exe'
        Sha256 = '929da9303b643b80ce309ab29f618e37a5562f515d1fa55ebf5b86c822504450'
    }
    '2.6.0' = @{
        File = 'Clash.Verge_2.6.0_x64-setup.exe'
        Url = 'https://github.com/clash-verge-rev/clash-verge-rev/releases/download/v2.6.0/Clash.Verge_2.6.0_x64-setup.exe'
        Sha256 = '11c0acb973993910d49c85a6f8d3039372f4c88ddb64417005afc056656e93c0'
    }
}
$script:ClashDir = Join-Path $env:ProgramFiles 'Clash Verge'
$script:ClashExe = Join-Path $script:ClashDir 'clash-verge.exe'
$script:ClashService = 'clash_verge_service'
$script:ClashDataDir = Join-Path $env:APPDATA 'io.github.clash-verge-rev.clash-verge-rev'
$script:VergeYaml = Join-Path $script:ClashDataDir 'verge.yaml'
$script:ConfigYaml = Join-Path $script:ClashDataDir 'config.yaml'
$script:EffectiveYaml = Join-Path $script:ClashDataDir 'clash-verge.yaml'
$script:ProfilesYaml = Join-Path $script:ClashDataDir 'profiles.yaml'
$script:ProfilesDir = Join-Path $script:ClashDataDir 'profiles'
$script:LocalProfileUid = 'Ltwmaclivedns'
$script:MergeUid = 'Mtwmaclivedns'
$script:GuardInstalledExe = Join-Path $env:ProgramFiles 'TWMAC NetGuard\NetGuard.exe'
$script:GuardService = 'TwmacNetGuard'
$script:NrptKey = ''
$script:DnsResponderJob = $null
$script:GuardAttempted = $false
$script:LiveDnsExe = ''
$script:Limited = $false # $true＝用一般權限開 Clash 與 LiveDns（客人的情況）
$script:Pass = 0
$script:Fail = 0
$script:Started = Get-Date
$script:Deadline = $script:Started.AddSeconds(1080)
$script:Temp = Join-Path $env:TEMP ('twmac-dns-live-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $script:Temp | Out-Null

# ---------- 共用小工具 ----------
function Add-Pass([string]$Name) {
    $script:Pass += 1
    Write-Host ('PASS ' + $Name)
}
function Add-Fail([string]$Name) {
    $script:Fail += 1
    Write-Host ('FAIL ' + $Name)
}
function Test-Check([bool]$Condition, [string]$Name, [string]$Detail = '') {
    if ($Condition) { Add-Pass $Name }
    elseif ($Detail -ne '') { Add-Fail ($Name + '（' + $Detail + '）') }
    else { Add-Fail $Name }
}
function Get-RemainingSeconds {
    $left = [int][Math]::Floor(($script:Deadline - (Get-Date)).TotalSeconds)
    if ($left -lt 0) { return 0 }
    return $left
}
function Limit-Seconds([int]$Wanted) {
    $left = Get-RemainingSeconds
    if ($left -lt 5) { return 5 }
    if ($Wanted -gt $left) { return $left }
    return $Wanted
}
function Join-ProcessArguments([string[]]$Arguments) {
    $parts = @()
    foreach ($item in $Arguments) {
        $text = [string]$item
        if ($text -eq '') { $parts += '""' }
        elseif ($text -match '[\s"]') { $parts += ('"' + ($text -replace '"', '\"') + '"') }
        else { $parts += $text }
    }
    return ($parts -join ' ')
}
function Invoke-Process {
    param([string]$FilePath, [string]$ArgumentLine = '', [int]$TimeoutSeconds = 60)
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        return @{ Code = -1; Out = ''; Err = ('找不到檔案：' + $FilePath) }
    }
    $limit = Limit-Seconds $TimeoutSeconds
    $outFile = Join-Path $script:Temp ('out-' + [Guid]::NewGuid().ToString('N') + '.txt')
    $errFile = Join-Path $script:Temp ('err-' + [Guid]::NewGuid().ToString('N') + '.txt')
    try {
        $params = @{
            FilePath = $FilePath; PassThru = $true; NoNewWindow = $true
            RedirectStandardOutput = $outFile; RedirectStandardError = $errFile
        }
        if ($ArgumentLine -ne '') { $params['ArgumentList'] = $ArgumentLine }
        $proc = Start-Process @params
        try { $null = $proc.Handle } catch { }
        $finished = $proc.WaitForExit($limit * 1000)
        if (-not $finished) {
            try { & taskkill.exe /T /F /PID $proc.Id 2>$null | Out-Null } catch { }
            try { [void]$proc.WaitForExit(5000) } catch { }
            $text = ''
            $text = [string](Read-Utf8 $outFile)
            return @{ Code = -2; Out = $text.Trim(); Err = ('逾時 ' + $limit + ' 秒') }
        }
        $text = ''
        $err = ''
        $text = [string](Read-Utf8 $outFile)
        $err = [string](Read-Utf8 $errFile)
        $code = -1
        try { if ($null -ne $proc.ExitCode) { $code = [int]$proc.ExitCode } } catch { }
        return @{ Code = $code; Out = $text.Trim(); Err = $err.Trim() }
    } finally {
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }
}
# 測試機的工作帳號是最高權限；用 runas /trustlevel 降成一般權限，模擬客人點兩下打開。
function Invoke-Limited([string]$FilePath, [string]$ArgumentLine, [int]$TimeoutSeconds) {
    $id = [Guid]::NewGuid().ToString('N')
    $out = Join-Path $script:Temp ('limited-' + $id + '.txt')
    $done = Join-Path $script:Temp ('limited-' + $id + '.done')
    $cmd = Join-Path $script:Temp ('limited-' + $id + '.cmd')
    $body = "@echo off`r`n""$FilePath"" $ArgumentLine > ""$out"" 2>&1`r`necho %ERRORLEVEL%> ""$done""`r`n"
    [IO.File]::WriteAllText($cmd, $body, [Text.Encoding]::ASCII)
    $shown = (& runas.exe /trustlevel:0x20000 /machine:amd64 ('cmd.exe /c ' + $cmd) 2>&1 | Out-String).Trim()
    $deadline = (Get-Date).AddSeconds((Limit-Seconds $TimeoutSeconds))
    while ((Get-Date) -lt $deadline -and -not (Test-Path -LiteralPath $done)) { Start-Sleep -Milliseconds 300 }
    if (-not (Test-Path -LiteralPath $done)) { return @{ Code = -2; Out = [string](Read-Utf8 $out); Err = ('一般權限執行逾時 ' + $shown) } }
    Start-Sleep -Milliseconds 200
    return @{ Code = [int]((Read-Utf8 $done).Trim()); Out = ([string](Read-Utf8 $out)).Trim(); Err = '' }
}
function Get-Sha256([string]$Path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $stream = [IO.File]::OpenRead($Path)
        try { $hash = $sha.ComputeHash($stream) } finally { $stream.Dispose() }
        return (($hash | ForEach-Object { $_.ToString('x2') }) -join '')
    } finally { $sha.Dispose() }
}
# 修復時重開的 Clash 會繼承輸出檔，讀的時候要允許別人還開著。
function Read-Utf8([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
        try { return (New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $stream.Dispose() }
    } catch { return $null }
}
function Write-Utf8NoBom([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Test-IsAdmin {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ---------- YAML 讀寫與比對 ----------
function Get-TopLevelYamlValue([string]$Path, [string]$Key) {
    $text = Read-Utf8 $Path
    if ($null -eq $text) { return $null }
    $match = [regex]::Match($text, '(?m)^' + [regex]::Escape($Key) + ':\s*([^\r\n#]+)')
    if (-not $match.Success) { return $null }
    return $match.Groups[1].Value.Trim().Trim("'", '"')
}
function Get-TunYamlValue([string]$Path, [string]$Key) {
    $text = Read-Utf8 $Path
    if ($null -eq $text) { return $null }
    $inline = [regex]::Match($text, '(?m)^tun:\s*\{([^}\r\n]*)\}')
    if ($inline.Success) {
        $m = [regex]::Match($inline.Groups[1].Value, '(?:^|,)\s*' + [regex]::Escape($Key) + '\s*:\s*([^,}\s]+)')
        if ($m.Success) { return $m.Groups[1].Value.Trim().Trim("'", '"') }
    }
    $inTun = $false
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^tun:\s*$') { $inTun = $true; continue }
        if ($inTun -and $line -match '^\S') { $inTun = $false }
        if ($inTun) {
            $match = [regex]::Match($line, '^\s+' + [regex]::Escape($Key) + ':\s*([^\r\n#]+)')
            if ($match.Success) { return $match.Groups[1].Value.Trim().Trim("'", '"') }
        }
    }
    return $null
}
function Set-TopLevelYamlValue([string]$Path, [string]$Key, [string]$Value) {
    $text = Read-Utf8 $Path
    if ($null -eq $text) { throw ('找不到設定檔：' + (Split-Path -Leaf $Path)) }
    $pattern = '(?m)^(' + [regex]::Escape($Key) + ':[ \t]*)([^\r\n#]*?)([ \t]*(?:#[^\r\n]*)?)(?=\r?$)'
    $rx = New-Object System.Text.RegularExpressions.Regex($pattern)
    if (-not $rx.IsMatch($text)) { throw ('設定檔找不到 ' + $Key) }
    $newText = $rx.Replace($text, ('${1}' + $Value + '${3}'), 1)
    Write-Utf8NoBom $Path $newText
}
function Set-TunYamlValue([string]$Path, [string]$Key, [string]$Value) {
    $text = Read-Utf8 $Path
    if ($null -eq $text) { throw ('找不到設定檔：' + (Split-Path -Leaf $Path)) }
    $pattern = '(?m)^([ \t]+' + [regex]::Escape($Key) + ':[ \t]*)([^\r\n#]*?)([ \t]*(?:#[^\r\n]*)?)(?=\r?$)'
    $rx = New-Object System.Text.RegularExpressions.Regex($pattern)
    if (-not $rx.IsMatch($text)) { throw ('設定檔找不到 ' + $Key) }
    $newText = $rx.Replace($text, ('${1}' + $Value + '${3}'), 1)
    Write-Utf8NoBom $Path $newText
}
function ConvertTo-MaskedConfig([string]$Text, [string]$Kind) {
    $lines = $Text -split "`n"
    $out = New-Object System.Collections.Generic.List[string]
    $inTun = $false
    foreach ($line in $lines) {
        $cr = ''
        $body = $line
        if ($body.EndsWith("`r")) { $cr = "`r"; $body = $body.Substring(0, $body.Length - 1) }
        $replaced = $body
        if ($Kind -eq 'verge') {
            if ($body -match '^enable_tun_mode:') { $replaced = '<enable_tun_mode>' }
            elseif ($body -match '^enable_dns_settings:') { $replaced = '<enable_dns_settings>' }
        } else {
            if ($body -match '^tun:\s*$') { $inTun = $true }
            elseif ($inTun -and $body -match '^\S') { $inTun = $false }
            if ($body -match '^ipv6:') { $replaced = '<ipv6>' }
            elseif ($inTun -and $body -match '^[ \t]+strict-route:') { $replaced = '<tun.strict-route>' }
        }
        $out.Add($replaced + $cr)
    }
    return ([string]::Join("`n", $out.ToArray()))
}
function Get-FirstLineDiff([string]$Before, [string]$After) {
    if ($Before -ceq $After) { return '' }
    $a = $Before -split "`n"
    $b = $After -split "`n"
    $count = [Math]::Max($a.Length, $b.Length)
    for ($i = 0; $i -lt $count; $i++) {
        $x = if ($i -lt $a.Length) { $a[$i] } else { '<沒有這行>' }
        $y = if ($i -lt $b.Length) { $b[$i] } else { '<沒有這行>' }
        if ($x -cne $y) { return ('第' + ($i + 1) + '行 前[' + $x + '] 後[' + $y + ']') }
    }
    return ''
}
function Get-ConfigSnapshot {
    return @{ Verge = (Read-Utf8 $script:VergeYaml); Config = (Read-Utf8 $script:ConfigYaml) }
}
function Test-ConfigMaskedEqual([string]$Label, [string]$BeforeVerge, [string]$BeforeConfig) {
    $afterVerge = Read-Utf8 $script:VergeYaml
    $afterConfig = Read-Utf8 $script:ConfigYaml
    Test-Check ($null -ne $afterVerge -and $null -ne $afterConfig) ($Label + ' 修復後 verge.yaml/config.yaml 仍存在')
    if ($null -eq $afterVerge -or $null -eq $afterConfig) { return }
    $mv = ConvertTo-MaskedConfig $BeforeVerge 'verge'
    $nv = ConvertTo-MaskedConfig $afterVerge 'verge'
    $mc = ConvertTo-MaskedConfig $BeforeConfig 'config'
    $nc = ConvertTo-MaskedConfig $afterConfig 'config'
    Test-Check ($mv -ceq $nv) ($Label + ' verge.yaml 除了四項逐行相同') (Get-FirstLineDiff $mv $nv)
    Test-Check ($mc -ceq $nc) ($Label + ' config.yaml 除了四項逐行相同') (Get-FirstLineDiff $mc $nc)
}

# ---------- Clash 設定內容（取自 win-setup/src/ClashSettings.cs） ----------
function Get-CSharpStringArray([string]$Source, [string]$Name) {
    $match = [regex]::Match($Source, 'private\s+static\s+readonly\s+string\[\]\s+' + [regex]::Escape($Name) + '\s*=\s*\{(?<body>[\s\S]*?)\};')
    if (-not $match.Success) { throw ('ClashSettings 找不到 ' + $Name) }
    $lines = @()
    foreach ($line in ($match.Groups['body'].Value -split "`r?`n")) {
        $literal = [regex]::Match($line, '^\s*"((?:\\.|[^"\\])*)"')
        if ($literal.Success) { $lines += [regex]::Unescape($literal.Groups[1].Value) }
    }
    if ($lines.Count -eq 0) { throw ('ClashSettings ' + $Name + ' 是空的') }
    return $lines
}
function Get-ClashSettingsContent {
    $path = Join-Path $script:SourceDir 'ClashSettings.cs'
    $source = Read-Utf8 $path
    if ($null -eq $source) { throw '找不到 ClashSettings.cs' }
    $verge = @(Get-CSharpStringArray $source 'Verge')
    $clash = @(Get-CSharpStringArray $source 'Clash')
    $bytes = New-Object byte[] 16
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $secret = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    return @{
        Verge = (($verge -join "`n") + "`n")
        Config = (($clash -join "`n") + "`nsecret: '" + $secret + "'`n")
    }
}
function Write-ProfilesYaml([bool]$WithMerge) {
    $text = "# Profiles Config for Clash Verge`n`ncurrent: $($script:LocalProfileUid)`nitems:`n"
    if ($WithMerge) {
        $text += "- uid: $($script:MergeUid)`n  type: merge`n  name: live-merge`n  file: $($script:MergeUid).yaml`n"
    }
    $text += "- uid: $($script:LocalProfileUid)`n  type: local`n  name: live-local`n  file: $($script:LocalProfileUid).yaml`n  updated: 1767225600`n"
    if ($WithMerge) { $text += "  option:`n    merge: $($script:MergeUid)`n" }
    Write-Utf8NoBom $script:ProfilesYaml $text
}
function Write-LocalProfile {
    $yaml = @"
mode: rule
dns:
  enable: true
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  ipv6: false
  nameserver:
    - 1.1.1.1
    - 8.8.8.8
rules:
  - MATCH,DIRECT
"@
    Write-Utf8NoBom (Join-Path $script:ProfilesDir ($script:LocalProfileUid + '.yaml')) ($yaml + "`n")
}
function Write-MergeProfile([string]$Yaml) {
    Write-Utf8NoBom (Join-Path $script:ProfilesDir ($script:MergeUid + '.yaml')) $Yaml
}
function Initialize-ClashSettings {
    New-Item -ItemType Directory -Force -Path $script:ClashDataDir | Out-Null
    New-Item -ItemType Directory -Force -Path $script:ProfilesDir | Out-Null
    $content = Get-ClashSettingsContent
    Write-Utf8NoBom $script:VergeYaml $content.Verge
    Write-Utf8NoBom $script:ConfigYaml $content.Config
    Write-ProfilesYaml $false
    Write-LocalProfile
    Remove-Item -LiteralPath (Join-Path $script:ProfilesDir ($script:MergeUid + '.yaml')) -Force -ErrorAction SilentlyContinue
}

# ---------- Clash 程序與網卡 ----------
function Test-ProcessRunning([string[]]$Names) {
    foreach ($name in $Names) {
        if (@(Get-Process -Name $name -ErrorAction SilentlyContinue).Count -gt 0) { return $true }
    }
    return $false
}
function Test-TunAdapter {
    try {
        foreach ($adapter in @(Get-NetAdapter -ErrorAction SilentlyContinue)) {
            if ($adapter.Status -ne 'Up') { continue }
            $text = [string]$adapter.Name + '|' + [string]$adapter.InterfaceDescription
            if ($text -match '(?i)Mihomo|Meta Tunnel|Clash') { return $true }
        }
    } catch { }
    return $false
}
function Get-ClashCorePid {
    foreach ($name in @('verge-mihomo', 'verge-mihomo-alpha')) {
        $found = @(Get-Process -Name $name -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($found.Count -gt 0) { return [int]$found[0].Id }
    }
    return 0
}
function Ensure-ClashService {
    $service = Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue
    if ($null -eq $service) { return $false }
    if ($service.Status -eq 'Running') { return $true }
    try { & sc.exe start $script:ClashService 2>$null | Out-Null } catch { }
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $service = Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue
        if ($null -ne $service -and $service.Status -eq 'Running') { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Stop-ClashApp {
    foreach ($proc in @(Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) {
        try { [void]$proc.CloseMainWindow() } catch { }
    }
    for ($i = 0; $i -lt 12 -and @(Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue).Count -gt 0; $i++) {
        Start-Sleep -Milliseconds 250
    }
    foreach ($proc in @(Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) {
        try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch { }
    }
    $deadline = (Get-Date).AddSeconds(10)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-ProcessRunning @('clash-verge'))) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return (-not (Test-ProcessRunning @('clash-verge')))
}
function Stop-ClashCore {
    [void](Stop-ClashApp)
    $service = Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue
    if ($null -ne $service -and $service.Status -ne 'Stopped') {
        try { & sc.exe stop $script:ClashService 2>$null | Out-Null } catch { }
        $deadline = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $deadline) {
            $service = Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue
            if ($null -eq $service -or $service.Status -eq 'Stopped') { break }
            Start-Sleep -Milliseconds 500
        }
    }
    foreach ($proc in @(Get-Process -Name 'verge-mihomo', 'verge-mihomo-alpha' -ErrorAction SilentlyContinue)) {
        try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch { }
    }
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-TunAdapter) -and -not (Test-ProcessRunning @('verge-mihomo', 'verge-mihomo-alpha'))) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Start-ClashAndWait([int]$OldCorePid, [int]$TimeoutSeconds = 50, [bool]$ExpectTun = $true) {
    if (-not (Test-Path -LiteralPath $script:ClashExe -PathType Leaf)) { return $false }
    if (-not (Ensure-ClashService)) { return $false }
    if (-not (Test-ProcessRunning @('clash-verge'))) {
        if ($script:Limited) { & runas.exe /trustlevel:0x20000 /machine:amd64 ('"' + $script:ClashExe + '"') | Out-Null }
        else { Start-Process -FilePath $script:ClashExe -WorkingDirectory $script:ClashDir | Out-Null }
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $app = Test-ProcessRunning @('clash-verge')
        $core = Get-ClashCorePid
        $tun = Test-TunAdapter
        $changed = ($core -gt 0) -and (($OldCorePid -le 0) -or ($core -ne $OldCorePid))
        if ($app -and $changed -and ($tun -eq $ExpectTun)) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Start-ClashWithTun([int]$TimeoutSeconds = 50) {
    return (Start-ClashAndWait 0 $TimeoutSeconds $true)
}

# ---------- 獨立查詢（系統解析與旁路 UDP 53） ----------
function Invoke-ResolveRandom {
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    $name = 'live-' + [Guid]::NewGuid().ToString('N').Substring(0, 16) + '.example.com'
    $job = Start-Job -ScriptBlock {
        param($QueryName)
        try {
            $records = @(Resolve-DnsName -Name $QueryName -Type A -DnsOnly -QuickTimeout -ErrorAction Stop)
            $ips = @($records | Where-Object { $_.Type -eq 'A' } | ForEach-Object { [string]$_.IPAddress })
            return ($ips -join ',')
        } catch { return '' }
    } -ArgumentList $name
    $null = Wait-Job -Job $job -Timeout 12
    $ips = ''
    if ($job.State -eq 'Completed') { $ips = [string](@(Receive-Job -Job $job -ErrorAction SilentlyContinue) -join '') }
    else { Stop-Job -Job $job -ErrorAction SilentlyContinue }
    Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
    return @{ Name = $name; Ips = $ips.Trim() }
}
function Test-FakeIpString([string]$Ips) { return ($Ips -match '(^|,)198\.1[89]\.') }
function Wait-FakeIp([int]$Seconds = 25) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $q = Invoke-ResolveRandom
        $shown = if ($q.Ips) { $q.Ips } else { '(沒有回答)' }
        Write-Host ('隨機查詢 ' + $q.Name + ' -> ' + $shown)
        if (Test-FakeIpString $q.Ips) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Test-FakeIpNow([string]$Label) {
    $q = Invoke-ResolveRandom
    $shown = if ($q.Ips) { $q.Ips } else { '(沒有回答)' }
    Write-Host ('獨立查詢 [' + $Label + '] ' + $q.Name + ' -> ' + $shown)
    $ok = Test-FakeIpString $q.Ips
    Test-Check $ok ($Label + '：Resolve-DnsName 隨機網址拿到 198.18') ('實際 ' + $shown)
    return $ok
}
function Get-PhysicalDnsTargets {
    $adapters = @()
    try { $adapters = @(Get-NetAdapter -Physical -ErrorAction Stop) } catch { $adapters = @() }
    if ($adapters.Count -eq 0) {
        try {
            $adapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
                $_.Status -eq 'Up' -and $_.InterfaceType -ne 24 -and $_.InterfaceType -ne 131 -and
                (([string]$_.Name + ' ' + [string]$_.InterfaceDescription) -notmatch '(?i)Mihomo|Meta Tunnel|Clash|Wintun|Tailscale|WireGuard|OpenVPN|TAP|ZeroTier|Loopback|vEthernet')
            })
        } catch { $adapters = @() }
    }
    $targets = @()
    foreach ($adapter in $adapters) {
        if ($adapter.Status -ne 'Up') { continue }
        $text = [string]$adapter.Name + ' ' + [string]$adapter.InterfaceDescription
        if ($text -match '(?i)Mihomo|Meta Tunnel|Clash|Wintun|Tailscale|WireGuard|Loopback') { continue }
        $ips = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' })
        if ($ips.Count -eq 0) { continue }
        $sourceIp = [string]$ips[0].IPAddress
        $dnsServers = @()
        try {
            $dnsServers = @(Get-DnsClientServerAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                ForEach-Object { $_.ServerAddresses } | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -Unique)
        } catch { $dnsServers = @() }
        foreach ($server in $dnsServers) {
            $targets += [pscustomobject]@{ Adapter = [string]$adapter.Name; SourceIp = $sourceIp; Server = [string]$server }
        }
    }
    return $targets
}
function New-DnsQuery([string]$Name, [int]$Id) {
    $stream = New-Object System.IO.MemoryStream
    $writer = New-Object System.IO.BinaryWriter($stream)
    $writer.Write([byte](($Id -shr 8) -band 255))
    $writer.Write([byte]($Id -band 255))
    $writer.Write([byte]1); $writer.Write([byte]0)
    $writer.Write([byte]0); $writer.Write([byte]1)
    $writer.Write([byte]0); $writer.Write([byte]0)
    $writer.Write([byte]0); $writer.Write([byte]0)
    $writer.Write([byte]0); $writer.Write([byte]0)
    foreach ($label in $Name.Split('.')) {
        $bytes = [Text.Encoding]::ASCII.GetBytes($label)
        $writer.Write([byte]$bytes.Length)
        $writer.Write($bytes, 0, $bytes.Length)
    }
    $writer.Write([byte]0)
    $writer.Write([byte]0); $writer.Write([byte]1)
    $writer.Write([byte]0); $writer.Write([byte]1)
    $writer.Flush()
    return $stream.ToArray()
}
function Test-DnsResponse([byte[]]$Bytes, [int]$Id) {
    if ($null -eq $Bytes -or $Bytes.Length -lt 12) { return $false }
    $replyId = ([int]$Bytes[0] -shl 8) -bor [int]$Bytes[1]
    if ($replyId -ne $Id) { return $false }
    return (($Bytes[2] -band 0x80) -ne 0)
}
function Invoke-BypassTarget($Target) {
    $answered = $false
    $name = 'live-' + [Guid]::NewGuid().ToString('N').Substring(0, 16) + '.example.com'
    $id = Get-Random -Minimum 1 -Maximum 65535
    $query = New-DnsQuery $name $id
    $udp = $null
    try {
        $udp = New-Object System.Net.Sockets.UdpClient
        $udp.Client.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Target.SourceIp), 0)))
        $udp.Client.ReceiveTimeout = 250
        $serverEnd = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($Target.Server), 53)
        $deadline = [DateTime]::UtcNow.AddMilliseconds(2200)
        $nextSend = [DateTime]::UtcNow
        $sent = 0
        while ([DateTime]::UtcNow -lt $deadline -and -not $answered) {
            if ([DateTime]::UtcNow -ge $nextSend -and $sent -lt 2) {
                [void]$udp.Send($query, $query.Length, $serverEnd)
                $sent += 1
                $nextSend = [DateTime]::UtcNow.AddMilliseconds(900)
            }
            try {
                $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $data = $udp.Receive([ref]$remote)
                if (Test-DnsResponse $data $id) { $answered = $true }
            } catch [System.Net.Sockets.SocketException] { }
        }
    } catch {
    } finally {
        if ($null -ne $udp) { try { $udp.Close() } catch { } }
    }
    return @{ Answered = $answered }
}
function Invoke-BypassProbe([string]$Label) {
    $targets = @(Get-PhysicalDnsTargets)
    if ($targets.Count -eq 0) {
        Write-Host ('旁路查詢 [' + $Label + ']：找不到實體網卡或 DNS')
        return @{ Answered = $false; HasTargets = $false }
    }
    $any = $false
    foreach ($target in $targets) {
        $result = Invoke-BypassTarget $target
        $state = if ($result.Answered) { '有回答（洩露）' } else { '沒有回答' }
        Write-Host ('旁路查詢 [' + $Label + ']：' + $target.Adapter + ' 來源 ' + $target.SourceIp + ' -> DNS ' + $target.Server + ' = ' + $state)
        if ($result.Answered) { $any = $true }
    }
    return @{ Answered = $any; HasTargets = $true }
}
function Test-BypassExpect([string]$Label, [bool]$ExpectAnswer) {
    $probe = Invoke-BypassProbe $Label
    Test-Check $probe.HasTargets ($Label + '：有實體網卡與 DNS 可問')
    if ($ExpectAnswer) {
        Test-Check ($probe.HasTargets -and $probe.Answered) ($Label + '：獨立旁路查詢真的有回答') '沒有回答'
    } else {
        Test-Check ($probe.HasTargets -and (-not $probe.Answered)) ($Label + '：獨立旁路查詢沒有回答') '有回答'
    }
    return $probe
}

# ---------- LiveDns 編譯、執行與解析 ----------
function Build-LiveDns {
    $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) { throw ('找不到內建 csc：' + $csc) }
    if (-not (Test-Path -LiteralPath $script:LiveDnsSource -PathType Leaf)) { throw '找不到 LiveDns.cs' }
    if (-not (Test-Path -LiteralPath $script:JsonFile -PathType Leaf)) { throw '找不到 net-guard/src/Json.cs' }
    $sources = @(Get-ChildItem -LiteralPath $script:SourceDir -Filter '*.cs' -File |
        Where-Object { $_.Name -ne 'Program.cs' } | Sort-Object FullName | ForEach-Object { $_.FullName })
    if ($sources.Count -eq 0) { throw '來源資料夾沒有 .cs' }
    $exe = Join-Path $script:Temp 'LiveDns.exe'
    $cscArgs = @('/nologo', '/langversion:5', '/codepage:65001', '/warn:4', '/optimize+', '/platform:x64',
        '/target:exe', ('/out:' + $exe), ('/win32manifest:' + (Join-Path $script:RepoRoot 'win-setup\app.manifest')), '/r:System.Core.dll', '/r:System.ServiceProcess.dll',
        '/r:System.Drawing.dll', '/r:System.Windows.Forms.dll') + $sources + @($script:JsonFile, $script:LiveDnsSource)
    $result = Invoke-Process -FilePath $csc -ArgumentLine (Join-ProcessArguments $cscArgs) -TimeoutSeconds 90
    Write-Host '--- 編譯 LiveDns'
    if ($result.Out) { Write-Host $result.Out }
    if ($result.Err) { Write-Host $result.Err }
    Test-Check ($result.Code -eq 0 -and (Test-Path -LiteralPath $exe -PathType Leaf)) 'LiveDns.cs 編譯成功' ('結束碼 ' + $result.Code)
    if ($result.Code -ne 0) { return $null }
    return $exe
}
function Invoke-LiveDns {
    param([string]$Label, [string[]]$Arguments, [int]$TimeoutSeconds = 120)
    if ($script:Limited) { $result = Invoke-Limited $script:LiveDnsExe (Join-ProcessArguments $Arguments) $TimeoutSeconds }
    else { $result = Invoke-Process -FilePath $script:LiveDnsExe -ArgumentLine (Join-ProcessArguments $Arguments) -TimeoutSeconds $TimeoutSeconds }
    Write-Host ('--- LiveDns ' + $Label + '（結束碼 ' + $result.Code + '）')
    if ($result.Out) { Write-Host $result.Out }
    if ($result.Err) { Write-Host ('stderr: ' + $result.Err) }
    $parsed = @{
        Label = $Label; ProcessCode = $result.Code
        Items = @('Missing', 'Missing', 'Missing', 'Missing', 'Missing', 'Missing', 'Missing')
        Outcome = ''; ShortCode = ''; Occupied = ''; Summary = ''
    }
    foreach ($line in ($result.Out -split "`r?`n")) {
        if ($line -match '^ITEM([1-7])=(Waiting|Running|Good|Bad)$') {
            $parsed.Items[[int]$Matches[1] - 1] = $Matches[2]
        } elseif ($line -match '^OUTCOME=([A-Za-z]+)$') { $parsed.Outcome = $Matches[1] }
        elseif ($line -match '^CODE=(.*)$') { $parsed.ShortCode = $Matches[1].Trim() }
        elseif ($line -match '^OCCUPIED=(.*)$') { $parsed.Occupied = $Matches[1].Trim() }
        elseif ($line -match '^SUMMARY=(.*)$') { $parsed.Summary = $Matches[1] }
    }
    Test-Check ($result.Code -eq 0) ($Label + ' LiveDns 結束碼固定 0') ('實際 ' + $result.Code)
    return $parsed
}
function Show-Seven([string]$Label, $Parsed) {
    $parts = @()
    for ($i = 0; $i -lt 7; $i++) { $parts += ((($i + 1).ToString()) + '=' + $Parsed.Items[$i]) }
    Write-Host ('七項結果 [' + $Label + ']：' + ($parts -join ' '))
}
function Test-ItemsEqual([string]$Label, $Parsed, [string[]]$Expected) {
    for ($i = 0; $i -lt 7; $i++) {
        $got = $Parsed.Items[$i]
        Test-Check ($got -eq $Expected[$i]) ($Label + ' 第' + ($i + 1) + '項=' + $Expected[$i]) ('實際 ' + $got)
    }
}
function Test-Item([string]$Label, $Parsed, [int]$Index, [string]$Want) {
    $got = $Parsed.Items[$Index - 1]
    Test-Check ($got -eq $Want) ($Label + ' 第' + $Index + '項=' + $Want) ('實際 ' + $got)
}
function Test-Outcome([string]$Label, $Parsed, [string]$Want) {
    Test-Check ($Parsed.Outcome -eq $Want) ($Label + ' 結論=' + $Want) ('實際 ' + $Parsed.Outcome)
}
function Test-ShortCode([string]$Label, $Parsed, [string]$Want) {
    Test-Check ($Parsed.ShortCode -eq $Want) ($Label + ' 故障代號=' + $Want) ('實際 ' + $Parsed.ShortCode)
}
function Test-CheckClean([string]$Label) {
    $parsed = Invoke-LiveDns ($Label + ' 修復後 check') @('check') 90
    Show-Seven ($Label + ' 修復後 check') $parsed
    Test-ItemsEqual ($Label + ' 修復後 check') $parsed @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome ($Label + ' 修復後 check') $parsed 'Clean'
}
function Test-EffectiveConfig([string]$Label, [string]$Ipv6, [string]$Strict, [string]$TunMode, [string]$DnsSettings) {
    $effective = if (Test-Path -LiteralPath $script:EffectiveYaml) { $script:EffectiveYaml } else { $script:ConfigYaml }
    $gotIpv6 = Get-TopLevelYamlValue $effective 'ipv6'
    $gotStrict = Get-TunYamlValue $effective 'strict-route'
    $gotTun = Get-TopLevelYamlValue $script:VergeYaml 'enable_tun_mode'
    $gotDns = Get-TopLevelYamlValue $script:VergeYaml 'enable_dns_settings'
    Test-Check ($gotIpv6 -eq $Ipv6) ($Label + ' 實際 IPv6=' + $Ipv6) ('實際 ' + $gotIpv6)
    Test-Check ($gotStrict -eq $Strict) ($Label + ' 實際嚴格路由=' + $Strict) ('實際 ' + $gotStrict)
    Test-Check ($gotTun -eq $TunMode) ($Label + ' verge 虛擬網卡=' + $TunMode) ('實際 ' + $gotTun)
    Test-Check ($gotDns -eq $DnsSettings) ($Label + ' verge DNS 覆寫=' + $DnsSettings) ('實際 ' + $gotDns)
}

# ---------- 安裝 Clash ----------
function Install-ClashService {
    $installer = Join-Path $script:ClashDir 'resources\clash-verge-service-install.exe'
    $core = Join-Path $script:ClashDir 'verge-mihomo.exe'
    $alpha = Join-Path $script:ClashDir 'verge-mihomo-alpha.exe'
    foreach ($file in @($installer, $core, $alpha)) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            Add-Fail ('Clash 服務安裝缺少檔案：' + (Split-Path -Leaf $file))
            return $false
        }
    }
    $coreSha = Get-Sha256 $core
    $alphaSha = Get-Sha256 $alpha
    $argsLine = '--install-service --install-core "' + $core + '" --sha256 "' + $coreSha +
        '" --install-core "' + $alpha + '" --sha256 "' + $alphaSha + '"'
    $result = Invoke-Process -FilePath $installer -ArgumentLine $argsLine -TimeoutSeconds 120
    $serviceExists = $null -ne (Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue)
    Test-Check ($result.Code -eq 0 -and $serviceExists) 'Clash 背景服務安裝完成' ('結束碼 ' + $result.Code + ' 服務存在=' + $serviceExists + ' ' + $result.Err)
    if ($result.Code -ne 0 -or -not $serviceExists) { return $false }
    $sc = Join-Path $env:SystemRoot 'System32\sc.exe'
    $r1 = Invoke-Process -FilePath $sc -ArgumentLine ('config ' + $script:ClashService + ' start= demand') -TimeoutSeconds 30
    $r2 = Invoke-Process -FilePath $sc -ArgumentLine ('start ' + $script:ClashService) -TimeoutSeconds 30
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        $service = Get-Service -Name $script:ClashService -ErrorAction SilentlyContinue
        if ($null -ne $service -and $service.Status -eq 'Running') {
            Add-Pass 'Clash 背景服務正在執行'
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    Add-Fail 'Clash 背景服務沒有啟動' ('設定=' + $r1.Code + ' 啟動=' + $r2.Code)
    return $false
}
function Install-ClashVersion {
    $info = $script:ClashFiles[$script:ClashVersion]
    if ($null -eq $info) {
        Add-Fail ('不支援的 LIVE_CLASH_VERSION：' + $script:ClashVersion)
        return $false
    }
    if (Test-Path -LiteralPath $script:ClashExe) {
        Add-Fail '測試機已有 Clash Verge，拒絕覆寫'
        return $false
    }
    $setup = Join-Path $script:Temp $info.File
    Write-Host ('下載 Clash Verge ' + $script:ClashVersion + '：' + $info.Url)
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($null -eq $curl) { Add-Fail '缺少 curl.exe'; return $false }
    $download = Invoke-Process -FilePath $curl.Source -ArgumentLine (Join-ProcessArguments @('-fsSL', '--retry', '3', '--connect-timeout', '20', '--max-time', '300', '-o', $setup, $info.Url)) -TimeoutSeconds 330
    if ($download.Code -ne 0 -or -not (Test-Path -LiteralPath $setup -PathType Leaf)) {
        Add-Fail '下載 Clash Verge 安裝檔失敗' ('結束碼 ' + $download.Code + ' ' + $download.Err)
        return $false
    }
    $sha = Get-Sha256 $setup
    Test-Check ($sha -eq $info.Sha256) ('Clash Verge ' + $script:ClashVersion + ' 安裝檔指紋相符') ('實際 ' + $sha)
    if ($sha -ne $info.Sha256) { return $false }
    $install = Invoke-Process -FilePath $setup -ArgumentLine ('/S /D=' + $script:ClashDir) -TimeoutSeconds 240
    if ($install.Code -ne 0 -or -not (Test-Path -LiteralPath $script:ClashExe -PathType Leaf)) {
        Add-Fail 'Clash Verge 無聲安裝失敗' ('結束碼 ' + $install.Code)
        return $false
    }
    Add-Pass 'Clash Verge 無聲安裝完成'
    $version = (Get-Item -LiteralPath $script:ClashExe).VersionInfo.ProductVersion
    Write-Host ('Clash Verge 版本：' + $version)
    return (Install-ClashService)
}

# ---------- 情境輔助 ----------
function Wait-Condition([scriptblock]$Condition, [int]$Seconds = 30) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return $false
}
function Set-FaultStrictOff {
    $oldPid = Get-ClashCorePid
    [void](Stop-ClashApp)
    Set-TunYamlValue $script:ConfigYaml 'strict-route' 'false'
    $ok = Start-ClashAndWait $oldPid 50 $true
    if ($ok) { $ok = Wait-Condition { (Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'false' } 25 }
    if ($ok) { $ok = Wait-FakeIp 25 }
    return $ok
}
function Set-FaultTunOff {
    $oldPid = Get-ClashCorePid
    [void](Stop-ClashApp)
    Set-TopLevelYamlValue $script:VergeYaml 'enable_tun_mode' 'false'
    $ok = Start-ClashAndWait $oldPid 50 $false
    Start-Sleep -Seconds 2
    return $ok
}
function Set-FaultIpv6On {
    $oldPid = Get-ClashCorePid
    [void](Stop-ClashApp)
    Set-TopLevelYamlValue $script:ConfigYaml 'ipv6' 'true'
    $ok = Start-ClashAndWait $oldPid 50 $true
    if ($ok) { $ok = Wait-Condition { (Get-TopLevelYamlValue $script:EffectiveYaml 'ipv6') -eq 'true' } 25 }
    if ($ok) { $ok = Wait-FakeIp 25 }
    return $ok
}
function Set-FaultOverride {
    $oldPid = Get-ClashCorePid
    [void](Stop-ClashApp)
    Set-TunYamlValue $script:ConfigYaml 'strict-route' 'false'
    Write-MergeProfile "tun:`n  strict-route: false`n"
    Write-ProfilesYaml $true
    $ok = Start-ClashAndWait $oldPid 50 $true
    if ($ok) { $ok = Wait-Condition { (Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'false' } 25 }
    if ($ok) { $ok = Wait-FakeIp 25 }
    return $ok
}
function Restore-AfterOverride {
    $oldPid = Get-ClashCorePid
    [void](Stop-ClashApp)
    Remove-Item -LiteralPath (Join-Path $script:ProfilesDir ($script:MergeUid + '.yaml')) -Force -ErrorAction SilentlyContinue
    Write-ProfilesYaml $false
    Set-TunYamlValue $script:ConfigYaml 'strict-route' 'true'
    $ok = Start-ClashAndWait $oldPid 50 $true
    if ($ok) { $ok = Wait-Condition { (Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'true' } 25 }
    if ($ok) { $ok = Wait-FakeIp 25 }
    return $ok
}
function Restore-BaselineClash {
    Remove-OurNrpt
    [void](Stop-ClashCore)
    Remove-Item -LiteralPath (Join-Path $script:ProfilesDir ($script:MergeUid + '.yaml')) -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $script:ProfilesYaml) { Write-ProfilesYaml $false }
    try {
        if (Test-Path -LiteralPath $script:VergeYaml) {
            Set-TopLevelYamlValue $script:VergeYaml 'enable_tun_mode' 'true'
            Set-TopLevelYamlValue $script:VergeYaml 'enable_dns_settings' 'false'
        }
        if (Test-Path -LiteralPath $script:ConfigYaml) {
            Set-TopLevelYamlValue $script:ConfigYaml 'ipv6' 'false'
            Set-TunYamlValue $script:ConfigYaml 'strict-route' 'true'
        }
    } catch { }
    if (-not (Ensure-ClashService)) { return $false }
    $oldPid = Get-ClashCorePid
    $ok = Start-ClashAndWait $oldPid 50 $true
    if ($ok) { $ok = Wait-Condition { (Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'true' -and (Get-TopLevelYamlValue $script:EffectiveYaml 'ipv6') -eq 'false' } 25 }
    if ($ok) { $ok = Wait-FakeIp 25 }
    return $ok
}
# ---------- 名稱解析規則與本機 DNS 應答器 ----------
function Start-DnsResponder {
    $readyFile = Join-Path $script:Temp 'dns-ready.txt'
    $errorFile = Join-Path $script:Temp 'dns-error.txt'
    Remove-Item -LiteralPath $readyFile, $errorFile -Force -ErrorAction SilentlyContinue
    $job = Start-Job -ScriptBlock {
        param($ReadyPath, $ErrorPath)
        try {
            $udp = New-Object System.Net.Sockets.UdpClient
            $udp.Client.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse('127.0.0.1'), 53)))
            $udp.Client.ReceiveTimeout = 500 # 不然結束工作時會卡兩分鐘
            [IO.File]::WriteAllText($ReadyPath, 'ready')
            while ($true) {
                $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $data = $null
                try { $data = $udp.Receive([ref]$remote) } catch { continue }
                if ($null -eq $data -or $data.Length -lt 17) { continue }
                $i = 12
                while ($i -lt $data.Length -and $data[$i] -ne 0) { $i += [int]$data[$i] + 1 }
                if ($i + 4 -ge $data.Length) { continue }
                $qtype = ([int]$data[$i + 1] -shl 8) -bor [int]$data[$i + 2]
                $questionEnd = $i + 5
                $answer = ($qtype -eq 1) -or ($qtype -eq 255)
                $list = New-Object System.Collections.Generic.List[byte]
                $list.Add($data[0]); $list.Add($data[1])
                $list.Add([byte]0x81); $list.Add([byte]0x80)
                $list.Add([byte]0); $list.Add([byte]1)
                if ($answer) { $list.Add([byte]0); $list.Add([byte]1) } else { $list.Add([byte]0); $list.Add([byte]0) }
                $list.Add([byte]0); $list.Add([byte]0); $list.Add([byte]0); $list.Add([byte]0)
                for ($j = 12; $j -lt $questionEnd; $j++) { $list.Add($data[$j]) }
                if ($answer) {
                    foreach ($b in @([byte]0xC0, [byte]0x0C, [byte]0x00, [byte]0x01, [byte]0x00, [byte]0x01, [byte]0x00, [byte]0x00, [byte]0x00, [byte]0x3C, [byte]0x00, [byte]0x04, [byte]203, [byte]0, [byte]113, [byte]7)) {
                        $list.Add($b)
                    }
                }
                $response = $list.ToArray()
                [void]$udp.Send($response, $response.Length, $remote)
            }
        } catch {
            try { [IO.File]::WriteAllText($ErrorPath, [string]$_.Exception.Message) } catch { }
        }
    } -ArgumentList $readyFile, $errorFile
    $script:DnsResponderJob = $job
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $readyFile) { return $true }
        if (Test-Path -LiteralPath $errorFile) { Write-Host ('本機 DNS 應答器失敗：' + (Get-Content -Raw $errorFile)); break }
        if ($job.State -eq 'Failed' -or $job.State -eq 'Completed') { break }
        Start-Sleep -Milliseconds 200
    }
    return $false
}
function Stop-DnsResponder {
    if ($null -ne $script:DnsResponderJob) {
        try { Stop-Job -Job $script:DnsResponderJob -ErrorAction SilentlyContinue | Out-Null } catch { }
        try { Remove-Job -Job $script:DnsResponderJob -Force -ErrorAction SilentlyContinue | Out-Null } catch { }
        $script:DnsResponderJob = $null
    }
}
function Add-NrptRule([string]$Server) {
    $guid = [Guid]::NewGuid().ToString()
    $script:NrptKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters\DnsPolicyConfig\{' + $guid + '}'
    New-Item -Path $script:NrptKey -Force | Out-Null
    New-ItemProperty -Path $script:NrptKey -Name Version -Value 1 -PropertyType DWord -Force | Out-Null
    New-ItemProperty -Path $script:NrptKey -Name Name -Value @('.') -PropertyType MultiString -Force | Out-Null
    New-ItemProperty -Path $script:NrptKey -Name GenericDNSServers -Value $Server -PropertyType String -Force | Out-Null
    New-ItemProperty -Path $script:NrptKey -Name ConfigOptions -Value 8 -PropertyType DWord -Force | Out-Null
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    & ipconfig.exe /flushdns 2>$null | Out-Null
    Start-Sleep -Seconds 1
}
function Remove-OurNrpt {
    Stop-DnsResponder
    if (-not [string]::IsNullOrEmpty($script:NrptKey)) {
        try { Remove-Item -LiteralPath $script:NrptKey -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        $script:NrptKey = ''
    }
    Clear-DnsClientCache -ErrorAction SilentlyContinue
    try { & ipconfig.exe /flushdns 2>$null | Out-Null } catch { }
}

# ---------- 斷網守護 ----------
function Get-GuardStatus {
    $exe = if (Test-Path -LiteralPath $script:GuardInstalledExe -PathType Leaf) { $script:GuardInstalledExe } else { $script:GuardSource }
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { return $null }
    $result = Invoke-Process -FilePath $exe -ArgumentLine 'status --json' -TimeoutSeconds 30
    if ($result.Code -ne 0) { return $null }
    $line = @(($result.Out -split "`r?`n") | Where-Object { $_.Trim().StartsWith('{') }) | Select-Object -Last 1
    if ($null -eq $line) { return $null }
    try { return ($line | ConvertFrom-Json) } catch { return $null }
}
function Wait-GuardProtected([int]$Seconds) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        $status = Get-GuardStatus
        if ($null -ne $status -and ([string]$status.state) -like 'protected-*') { return $status }
        Start-Sleep -Milliseconds 500
    }
    return $null
}
function Install-Guard {
    if (-not (Test-Path -LiteralPath $script:GuardSource -PathType Leaf)) { Add-Fail '找不到 worker/downloads/TWMac-NetGuard.exe'; return $false }
    $script:GuardAttempted = $true
    $resultFile = Join-Path $script:Temp 'guard-install-result.txt'
    Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue
    $result = Invoke-Process -FilePath $script:GuardSource -ArgumentLine (Join-ProcessArguments @('install', '--result', $resultFile)) -TimeoutSeconds 90
    Test-Check ($result.Code -eq 0) '守護安裝結束碼 0' ('實際 ' + $result.Code + ' ' + $result.Err)
    if ($result.Code -ne 0) { return $false }
    $status = Wait-GuardProtected 15
    $state = if ($null -ne $status) { [string]$status.state } else { '讀不到狀態' }
    Test-Check ($null -ne $status) '守護安裝後為保護中' $state
    return ($null -ne $status)
}
function Uninstall-Guard {
    $notes = @()
    $exe = if (Test-Path -LiteralPath $script:GuardInstalledExe -PathType Leaf) { $script:GuardInstalledExe } else { $script:GuardSource }
    if (Test-Path -LiteralPath $exe -PathType Leaf) {
        $disable = Invoke-Process -FilePath $exe -ArgumentLine 'disable' -TimeoutSeconds 45
        $notes += ('disable=' + $disable.Code)
    }
    $uninstall = Invoke-Process -FilePath $script:GuardSource -ArgumentLine 'uninstall' -TimeoutSeconds 90
    $notes += ('uninstall=' + $uninstall.Code)
    if ($uninstall.Code -ne 0 -and (Test-Path -LiteralPath $script:GuardInstalledExe -PathType Leaf)) {
        $uninstall2 = Invoke-Process -FilePath $script:GuardInstalledExe -ArgumentLine 'uninstall' -TimeoutSeconds 90
        $notes += ('uninstall-installed=' + $uninstall2.Code)
    }
    for ($i = 0; $i -lt 20 -and $null -ne (Get-Service -Name $script:GuardService -ErrorAction SilentlyContinue); $i++) {
        Start-Sleep -Milliseconds 500
    }
    $gone = ($null -eq (Get-Service -Name $script:GuardService -ErrorAction SilentlyContinue)) -and
        (-not (Test-Path -LiteralPath $script:GuardInstalledExe))
    Test-Check $gone '守護已移除（服務與程式不在）' ($notes -join ' ')
    if ($gone) { $script:GuardAttempted = $false }
    return $gone
}

# ---------- 情境 ----------
function Scenario-Baseline {
    $check = Invoke-LiveDns '基準 check' @('check') 90
    Show-Seven '基準 check' $check
    Test-ItemsEqual '基準' $check @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome '基準' $check 'Clean'
    Test-ShortCode '基準' $check 'D0-0000'
    Test-Check ($check.Occupied -eq 'none') '基準 第6項沒有占用' ('實際 ' + $check.Occupied)
    Test-Check ((Test-ProcessRunning @('clash-verge')) -and (Test-ProcessRunning @('verge-mihomo', 'verge-mihomo-alpha'))) '獨立：Clash Verge 與核心都在執行'
    Test-Check (Test-TunAdapter) '獨立：虛擬網卡已接上'
    Test-EffectiveConfig '基準' 'false' 'true' 'true' 'false'
    [void](Test-FakeIpNow '基準')
    [void](Test-BypassExpect '基準（嚴格路由開）' $false)
}
function Scenario-StrictRouteOff {
    $ok = Set-FaultStrictOff
    Test-Check $ok '嚴格路由關閉情境：Clash 重開且有虛擬網卡與 fake-ip'
    $before = Get-ConfigSnapshot
    [void](Test-BypassExpect '嚴格路由關閉（修復前）' $true)
    [void](Test-FakeIpNow '嚴格路由關閉（修復前）')
    Test-Check ((Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'false') '嚴格路由關閉（修復前）：實際 strict-route=false'
    $check = Invoke-LiveDns '嚴格路由關閉 check' @('check') 90
    Show-Seven '嚴格路由關閉 check' $check
    Test-Item '嚴格路由關閉 check' $check 3 'Bad'
    Test-Item '嚴格路由關閉 check' $check 5 'Bad'
    $repair = Invoke-LiveDns '嚴格路由關閉 repair yes' @('repair', 'yes') 180
    Show-Seven '嚴格路由關閉 repair' $repair
    Test-ItemsEqual '嚴格路由關閉 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome '嚴格路由關閉 repair' $repair 'Fixed'
    Test-ShortCode '嚴格路由關閉 repair' $repair 'D0-0000'
    Start-Sleep -Seconds 2
    [void](Test-FakeIpNow '嚴格路由修復後')
    [void](Test-BypassExpect '嚴格路由修復後' $false)
    Test-EffectiveConfig '嚴格路由修復後' 'false' 'true' 'true' 'false'
    Test-ConfigMaskedEqual '嚴格路由情境' $before.Verge $before.Config
    Test-CheckClean '嚴格路由情境'
}
function Scenario-TunOff {
    $ok = Set-FaultTunOff
    Test-Check $ok '虛擬網卡關閉情境：Clash 已啟動'
    Test-Check (-not (Test-TunAdapter)) '虛擬網卡關閉（修復前）：沒有虛擬網卡'
    Test-Check ((Get-TopLevelYamlValue $script:VergeYaml 'enable_tun_mode') -eq 'false') '虛擬網卡關閉（修復前）：enable_tun_mode=false'
    $before = Get-ConfigSnapshot
    $check = Invoke-LiveDns '虛擬網卡關閉 check' @('check') 90
    Show-Seven '虛擬網卡關閉 check' $check
    Test-Item '虛擬網卡關閉 check' $check 2 'Bad'
    $repair = Invoke-LiveDns '虛擬網卡關閉 repair yes' @('repair', 'yes') 180
    Show-Seven '虛擬網卡關閉 repair' $repair
    Test-ItemsEqual '虛擬網卡關閉 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome '虛擬網卡關閉 repair' $repair 'Fixed'
    Test-ShortCode '虛擬網卡關閉 repair' $repair 'D0-0000'
    Start-Sleep -Seconds 2
    Test-Check (Test-TunAdapter) '虛擬網卡修復後：網卡已接上'
    [void](Test-FakeIpNow '虛擬網卡修復後')
    [void](Test-BypassExpect '虛擬網卡修復後' $false)
    Test-EffectiveConfig '虛擬網卡修復後' 'false' 'true' 'true' 'false'
    Test-ConfigMaskedEqual '虛擬網卡情境' $before.Verge $before.Config
    Test-CheckClean '虛擬網卡情境'
}
function Scenario-Ipv6On {
    $ok = Set-FaultIpv6On
    Test-Check $ok 'IPv6 開情境：Clash 重開且有虛擬網卡與 fake-ip'
    Test-Check ((Get-TopLevelYamlValue $script:EffectiveYaml 'ipv6') -eq 'true') 'IPv6 開（修復前）：實際 ipv6=true'
    $before = Get-ConfigSnapshot
    $no = Invoke-LiveDns 'IPv6 開 repair no' @('repair', 'no') 150
    Show-Seven 'IPv6 開 repair no' $no
    Test-Item 'IPv6 開 repair no' $no 4 'Bad'
    Test-Check (($no.Outcome -ne 'Fixed') -and ($no.Outcome -ne 'Clean')) 'IPv6 開 repair no：沒有變成修好' ('實際 ' + $no.Outcome)
    Test-Check ((Get-TopLevelYamlValue $script:EffectiveYaml 'ipv6') -eq 'true') 'IPv6 開 repair no：IPv6 仍開'
    Test-Check (((Read-Utf8 $script:VergeYaml) -ceq $before.Verge) -and ((Read-Utf8 $script:ConfigYaml) -ceq $before.Config)) 'IPv6 開 repair no：設定檔沒有被改'
    $repair = Invoke-LiveDns 'IPv6 開 repair yes' @('repair', 'yes') 180
    Show-Seven 'IPv6 開 repair' $repair
    Test-ItemsEqual 'IPv6 開 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome 'IPv6 開 repair' $repair 'Fixed'
    Test-ShortCode 'IPv6 開 repair' $repair 'D0-0000'
    Start-Sleep -Seconds 2
    [void](Test-FakeIpNow 'IPv6 修復後')
    [void](Test-BypassExpect 'IPv6 修復後' $false)
    Test-EffectiveConfig 'IPv6 修復後' 'false' 'true' 'true' 'false'
    Test-ConfigMaskedEqual 'IPv6 情境' $before.Verge $before.Config
    Test-CheckClean 'IPv6 情境'
}
function Scenario-ClashOff {
    [void](Stop-ClashCore)
    Test-Check (-not (Test-ProcessRunning @('clash-verge'))) 'Clash 關閉（修復前）：Clash Verge 不在'
    Test-Check (-not (Test-TunAdapter)) 'Clash 關閉（修復前）：沒有虛擬網卡'
    $before = Get-ConfigSnapshot
    $check = Invoke-LiveDns 'Clash 關閉 check' @('check') 90
    Show-Seven 'Clash 關閉 check' $check
    Test-Item 'Clash 關閉 check' $check 1 'Bad'
    Test-Item 'Clash 關閉 check' $check 2 'Bad'
    # 客人關掉 Clash 後背景服務被系統拉回（或原本還在），只剩介面沒開；修復要能把介面打開。
    $serviceReady = Ensure-ClashService
    Test-Check $serviceReady 'Clash 關閉情境：背景服務可啟動'
    $repair = Invoke-LiveDns 'Clash 關閉 repair yes' @('repair', 'yes') 180
    Show-Seven 'Clash 關閉 repair' $repair
    Test-ItemsEqual 'Clash 關閉 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome 'Clash 關閉 repair' $repair 'Fixed'
    Test-ShortCode 'Clash 關閉 repair' $repair 'D0-0000'
    Start-Sleep -Seconds 3
    Test-Check ((Test-ProcessRunning @('clash-verge')) -and (Test-ProcessRunning @('verge-mihomo', 'verge-mihomo-alpha'))) 'Clash 修復後：Clash Verge 與核心都在執行'
    Test-Check (Test-TunAdapter) 'Clash 修復後：虛擬網卡已接上'
    [void](Test-FakeIpNow 'Clash 修復後')
    [void](Test-BypassExpect 'Clash 修復後' $false)
    Test-EffectiveConfig 'Clash 修復後' 'false' 'true' 'true' 'false'
    Test-ConfigMaskedEqual 'Clash 關閉情境' $before.Verge $before.Config
    Test-CheckClean 'Clash 關閉情境'
}
function Scenario-NameRule {
    $responder = Start-DnsResponder
    Test-Check $responder '本機測試 DNS 應答器已啟動（127.0.0.1:53）'
    if (-not $responder) { return }
    Add-NrptRule '127.0.0.1'
    $query = $null
    $ruleActive = $false
    for ($i = 0; $i -lt 10; $i++) {
        $query = Invoke-ResolveRandom
        if (-not (Test-FakeIpString $query.Ips)) { $ruleActive = $true; break }
        Start-Sleep -Seconds 1
    }
    $shown = if ($query.Ips) { $query.Ips } else { '(沒有回答)' }
    Write-Host ('獨立查詢 [名稱解析規則] ' + $query.Name + ' -> ' + $shown)
    Test-Check $ruleActive '名稱解析規則：系統查詢沒有拿到 198.18' ('實際 ' + $shown)
    $check = Invoke-LiveDns '名稱解析規則 check' @('check') 90
    Show-Seven '名稱解析規則 check' $check
    Test-Item '名稱解析規則 check' $check 7 'Bad'
    Test-Item '名稱解析規則 check' $check 6 'Bad'
    Test-Check (($check.Occupied -ne 'none') -or ($check.Summary -match '占用')) '名稱解析規則：第6項說得出被占用' ('OCCUPIED=' + $check.Occupied)
    Remove-OurNrpt
    Start-Sleep -Seconds 1
    $wait = Wait-FakeIp 20
    Test-Check $wait '名稱解析規則移除後：系統查詢恢復 198.18'
    Test-CheckClean '名稱解析規則移除後'
    Remove-OurNrpt
}
function Scenario-Overridden {
    $ok = Set-FaultOverride
    Test-Check $ok '合併設定想關嚴格路由情境：加入合併設定後 Clash 啟動有虛擬網卡與 fake-ip'
    Test-Check ((Get-TunYamlValue $script:ConfigYaml 'strict-route') -eq 'false') '合併設定想關嚴格路由（修復前）：config.yaml strict-route=false'
    Test-Check ((Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'false') '合併設定想關嚴格路由（修復前）：實際 strict-route=false'
    $before = Get-ConfigSnapshot
    $check = Invoke-LiveDns '合併設定想關嚴格路由 check' @('check') 90
    Show-Seven '合併設定想關嚴格路由 check' $check
    Test-Item '合併設定想關嚴格路由 check' $check 3 'Bad'
    $repair = Invoke-LiveDns '合併設定想關嚴格路由 repair yes' @('repair', 'yes') 180
    Show-Seven '合併設定想關嚴格路由 repair' $repair
    # 2026-12-30 測試機實測：Clash 最後會用 config.yaml 的嚴格路由，合併設定蓋不掉，所以修復要有效。
    Test-ItemsEqual '合併設定想關嚴格路由 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
    Test-Outcome '合併設定想關嚴格路由 repair' $repair 'Fixed'
    Test-Check ((Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'true') '合併設定想關嚴格路由 repair：實際嚴格路由已打開'
    Test-ConfigMaskedEqual '合併設定想關嚴格路由情境' $before.Verge $before.Config
    $restored = Restore-AfterOverride
    Test-Check $restored '合併設定想關嚴格路由情境：移除合併設定後恢復基準'
    Test-EffectiveConfig '合併設定想關嚴格路由恢復後' 'false' 'true' 'true' 'false'
    Test-CheckClean '合併設定想關嚴格路由恢復後'
}
function Scenario-Guard {
    try {
        if (-not (Install-Guard)) { return }
        $check = Invoke-LiveDns '守護 check' @('check') 90
        Show-Seven '守護 check' $check
        Test-ItemsEqual '守護 check' $check @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
        Test-Outcome '守護 check' $check 'Clean'
        $ok = Set-FaultStrictOff
        Test-Check $ok '守護情境：關掉嚴格路由後 Clash 重開且有虛擬網卡與 fake-ip'
        $before = Get-ConfigSnapshot
        $bad = Invoke-LiveDns '守護 repair 前 check' @('check') 90
        Show-Seven '守護 repair 前 check' $bad
        Test-Item '守護 repair 前 check' $bad 3 'Bad'
        $repair = Invoke-LiveDns '守護 repair yes' @('repair', 'yes') 180
        Show-Seven '守護 repair' $repair
        Test-ItemsEqual '守護 repair 後' $repair @('Good', 'Good', 'Good', 'Good', 'Good', 'Good', 'Good')
        Test-Outcome '守護 repair' $repair 'Fixed'
        Test-ShortCode '守護 repair' $repair 'D0-0000'
        Start-Sleep -Seconds 2
        $guardStatus = Get-GuardStatus
        $state = if ($null -ne $guardStatus) { [string]$guardStatus.state } else { '讀不到狀態' }
        Test-Check ($null -ne $guardStatus -and $state -like 'protected-*') '守護修復後仍在保護中' $state
        $service = Get-Service -Name $script:GuardService -ErrorAction SilentlyContinue
        Test-Check ($null -ne $service -and $service.Status -eq 'Running') '守護修復後服務仍在執行' $(if ($service) { [string]$service.Status } else { '沒有服務' })
        [void](Test-FakeIpNow '守護修復後')
        Test-EffectiveConfig '守護修復後' 'false' 'true' 'true' 'false'
        Test-ConfigMaskedEqual '守護情境' $before.Verge $before.Config
        Test-CheckClean '守護情境'
    } finally {
        if ($script:GuardAttempted) { [void](Uninstall-Guard) }
    }
}
function Scenario-Limited {
    try {
        $who = Invoke-Limited (Join-Path $env:SystemRoot 'System32\whoami.exe') '/groups' 20
        $admins = @(($who.Out -split "`r?`n") | Where-Object { $_ -match 'S-1-5-32-544' }) -join ' '
        $dropped = ($who.Out -match 'S-1-1-0') -and (($admins -eq '') -or ($admins -match 'deny only'))
        Write-Host ('一般權限的管理員群組：' + $admins + ' ' + $who.Err)
        Test-Check $dropped '一般權限：管理員權限真的拿掉了' ('結束碼 ' + $who.Code)
        if (-not $dropped) { return }
        [void](Stop-ClashApp)
        $script:Limited = $true
        Scenario-StrictRouteOff
    } finally { $script:Limited = $false }
}
# ---------- 真的視窗：開 TWMac-DNS.exe、按主按鈕、每一步截圖 ----------
function Save-Shot([string]$Name) {
    if (-not $env:LIVE_SHOTS) { return }
    New-Item -ItemType Directory -Force -Path $env:LIVE_SHOTS | Out-Null
    $size = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bitmap = New-Object Drawing.Bitmap $size.Width, $size.Height
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.CopyFromScreen($size.Location, [Drawing.Point]::Empty, $size.Size)
        $bitmap.Save((Join-Path $env:LIVE_SHOTS ($script:ClashVersion + '-' + $Name + '.png')))
    } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Send-Enter($Process) {
    [void](New-Object -ComObject WScript.Shell).AppActivate($Process.Id)
    Start-Sleep -Milliseconds 600
    [Windows.Forms.SendKeys]::SendWait('{ENTER}')
}
function Scenario-Window {
    $exe = Join-Path $script:LiveDir 'TWMac-DNS.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { Write-Host '沒有 TWMac-DNS.exe，跳過視窗測試'; return }
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    Test-Check (Set-FaultStrictOff) '視窗：先關掉嚴格路由'
    foreach ($window in @(Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) { try { [void]$window.CloseMainWindow() } catch { } }
    $app = Start-Process -FilePath $exe -PassThru
    try {
        Start-Sleep -Seconds 4
        Test-Check (-not $app.HasExited) '視窗：打得開'
        Save-Shot '1-start'
        Send-Enter $app
        Start-Sleep -Milliseconds 700
        Save-Shot '2-checking'
        Start-Sleep -Seconds 12
        Save-Shot '3-ask'
        Test-Check ((Get-TunYamlValue $script:ConfigYaml 'strict-route') -eq 'false') '視窗：還沒同意就沒有改設定'
        Send-Enter $app
        Start-Sleep -Seconds 1
        Save-Shot '4-fixing'
        Test-Check (Wait-Condition { (Get-TunYamlValue $script:EffectiveYaml 'strict-route') -eq 'true' } 40) '視窗：同意後嚴格路由已打開'
        Start-Sleep -Seconds 15
        foreach ($window in @(Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) { try { [void]$window.CloseMainWindow() } catch { } }
        [void](New-Object -ComObject WScript.Shell).AppActivate($app.Id)
        Start-Sleep -Seconds 1
        Save-Shot '5-fixed'
        [void]$app.CloseMainWindow()
        Test-Check ($app.WaitForExit(8000)) '視窗：關得掉'
        Test-CheckClean '視窗修復後'
        Test-Check (Test-ProcessRunning @('clash-verge')) '視窗：關掉後 Clash 還開著'
    } finally { if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force } }
}
function Run-Scenario([string]$Name, [scriptblock]$Body) {
    Write-Host ''
    Write-Host ('=== ' + $Name + '（剩餘 ' + (Get-RemainingSeconds) + ' 秒）')
    if ((Get-RemainingSeconds) -le 5) { Add-Fail ($Name + '：總時間不足，跳過'); return }
    try { & $Body }
    catch {
        Add-Fail ($Name + ' 異常：' + $_.Exception.Message)
        try { [void](Restore-BaselineClash) } catch { }
    }
}

# ---------- 清理與還原 ----------
function Test-Internet {
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($null -eq $curl) { return $false }
    $result = Invoke-Process -FilePath $curl.Source -ArgumentLine '-fsS --connect-timeout 8 --max-time 12 -o NUL https://www.example.com/' -TimeoutSeconds 15
    return ($result.Code -eq 0)
}
function Invoke-Cleanup {
    Write-Host '--- 清理與還原'
    try { Remove-OurNrpt } catch { }
    if ($script:GuardAttempted) {
        try { [void](Uninstall-Guard) } catch { Write-Host ('清理守護失敗：' + $_.Exception.Message) }
    }
    try { [void](Stop-ClashCore) } catch { }
    try {
        Remove-Item -LiteralPath (Join-Path $script:ProfilesDir ($script:MergeUid + '.yaml')) -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $script:VergeYaml) {
            Set-TopLevelYamlValue $script:VergeYaml 'enable_tun_mode' 'true'
            Set-TopLevelYamlValue $script:VergeYaml 'enable_dns_settings' 'false'
        }
        if (Test-Path -LiteralPath $script:ConfigYaml) {
            Set-TopLevelYamlValue $script:ConfigYaml 'ipv6' 'false'
            Set-TunYamlValue $script:ConfigYaml 'strict-route' 'true'
        }
        if (Test-Path -LiteralPath $script:ProfilesYaml) { Write-ProfilesYaml $false }
    } catch { Write-Host ('整理設定時發生錯誤：' + $_.Exception.Message) }
    Write-Host ('清理後網路可用：' + (Test-Internet))
}

# ---------- 主流程 ----------
try {
    if (-not (Test-IsAdmin)) { throw '需要管理員權限才能安裝 Clash 服務與守護' }
    if (-not [Environment]::Is64BitOperatingSystem) { throw '需要 64 位元 Windows' }
    $vc = @((Join-Path $env:SystemRoot 'System32\vcruntime140.dll'), (Join-Path $env:SystemRoot 'System32\msvcp140.dll'))
    Test-Check (@($vc | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) }).Count -eq 0) 'VC++ 執行元件存在'
    $script:LiveDnsExe = Build-LiveDns
    if ($null -eq $script:LiveDnsExe) { throw 'LiveDns 編譯失敗' }
    if (-not (Install-ClashVersion)) { throw 'Clash Verge 安裝失敗' }
    [void](Stop-ClashCore)
    if (Test-Path -LiteralPath $script:ClashDataDir) { Remove-Item -LiteralPath $script:ClashDataDir -Recurse -Force -ErrorAction SilentlyContinue }
    Initialize-ClashSettings
    $started = Start-ClashWithTun 60
    Test-Check $started 'Clash 啟動且虛擬網卡出現'
    if (-not $started) { throw 'Clash 沒有啟動或虛擬網卡沒有出現' }
    $fake = Wait-FakeIp 30
    Test-Check $fake 'Clash 啟動後系統查詢拿到 198.18'
    if (-not $fake) { throw 'Clash 虛擬網卡沒有提供 fake-ip' }
    Run-Scenario '一、正常狀態' { Scenario-Baseline }
    Run-Scenario '二、關掉嚴格路由' { Scenario-StrictRouteOff }
    Run-Scenario '二之二、一般權限關掉嚴格路由再修' { Scenario-Limited }
    Run-Scenario '三、關掉虛擬網卡' { Scenario-TunOff }
    Run-Scenario '四、開 IPv6（含先不要）' { Scenario-Ipv6On }
    Run-Scenario '五、關掉 Clash' { Scenario-ClashOff }
    Run-Scenario '六、全部網域名稱解析規則' { Scenario-NameRule }
    Run-Scenario '七、合併設定想關嚴格路由' { Scenario-Overridden }
    Run-Scenario '八、守護開著檢查與修復' { Scenario-Guard }
    Run-Scenario '九、真的視窗從頭按到尾' { Scenario-Window }
} catch {
    Add-Fail ('腳本異常：' + $_.Exception.Message)
} finally {
    try { Invoke-Cleanup } catch { Write-Host ('清理異常：' + $_.Exception.Message) }
    Write-Host ''
    Write-Host ('PASS ' + $script:Pass + ' / FAIL ' + $script:Fail)
    Remove-Item -LiteralPath $script:Temp -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:Fail -gt 0) { exit 1 }
exit 0
