@echo off
setlocal
set "MIHON_BAT=%~f0"
set "MIHON_NOPAUSE="
if /I "%~1"=="--no-pause" set "MIHON_NOPAUSE=1"

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$raw = [System.IO.File]::ReadAllText($env:MIHON_BAT); $sep = '::###PS_' + 'START###'; $idx = $raw.IndexOf($sep); if ($idx -lt 0) { throw 'Installer script marker not found.' }; $ps = $raw.Substring($idx + $sep.Length); & ([scriptblock]::Create($ps))"
set "MIHON_RC=%ERRORLEVEL%"

if not defined MIHON_NOPAUSE (
    echo.
    pause
)
exit /b %MIHON_RC%

::###PS_START###
$ErrorActionPreference = "Stop"

try {
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "  Stremio Mihon Mod - One-Click Installer / Repair" -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host ""

    # 1. Locate official Stremio Desktop installation
    $stremioCandidates = @(
        (Join-Path $env:LOCALAPPDATA "Programs\Stremio\stremio-shell-ng.exe"),
        (Join-Path $env:ProgramFiles "Stremio\stremio-shell-ng.exe"),
        (Join-Path ${env:ProgramFiles(x86)} "Stremio\stremio-shell-ng.exe")
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $stremioShell = $stremioCandidates | Select-Object -First 1
    if (-not $stremioShell) {
        throw "Official Stremio Desktop (stremio-shell-ng.exe) was not found. Please install Stremio first."
    }
    $stremioVersion = (Get-Item -LiteralPath $stremioShell).VersionInfo.ProductVersion
    Write-Host "[1/5] Found Stremio Desktop v$stremioVersion at:" -ForegroundColor Green
    Write-Host "      $stremioShell"

    # 2. Resolve mod paths and ensure build + launcher exist
    Write-Host "[2/5] Verifying Mihon Mod WebUI build and native launcher..." -ForegroundColor Cyan
    $scriptDir = Split-Path -Parent $env:MIHON_BAT
    $webDir = $null
    $targetExe = $null
    $mirrorExe = $null

    if (Test-Path -LiteralPath (Join-Path $scriptDir "stremio-web\http_server.js")) {
        $webDir = Join-Path $scriptDir "stremio-web"
        $targetExe = Join-Path $scriptDir "StremioMihon.exe"
        $mirrorExe = Join-Path $webDir "launcher\StremioMihon.exe"
    } elseif (Test-Path -LiteralPath (Join-Path $scriptDir "..\http_server.js")) {
        $webDir = (Resolve-Path -LiteralPath (Join-Path $scriptDir "..")).Path
        $parentRoot = Split-Path -Parent $webDir
        if (Test-Path -LiteralPath (Join-Path $parentRoot "StremioMihon.exe")) {
            $targetExe = Join-Path $parentRoot "StremioMihon.exe"
            $mirrorExe = Join-Path $scriptDir "StremioMihon.exe"
        } else {
            $targetExe = Join-Path $scriptDir "StremioMihon.exe"
        }
    } elseif (Test-Path -LiteralPath (Join-Path $scriptDir "http_server.js")) {
        $webDir = $scriptDir
        $targetExe = Join-Path $scriptDir "launcher\StremioMihon.exe"
    } else {
        throw "Could not locate stremio-web/http_server.js relative to $scriptDir"
    }

    $csFile = Join-Path $webDir "launcher\StremioMihon.cs"
    $buildIndex = Join-Path $webDir "build\index.html"

    if (-not (Test-Path -LiteralPath $buildIndex)) {
        Write-Host "      build/index.html missing. Installing dependencies and building frontend..." -ForegroundColor Yellow
        Push-Location -LiteralPath $webDir
        try {
            if (Get-Command pnpm -ErrorAction SilentlyContinue) {
                & pnpm install
                if ($LASTEXITCODE -ne 0) { throw "pnpm install failed." }
                & pnpm run build
                if ($LASTEXITCODE -ne 0) { throw "pnpm run build failed." }
            } elseif (Get-Command npm -ErrorAction SilentlyContinue) {
                & npm install
                if ($LASTEXITCODE -ne 0) { throw "npm install failed." }
                & npm run build
                if ($LASTEXITCODE -ne 0) { throw "npm run build failed." }
            } else {
                throw "Neither pnpm nor npm was found in PATH, and build/index.html is missing."
            }
        } finally {
            Pop-Location
        }
    }
    Write-Host "      [OK] Custom WebUI build ready: $buildIndex"

    $needCompile = -not (Test-Path -LiteralPath $targetExe)
    if (-not $needCompile -and (Test-Path -LiteralPath $csFile)) {
        $exeTime = (Get-Item -LiteralPath $targetExe).LastWriteTimeUtc
        $csTime = (Get-Item -LiteralPath $csFile).LastWriteTimeUtc
        if ($csTime -gt $exeTime) { $needCompile = $true }
    }
    if ($needCompile) {
        if (-not (Test-Path -LiteralPath $csFile)) {
            throw "Launcher binary missing and source not found at $csFile"
        }
        $csc = @(
            (Join-Path $env:WINDIR "Microsoft.NET\Framework64\v4.0.30319\csc.exe"),
            (Join-Path $env:WINDIR "Microsoft.NET\Framework\v4.0.30319\csc.exe")
        ) | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if (-not $csc) {
            throw "C# compiler (csc.exe) not found under .NET Framework v4.0.30319."
        }
        Write-Host "      Compiling StremioMihon.exe..."
        & $csc /nologo /target:winexe /optimize+ "/out:$targetExe" "$csFile"
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $targetExe)) {
            throw "Failed to compile StremioMihon.exe"
        }
        if ($mirrorExe -and ($mirrorExe -ne $targetExe)) {
            Copy-Item -LiteralPath $targetExe -Destination $mirrorExe -Force
        }
    }
    Write-Host "      [OK] Native launcher ready: $targetExe"

    # 3. Stop any running Stremio / local WebUI processes so NO_CORS=1 and build take effect cleanly
    Write-Host "[3/5] Stopping any running Stremio processes..." -ForegroundColor Cyan
    foreach ($name in @("stremio-shell-ng", "stremio-runtime")) {
        Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object {
            try { $_.Kill(); $_.WaitForExit(2000) | Out-Null } catch {}
        }
    }
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" -ErrorAction SilentlyContinue | Where-Object {
        $_.CommandLine -and $_.CommandLine -like "*http_server.js*" -and $_.CommandLine -like "*$webDir*"
    } | ForEach-Object {
        try { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Milliseconds 300

    # 4. Restore Start Menu, Desktop, and Taskbar shortcuts
    Write-Host "[4/5] Restoring Start Menu and Desktop shortcuts..." -ForegroundColor Cyan
    $wsh = New-Object -ComObject WScript.Shell
    $targetDir = Split-Path -Parent $targetExe
    $updatedShortcuts = New-Object System.Collections.Generic.List[string]

    function Set-MihonShortcut([string]$lnkPath) {
        $sc = $wsh.CreateShortcut($lnkPath)
        $sc.TargetPath = $targetExe
        $sc.Arguments = ""
        $sc.WorkingDirectory = $targetDir
        $sc.IconLocation = "$stremioShell,0"
        $sc.Description = "Stremio with Tachiyomi / Mihon Categories, Genre Filtering & In-Library Search Mod"
        $sc.Save()
        $updatedShortcuts.Add($lnkPath)
    }

    $startMenuPrograms = [Environment]::GetFolderPath("Programs")
    $startMenuLnk = Join-Path $startMenuPrograms "Stremio.lnk"
    $startMenuOrig = Join-Path $startMenuPrograms "Stremio (Original).lnk"
    if ((Test-Path -LiteralPath $startMenuLnk) -and -not (Test-Path -LiteralPath $startMenuOrig)) {
        try {
            $existing = $wsh.CreateShortcut($startMenuLnk)
            if ($existing.TargetPath -like "*stremio-shell-ng.exe*") {
                Copy-Item -LiteralPath $startMenuLnk -Destination $startMenuOrig -Force
            }
        } catch {}
    }
    Set-MihonShortcut $startMenuLnk

    $startMenuSubLnk = Join-Path $startMenuPrograms "Stremio\Stremio.lnk"
    if (Test-Path -LiteralPath $startMenuSubLnk) {
        Set-MihonShortcut $startMenuSubLnk
    }

    $desktopDir = [Environment]::GetFolderPath("Desktop")
    $desktopLinks = @()
    if (Test-Path -LiteralPath $desktopDir) {
        $desktopLinks = @(Get-ChildItem -LiteralPath $desktopDir -Filter "*.lnk" -Recurse -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -ieq "Stremio.lnk" -or $_.Name -ieq "Stremio (Mihon Mod).lnk"
        })
    }
    if ($desktopLinks.Count -gt 0) {
        foreach ($lnk in $desktopLinks) {
            Set-MihonShortcut $lnk.FullName
        }
    } else {
        Set-MihonShortcut (Join-Path $desktopDir "Stremio (Mihon Mod).lnk")
    }

    $publicDesktopLnk = Join-Path $env:PUBLIC "Desktop\Stremio.lnk"
    if (Test-Path -LiteralPath $publicDesktopLnk) {
        try { Set-MihonShortcut $publicDesktopLnk } catch {}
    }

    $taskbarDir = Join-Path $env:APPDATA "Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"
    if (Test-Path -LiteralPath $taskbarDir) {
        Get-ChildItem -LiteralPath $taskbarDir -Filter "*Stremio*.lnk" -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $existing = $wsh.CreateShortcut($_.FullName)
                if ($existing.TargetPath -like "*stremio-shell-ng.exe*" -or $existing.TargetPath -like "*StremioMihon.exe*") {
                    Set-MihonShortcut $_.FullName
                }
            } catch {}
        }
    }

    foreach ($p in $updatedShortcuts) {
        Write-Host "      [OK] $p"
    }

    # 5. Launch and verify WebUI + CORS streaming server
    Write-Host "[5/5] Launching Stremio Mihon Mod and verifying services..." -ForegroundColor Cyan
    Start-Process -FilePath $targetExe -WorkingDirectory $targetDir

    $webOk = $false
    $corsOk = $false
    for ($i = 0; $i -lt 24; $i++) {
        if (-not $webOk) {
            try {
                $r1 = Invoke-WebRequest -Uri "http://localhost:8080/" -UseBasicParsing -TimeoutSec 2 -ErrorAction Stop
                if ($r1.StatusCode -eq 200) { $webOk = $true }
            } catch {}
        }
        if (-not $corsOk) {
            try {
                $r2 = Invoke-WebRequest -Uri "http://127.0.0.1:11470/settings" -Headers @{ Origin = "http://localhost:8080" } -UseBasicParsing -TimeoutSec 2 -ErrorAction Stop
                if ($r2.StatusCode -eq 200 -and $r2.Headers["Access-Control-Allow-Origin"] -eq "*") { $corsOk = $true }
            } catch {}
        }
        if ($webOk -and $corsOk) { break }
        Start-Sleep -Milliseconds 500
    }

    Write-Host ""
    if ($webOk) {
        Write-Host "      [OK] Custom WebUI active on http://localhost:8080" -ForegroundColor Green
    } else {
        Write-Host "      [WARN] Port 8080 did not respond within 12s" -ForegroundColor Yellow
    }

    if ($corsOk) {
        Write-Host "      [OK] Streaming server CORS active on http://127.0.0.1:11470" -ForegroundColor Green
    } else {
        Write-Host "      [WARN] Streaming server on 11470 did not respond within 12s" -ForegroundColor Yellow
    }

    if (-not ($webOk -and $corsOk)) {
        Write-Host ""
        Write-Host "Shortcuts were restored, but live service verification timed out." -ForegroundColor Yellow
        [Environment]::Exit(1)
    }

    Write-Host ""
    Write-Host "Done! Stremio v$stremioVersion is restored with Mihon Mod." -ForegroundColor Green
    [Environment]::Exit(0)
}
catch {
    Write-Host ""
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    [Environment]::Exit(1)
}
