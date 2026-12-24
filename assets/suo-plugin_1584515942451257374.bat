@echo off
setlocal EnableExtensions
title SUO Quick Button + Millennium Setup

:: Self-elevate to Administrator if needed (required for Program Files\Steam)
net session >nul 2>&1
if %errorLevel% neq 0 (
    set "SELF_BAT=%~f0"
    powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "Start-Process -FilePath $env:SELF_BAT -Verb RunAs"
    exit /b
)

set "SELF_BAT=%~f0"
set "TMP_PS=%TEMP%\suo_mill_setup_%RANDOM%.ps1"
set "PS_MARKER=::#PS_BEGIN#"
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "$l=[IO.File]::ReadAllLines($env:SELF_BAT);$i=[Array]::IndexOf($l,$env:PS_MARKER);if($i -lt 0){exit 2};[IO.File]::WriteAllLines($env:TMP_PS,$l[($i+1)..($l.Length-1)],(New-Object Text.UTF8Encoding($false)))"
if %errorLevel% neq 0 (
    echo [ERROR] Failed to extract embedded installer script.
    pause
    exit /b 2
)

powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%TMP_PS%"
set "RC=%errorLevel%"
del /f /q "%TMP_PS%" >nul 2>&1
exit /b %RC%
::#PS_BEGIN#
param(
    [string]$BaseDir = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'

$script:GuiProgress = $null
$script:GuiStatus = $null

function Set-GuiStatus([string]$Text, [int]$Percent = -1) {
    if ($script:GuiStatus) { $script:GuiStatus.Text = $Text }
    if ($script:GuiProgress -and $Percent -ge 0) {
        $script:GuiProgress.Value = [Math]::Max(0, [Math]::Min(100, $Percent))
    }
    if ($script:GuiForm) { [System.Windows.Forms.Application]::DoEvents() }
}

function Show-Bar([string]$Label, [int]$Percent, [string]$Detail = '') {
    $msg = if ($Detail) { "$Label... $Percent% ($Detail)" } else { "$Label... $Percent%" }
    Set-GuiStatus $msg $Percent
}

function Download-WithProgress([string]$Url, [string]$OutFile, [string]$Label = 'Downloading') {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.UserAgent = 'SUO-Millennium-Setup/1.0'
    $req.Timeout = 30000
    $resp = $req.GetResponse()
    try {
        $total = $resp.ContentLength
        $inStream = $resp.GetResponseStream()
        $outStream = [System.IO.File]::Create($OutFile)
        try {
            $buf = New-Object byte[] 32768
            $readTotal = 0L
            $lastPct = -1
            while (($read = $inStream.Read($buf, 0, $buf.Length)) -gt 0) {
                $outStream.Write($buf, 0, $read)
                $readTotal += $read
                if ($total -gt 0) {
                    $pct = [int][Math]::Min(100, [Math]::Floor(($readTotal * 100.0) / $total))
                    if ($pct -ne $lastPct) {
                        $lastPct = $pct
                        $mbNow = [Math]::Round($readTotal / 1MB, 1)
                        $mbAll = [Math]::Round($total / 1MB, 1)
                        Show-Bar $Label $pct ("$mbNow / $mbAll MB")
                    }
                }
            }
            Show-Bar $Label 100 ("{0} MB" -f [Math]::Round($readTotal / 1MB, 1))
        } finally {
            $outStream.Dispose()
            $inStream.Dispose()
        }
    } finally {
        $resp.Dispose()
    }
}


function Get-SteamPath {
    try {
        $reg = (Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam' -Name 'SteamPath' -ErrorAction SilentlyContinue).SteamPath
        if ($reg) {
            $p = ($reg -replace '/', '\').TrimEnd('\')
            if (Test-Path (Join-Path $p 'steam.exe')) { return $p }
        }
    } catch {}
    foreach ($candidate in @(
        (Join-Path ${env:ProgramFiles(x86)} 'Steam'),
        (Join-Path $env:ProgramFiles 'Steam'),
        'D:\Steam',
        'E:\Steam'
    )) {
        if ($candidate -and (Test-Path (Join-Path $candidate 'steam.exe'))) {
            return $candidate
        }
    }
    return $null
}

function Test-MillenniumInstalled([string]$SteamPath) {
    if (-not $SteamPath) { return $false }
    $millDll = Join-Path $SteamPath 'millennium\lib\millennium.dll'
    $wsock = Join-Path $SteamPath 'wsock32.dll'
    return (Test-Path $millDll) -and (Test-Path $wsock)
}

function Stop-SteamGracefully([string]$SteamPath) {
    $procs = Get-Process -Name 'steam', 'steamwebhelper', 'steamsysinfo', 'millennium.crashhandler64' -ErrorAction SilentlyContinue
    if (-not $procs) { return }
    Write-Host '  Closing Steam...' -ForegroundColor Yellow
    if ($SteamPath -and (Test-Path (Join-Path $SteamPath 'steam.exe'))) {
        try { Start-Process -FilePath (Join-Path $SteamPath 'steam.exe') -ArgumentList '-shutdown' -WindowStyle Hidden } catch {}
    }
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 1
        if (-not (Get-Process -Name 'steam' -ErrorAction SilentlyContinue)) { break }
    }
    Get-Process -Name 'steam', 'steamwebhelper', 'steamsysinfo', 'millennium.crashhandler64' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}

function Start-SteamClient([string]$SteamPath) {
    $exe = Join-Path $SteamPath 'steam.exe'
    if (Test-Path $exe) {
        Write-Host '  Starting Steam...' -ForegroundColor Green
        Start-Process -FilePath $exe -WorkingDirectory $SteamPath
    }
}

function Get-LatestMillenniumZipUrl {
    $fallback = 'https://github.com/SteamClientHomebrew/Millennium/releases/download/v3.5.0/millennium-v3.5.0-windows-x86_64.zip'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $headers = @{ 'User-Agent' = 'SUO-Millennium-Setup/1.0' }
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/SteamClientHomebrew/Millennium/releases/latest' -Headers $headers -TimeoutSec 10
        if ($rel -and $rel.assets) {
            foreach ($a in $rel.assets) {
                if ($a.name -match 'windows' -and $a.name -match '\.zip$' -and $a.browser_download_url) {
                    return $a.browser_download_url
                }
            }
        }
    } catch {}
    return $fallback
}

function Install-Millennium([string]$SteamPath) {
    if (Test-MillenniumInstalled $SteamPath) {
        Write-Host '  [OK] Millennium is already installed.' -ForegroundColor Green
        return
    }
    Write-Host '  Resolving latest Millennium Windows release...' -ForegroundColor Cyan
    $url = Get-LatestMillenniumZipUrl
    $tmpZip = Join-Path $env:TEMP ("millennium_" + [Guid]::NewGuid().ToString('N') + ".zip")
    try {
        Download-WithProgress -Url $url -OutFile $tmpZip -Label 'Download Millennium'

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($tmpZip)
        try {
            $rootFull = [System.IO.Path]::GetFullPath($SteamPath).TrimEnd('\') + '\'
            $count = [Math]::Max(1, $zip.Entries.Count)
            $idx = 0
            $lastPct = -1
            foreach ($entry in $zip.Entries) {
                $idx++
                $destPath = [System.IO.Path]::GetFullPath((Join-Path $SteamPath $entry.FullName))
                if ($destPath.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
                    if ([string]::IsNullOrEmpty($entry.Name)) {
                        New-Item -ItemType Directory -Path $destPath -Force | Out-Null
                    } else {
                        $parent = Split-Path -Path $destPath -Parent
                        if ($parent -and -not (Test-Path $parent)) {
                            New-Item -ItemType Directory -Path $parent -Force | Out-Null
                        }
                        [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $destPath, $true)
                    }
                }
                $pct = [int][Math]::Floor(($idx * 100.0) / $count)
                if ($pct -ne $lastPct) {
                    $lastPct = $pct
                    Show-Bar 'Install Millennium' $pct "$idx / $count"
                }
            }
            Show-Bar 'Install Millennium' 100 "$count files"
        } finally {
            $zip.Dispose()
        }
        Write-Host '  [OK] Millennium installed successfully.' -ForegroundColor Green
    } finally {
        if (Test-Path $tmpZip) { Remove-Item $tmpZip -Force -ErrorAction SilentlyContinue }
    }
}

function Set-SuoEnabledInConfig([string]$SteamPath, [bool]$Enable) {
    $cfgPath = Join-Path $SteamPath 'millennium\config\config.json'
    $cfgDir = Split-Path -Path $cfgPath -Parent
    if ($Enable -and -not (Test-Path $cfgDir)) {
        New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
    }
    if (-not $Enable -and -not (Test-Path $cfgPath)) { return }

    $cfg = $null
    if (Test-Path $cfgPath) {
        try { $cfg = Get-Content -Path $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $cfg = $null }
    }
    if (-not $cfg) {
        $cfg = [PSCustomObject]@{
            general = [PSCustomObject]@{}
            misc = [PSCustomObject]@{ hasShownWelcomeModal = $true }
            plugins = [PSCustomObject]@{ enabledPlugins = @() }
        }
    }
    if (-not $cfg.plugins) {
        $cfg | Add-Member -NotePropertyName 'plugins' -NotePropertyValue ([PSCustomObject]@{ enabledPlugins = @() }) -Force
    }
    $list = @()
    if ($cfg.plugins.enabledPlugins) {
        $list = @($cfg.plugins.enabledPlugins | Where-Object { $_ -and ($_ -ine 'SUO') })
    }
    if ($Enable) { $list += 'SUO' }
    $cfg.plugins.enabledPlugins = $list

    if ($Enable) {
        if (-not $cfg.misc) {
            $cfg | Add-Member -NotePropertyName 'misc' -NotePropertyValue ([PSCustomObject]@{ hasShownWelcomeModal = $true }) -Force
        } else {
            $cfg.misc | Add-Member -NotePropertyName 'hasShownWelcomeModal' -NotePropertyValue $true -Force
        }
    }

    $json = $cfg | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($cfgPath, $json, (New-Object System.Text.UTF8Encoding($false)))
}

$script:SuoZipBase64 = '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'

function Install-SuoPlugin([string]$SteamPath) {
    $pluginsDir = Join-Path $SteamPath 'millennium\plugins'
    $destFolder = Join-Path $pluginsDir 'SUO'
    New-Item -ItemType Directory -Path $pluginsDir -Force | Out-Null
    if (Test-Path $destFolder) {
        Remove-Item -Path $destFolder -Recurse -Force -ErrorAction SilentlyContinue
    }
    New-Item -ItemType Directory -Path $destFolder -Force | Out-Null

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipBytes = [Convert]::FromBase64String($script:SuoZipBase64)
    $ms = New-Object System.IO.MemoryStream(,$zipBytes)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read)
        try {
            $suoCount = [Math]::Max(1, $zip.Entries.Count)
            $suoIdx = 0
            foreach ($entry in $zip.Entries) {
                $suoIdx++
                $rel = $entry.FullName -replace '/', '\'
                $target = Join-Path $destFolder $rel
                if ([string]::IsNullOrEmpty($entry.Name)) {
                    New-Item -ItemType Directory -Path $target -Force | Out-Null
                } else {
                    $parent = Split-Path -Path $target -Parent
                    if ($parent -and -not (Test-Path $parent)) {
                        New-Item -ItemType Directory -Path $parent -Force | Out-Null
                    }
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
                }
                Show-Bar 'Install SUO Plugin' ([int][Math]::Floor(($suoIdx * 100.0) / $suoCount)) "$suoIdx / $suoCount"
            }
        } finally {
            $zip.Dispose()
        }
    } finally {
        $ms.Dispose()
    }

    # Remove duplicate SUO.star if present so Millennium never tries to load SUO twice
    $dupStar = Join-Path $pluginsDir 'SUO.star'
    if (Test-Path $dupStar) { Remove-Item -Path $dupStar -Force -ErrorAction SilentlyContinue }

    Set-SuoEnabledInConfig -SteamPath $SteamPath -Enable $true
    Write-Host '  [OK] SUO Quick Button plugin installed and enabled.' -ForegroundColor Green
}

