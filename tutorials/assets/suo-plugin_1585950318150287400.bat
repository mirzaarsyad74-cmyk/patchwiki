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