function Uninstall-SuoPlugin([string]$SteamPath) {
    $pluginsDir = Join-Path $SteamPath 'millennium\plugins'
    $suoDir = Join-Path $pluginsDir 'SUO'
    $suoStar = Join-Path $pluginsDir 'SUO.star'
    Show-Bar 'Uninstall SUO' 20 'Removing folder'
    if (Test-Path $suoDir) { Remove-Item -Path $suoDir -Recurse -Force -ErrorAction SilentlyContinue }
    Show-Bar 'Uninstall SUO' 60 'Removing SUO.star'
    if (Test-Path $suoStar) { Remove-Item -Path $suoStar -Force -ErrorAction SilentlyContinue }
    Show-Bar 'Uninstall SUO' 85 'Updating config'
    Set-SuoEnabledInConfig -SteamPath $SteamPath -Enable $false
    Show-Bar 'Uninstall SUO' 100 'Done'
    Write-Host '  [OK] SUO Quick Button plugin (folder + SUO.star) removed.' -ForegroundColor Green
}

function Uninstall-Millennium([string]$SteamPath) {
    Uninstall-SuoPlugin -SteamPath $SteamPath
    $dlls = @('wsock32.dll', 'millennium.dll', 'millennium.hhx64.dll')
    $step = 0
    foreach ($dll in $dlls) {
        $step++
        Show-Bar 'Uninstall Millennium' ([int]($step * 20)) "Removing $dll"
        $p = Join-Path $SteamPath $dll
        if (Test-Path $p) {
            try {
                [System.IO.File]::SetAttributes($p, [System.IO.FileAttributes]::Normal)
                Remove-Item -Path $p -Force -ErrorAction Stop
            } catch {
                Write-Host ''
                Write-Host "  [WARN] Could not delete $dll ($($_.Exception.Message))" -ForegroundColor Yellow
            }
        }
    }
    Show-Bar 'Uninstall Millennium' 80 'Removing millennium/'
    $millDir = Join-Path $SteamPath 'millennium'
    if (Test-Path $millDir) {
        Remove-Item -Path $millDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $extDir = Join-Path $SteamPath 'ext'
    if ((Test-Path $extDir) -and -not (Get-ChildItem -Path $extDir -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -Path $extDir -Force -ErrorAction SilentlyContinue
    }
    Show-Bar 'Uninstall Millennium' 100 'Done'
    Write-Host '  [OK] Millennium and SUO plugin completely uninstalled.' -ForegroundColor Green
}

function Test-ScmUser([string]$SteamPath) {
    if ($SteamPath) {
        if (Test-Path (Join-Path $SteamPath 'millennium\plugins\SteamCloudManager\plugin.json')) { return $true }
        if (Test-Path (Join-Path $SteamPath 'millennium\plugins\SteamCloudManager.star')) { return $true }
        if (Test-Path (Join-Path $SteamPath 'millennium\plugins\CloudRedirect\plugin.json')) { return $true }
    }
    if ($env:APPDATA -and (Test-Path (Join-Path $env:APPDATA 'CloudRedirect\steam_plugin_status.json'))) { return $true }
    if (Get-Process -Name 'SteamCloudManager' -ErrorAction SilentlyContinue) { return $true }
    return $false
}

function Get-SuoStatus([string]$SteamPath) {
    if (-not $SteamPath) { return 'Not Installed' }
    $pluginsDir = Join-Path $SteamPath 'millennium\plugins'
    $hasDir = Test-Path (Join-Path $pluginsDir 'SUO\plugin.json')
    $hasStar = Test-Path (Join-Path $pluginsDir 'SUO.star')
    if ($hasDir -and $hasStar) { return 'Installed (Folder + duplicate SUO.star)' }
    if ($hasDir) { return 'Installed (Folder)' }
    if ($hasStar) { return 'Installed (SUO.star only)' }
    return 'Not Installed'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$bgDark   = [System.Drawing.Color]::FromArgb(23, 26, 33)
$cardDark = [System.Drawing.Color]::FromArgb(27, 40, 56)
$borderCol= [System.Drawing.Color]::FromArgb(42, 71, 94)
$cyan     = [System.Drawing.Color]::FromArgb(102, 192, 244)
$green    = [System.Drawing.Color]::FromArgb(92, 126, 16)
$greenHov = [System.Drawing.Color]::FromArgb(113, 155, 20)
$blueBtn  = [System.Drawing.Color]::FromArgb(37, 68, 97)
$amberBtn = [System.Drawing.Color]::FromArgb(92, 68, 28)
$redBtn   = [System.Drawing.Color]::FromArgb(132, 42, 46)
$textMain = [System.Drawing.Color]::FromArgb(235, 242, 248)
$textSub  = [System.Drawing.Color]::FromArgb(143, 152, 160)
$okCol    = [System.Drawing.Color]::FromArgb(110, 224, 130)
$warnCol  = [System.Drawing.Color]::FromArgb(246, 196, 83)

$form = New-Object System.Windows.Forms.Form
$form.Text = 'SUO Quick Button + Millennium Setup'
$form.Size = New-Object System.Drawing.Size(500, 460)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.BackColor = $bgDark
$form.ForeColor = $textMain
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$script:GuiForm = $form

$titleLbl = New-Object System.Windows.Forms.Label
$titleLbl.Text = 'SUO Quick Button + Millennium'
$titleLbl.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
$titleLbl.ForeColor = $cyan
$titleLbl.Location = New-Object System.Drawing.Point(22, 18)
$titleLbl.Size = New-Object System.Drawing.Size(440, 28)
$form.Controls.Add($titleLbl)

$subLbl = New-Object System.Windows.Forms.Label
$subLbl.Text = 'One-click installer for Steam (no SteamCloudManager required)'
$subLbl.ForeColor = $textSub
$subLbl.Location = New-Object System.Drawing.Point(24, 46)
$subLbl.Size = New-Object System.Drawing.Size(440, 20)
$form.Controls.Add($subLbl)

# Status Card
$card = New-Object System.Windows.Forms.Panel
$card.BackColor = $cardDark
$card.Location = New-Object System.Drawing.Point(22, 76)
$card.Size = New-Object System.Drawing.Size(440, 108)
$card.BorderStyle = 'FixedSingle'
$form.Controls.Add($card)

function New-StatusRow([int]$Y, [string]$Key) {
    $k = New-Object System.Windows.Forms.Label
    $k.Text = $Key
    $k.ForeColor = $textSub
    $k.Location = New-Object System.Drawing.Point(14, $Y)
    $k.Size = New-Object System.Drawing.Size(110, 20)
    $card.Controls.Add($k)

    $v = New-Object System.Windows.Forms.Label
    $v.Text = '...'
    $v.ForeColor = $textMain
    $v.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $v.Location = New-Object System.Drawing.Point(124, $Y)
    $v.Size = New-Object System.Drawing.Size(304, 20)
    $v.AutoEllipsis = $true
    $card.Controls.Add($v)
    return $v
}

$valSteam = New-StatusRow 10 'Steam Path'
$valMill  = New-StatusRow 34 'Millennium'
$valSuo   = New-StatusRow 58 'SUO Plugin'
$valScm   = New-StatusRow 82 'SCM Status'

# Buttons
function New-ActionBtn([int]$X, [int]$Y, [int]$W, [int]$H, [string]$Text, $Bg) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.Location = New-Object System.Drawing.Point($X, $Y)
    $b.Size = New-Object System.Drawing.Size($W, $H)
    $b.BackColor = $Bg
    $b.ForeColor = [System.Drawing.Color]::White
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.Cursor = 'Hand'
    $b.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $form.Controls.Add($b)
    return $b
}

$btnInstallAll = New-ActionBtn 22 200 440 42 'Install Millennium + SUO Plugin (Recommended)' $green
$btnInstallSuo = New-ActionBtn 22 250 214 38 'Install / Update SUO Only' $blueBtn
$btnRemoveSuo  = New-ActionBtn 248 250 214 38 'Uninstall SUO Only' $amberBtn
$btnRemoveAll    = New-ActionBtn 22 296 214 36 'Uninstall Millennium + SUO' $redBtn
$btnRestartSteam = New-ActionBtn 248 296 214 36 'Restart Steam' $blueBtn

# Progress Bar + Status Label
$prog = New-Object System.Windows.Forms.ProgressBar
$prog.Location = New-Object System.Drawing.Point(22, 350)
$prog.Size = New-Object System.Drawing.Size(440, 22)
$prog.Minimum = 0
$prog.Maximum = 100
$prog.Style = 'Continuous'
$form.Controls.Add($prog)
$script:GuiProgress = $prog

$statusLbl = New-Object System.Windows.Forms.Label
$statusLbl.Text = 'Ready.'
$statusLbl.ForeColor = $textSub
$statusLbl.Location = New-Object System.Drawing.Point(22, 380)
$statusLbl.Size = New-Object System.Drawing.Size(440, 24)
$statusLbl.AutoEllipsis = $true
$form.Controls.Add($statusLbl)
$script:GuiStatus = $statusLbl

$allBtns = @($btnInstallAll, $btnInstallSuo, $btnRemoveSuo, $btnRemoveAll, $btnRestartSteam)
function Set-Busy([bool]$Busy) {
    foreach ($b in $allBtns) { $b.Enabled = -not $Busy }
    $form.Cursor = if ($Busy) { 'WaitCursor' } else { 'Default' }
    [System.Windows.Forms.Application]::DoEvents()
}

function Refresh-Status {
    $sp = Get-SteamPath
    $mOk = if ($sp) { Test-MillenniumInstalled $sp } else { $false }
    $sTxt = Get-SuoStatus $sp
    $scm = Test-ScmUser $sp

    $valSteam.Text = if ($sp) { $sp } else { 'NOT FOUND' }
    $valSteam.ForeColor = if ($sp) { $textMain } else { [System.Drawing.Color]::FromArgb(248, 113, 113) }

    $valMill.Text = if ($mOk) { 'Installed' } else { 'Not Installed' }
    $valMill.ForeColor = if ($mOk) { $okCol } else { $warnCol }

    $valSuo.Text = $sTxt
    $valSuo.ForeColor = if ($sTxt -like '*duplicate*') { $warnCol } elseif ($sTxt -ne 'Not Installed') { $okCol } else { $warnCol }

    $valScm.Text = if ($scm) { 'Detected (manages SUO)' } else { 'Not Installed (Standalone)' }
    $valScm.ForeColor = if ($scm) { $cyan } else { $textSub }

    $hasSteam = [bool]$sp
    $btnInstallAll.Enabled = $hasSteam
    $btnInstallSuo.Enabled = $hasSteam -and $mOk
    $btnRemoveSuo.Enabled  = $hasSteam -and ($sTxt -ne 'Not Installed')
    $btnRemoveAll.Enabled  = $hasSteam -and ($mOk -or ($sTxt -ne 'Not Installed'))
    $btnRestartSteam.Enabled = $hasSteam
}

function Run-Task([scriptblock]$Action) {
    $sp = Get-SteamPath
    if (-not $sp) {
        [System.Windows.Forms.MessageBox]::Show('Steam installation was not found on this PC.', 'Steam Not Found', 'OK', 'Error') | Out-Null
        return
    }
    Set-Busy $true
    $prog.Value = 0
    try {
        & $Action $sp
    } catch {
        Set-GuiStatus ("Error: " + $_.Exception.Message) 0
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Setup Error', 'OK', 'Error') | Out-Null
    } finally {
        Set-Busy $false
        Refresh-Status
    }
}

$btnInstallAll.Add_Click({
    Run-Task {
        param($sp)
        $scm = Test-ScmUser $sp
        $sTxt = Get-SuoStatus $sp
        if ($scm) {
            $r = [System.Windows.Forms.MessageBox]::Show("SteamCloudManager (SCM) was detected on this PC.`nSCM already manages Millennium and SUO automatically.`n`nRefresh / update SUO plugin anyway?", 'SCM Detected', 'YesNo', 'Information')
            if ($r -ne 'Yes') { Set-GuiStatus 'Cancelled.' 0; return }
        } elseif ($sTxt -ne 'Not Installed') {
            $r = [System.Windows.Forms.MessageBox]::Show("SUO is already installed: $sTxt`n`nReinstall / update it now?", 'SUO Already Installed', 'YesNo', 'Question')
            if ($r -ne 'Yes') { Set-GuiStatus 'Cancelled.' 0; return }
        }
        Set-GuiStatus 'Closing Steam...' 5
        Stop-SteamGracefully $sp
        Install-Millennium $sp
        Install-SuoPlugin $sp
        Set-GuiStatus 'Starting Steam...' 100
        Start-SteamClient $sp
        Set-GuiStatus 'Done! Check Steam -> Millennium -> Plugins.' 100
        [System.Windows.Forms.MessageBox]::Show("Millennium and SUO Quick Button are installed and enabled!`n`nSteam is restarting now.", 'Setup Complete', 'OK', 'Information') | Out-Null
    }
})

$btnInstallSuo.Add_Click({
    Run-Task {
        param($sp)
        $sTxt = Get-SuoStatus $sp
        if ($sTxt -ne 'Not Installed') {
            $r = [System.Windows.Forms.MessageBox]::Show("Existing SUO detected: $sTxt`n`nOverwrite / update SUO plugin now?", 'SUO Already Installed', 'YesNo', 'Question')
            if ($r -ne 'Yes') { Set-GuiStatus 'Cancelled.' 0; return }
        }
        Set-GuiStatus 'Closing Steam...' 10
        Stop-SteamGracefully $sp
        Install-SuoPlugin $sp
        Set-GuiStatus 'Starting Steam...' 100
        Start-SteamClient $sp
        Set-GuiStatus 'SUO plugin updated! Steam is restarting.' 100
        [System.Windows.Forms.MessageBox]::Show('SUO Quick Button plugin installed and enabled!', 'Done', 'OK', 'Information') | Out-Null
    }
})

$btnRemoveSuo.Add_Click({
    Run-Task {
        param($sp)
        $msg = 'Uninstall SUO Quick Button plugin (folder + SUO.star)?'
        if (Test-ScmUser $sp) {
            $msg = "SteamCloudManager (SCM) is detected on this PC and may re-install SUO on next startup.`nTo keep it off, toggle it off in Steam -> Millennium -> Plugins.`n`nStill remove SUO now?"
        }
        $r = [System.Windows.Forms.MessageBox]::Show($msg, 'Confirm Uninstall', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { Set-GuiStatus 'Cancelled.' 0; return }
        Set-GuiStatus 'Closing Steam...' 5
        Stop-SteamGracefully $sp
        Uninstall-SuoPlugin $sp
        Set-GuiStatus 'Starting Steam...' 100
        Start-SteamClient $sp
        Set-GuiStatus 'SUO plugin removed.' 100
        [System.Windows.Forms.MessageBox]::Show('SUO Quick Button plugin has been removed.', 'Removed', 'OK', 'Information') | Out-Null
    }
})

$btnRemoveAll.Add_Click({
    Run-Task {
        param($sp)
        $msg = 'Remove Millennium AND SUO Quick Button plugin from Steam?'
        $icon = 'Warning'
        if (Test-ScmUser $sp) {
            $msg = "WARNING: SteamCloudManager (SCM) was detected!`nUninstalling Millennium will ALSO break SCM's Steam integration.`n`nUse 'Uninstall SUO Only' if you only want to remove SUO.`n`nUninstall Millennium + SUO anyway?"
            $icon = 'Error'
        }
        $r = [System.Windows.Forms.MessageBox]::Show($msg, 'Confirm Full Uninstall', 'YesNo', $icon)
        if ($r -ne 'Yes') { Set-GuiStatus 'Cancelled.' 0; return }
        Set-GuiStatus 'Closing Steam...' 5
        Stop-SteamGracefully $sp
        Uninstall-Millennium $sp
        Set-GuiStatus 'Starting Steam...' 100
        Start-SteamClient $sp
        Set-GuiStatus 'Millennium and SUO removed.' 100
        [System.Windows.Forms.MessageBox]::Show('Millennium and SUO Quick Button have been completely uninstalled.', 'Removed', 'OK', 'Information') | Out-Null
    }
})

$btnRestartSteam.Add_Click({
    Run-Task {
        param($sp)
        Set-GuiStatus 'Closing Steam...' 25
        Stop-SteamGracefully $sp
        Set-GuiStatus 'Starting Steam...' 75
        Start-SteamClient $sp
        Set-GuiStatus 'Steam restarted!' 100
    }
})

Refresh-Status
[void]$form.ShowDialog()