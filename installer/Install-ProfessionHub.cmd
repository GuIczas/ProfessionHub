<# : batch part - runs the PowerShell part below, then waits so the window stays readable
@echo off
title ProfessionHub installer
powershell -NoProfile -ExecutionPolicy Bypass -Command "$env:PH_SELF='%~f0'; iex ((Get-Content -LiteralPath '%~f0' -Raw))"
echo.
pause
exit /b
#>
# ProfessionHub installer and updater for WoW: Forever (GPL v3).
# Installs the newest release from GitHub into World of Warcraft\_forever_\Interface\AddOns\ProfessionHub,
# or updates an older one. Run it again any time to update. Changes nothing else on the PC, except (if you say yes)
# a copy of itself and a desktop shortcut "Update ProfessionHub" under %LOCALAPPDATA%\ProfessionHub.

$Repo = "__REPO__"                         # owner/name on GitHub, filled in by tools/release.ps1
$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Home_ = Join-Path $env:LOCALAPPDATA "ProfessionHub"
$Saved = Join-Path $Home_ "installer.json"

function Say($text, $color = "Gray") { Write-Host $text -ForegroundColor $color }

function Test-Forever($dir) {
    if (-not $dir) { return $false }
    return (Test-Path -LiteralPath (Join-Path $dir "Interface")) -or (Test-Path -LiteralPath (Join-Path $dir "Wow.exe"))
}

# Where is WoW: Forever? Remembered path, then the usual places, then ask.
function Find-Forever {
    if ($env:PH_FOREVER) { return $env:PH_FOREVER }           # testing: a stand-in game folder
    if (Test-Path -LiteralPath $Saved) {
        $p = (Get-Content -LiteralPath $Saved -Raw | ConvertFrom-Json).forever
        if (Test-Forever $p) { return $p }
    }
    $candidates = @()
    foreach ($key in "HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft", "HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft") {
        try {
            $ip = (Get-ItemProperty -LiteralPath $key -ErrorAction Stop).InstallPath
            if ($ip) { $candidates += (Join-Path (Split-Path ($ip.TrimEnd("\")) -Parent) "_forever_") }
        } catch {}
    }
    foreach ($d in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null }).Root) {
        foreach ($rel in "Program Files (x86)\World of Warcraft\_forever_", "Program Files\World of Warcraft\_forever_",
                         "World of Warcraft\_forever_", "Games\World of Warcraft\_forever_", "Blizzard\World of Warcraft\_forever_") {
            $candidates += (Join-Path $d $rel)
        }
    }
    foreach ($c in $candidates) { if (Test-Forever $c) { return $c } }

    Say "I could not find WoW: Forever. Please pick its _forever_ folder (inside your World of Warcraft folder)." Yellow
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Pick the _forever_ folder of World of Warcraft"
    while ($true) {
        if ($dlg.ShowDialog() -ne "OK") { throw "No folder picked." }
        $p = $dlg.SelectedPath
        if (Test-Forever $p) { return $p }
        if (Test-Forever (Join-Path $p "_forever_")) { return (Join-Path $p "_forever_") }
        Say "That folder has no Interface folder or Wow.exe - pick the _forever_ folder itself." Yellow
    }
}

function Get-InstalledVersion($addon) {
    $toc = Join-Path $addon "ProfessionHub.toc"
    if (-not (Test-Path -LiteralPath $toc)) { return $null }
    $line = Select-String -LiteralPath $toc -Pattern "^## Version:\s*(.+)$" | Select-Object -First 1
    if ($line) { return $line.Matches[0].Groups[1].Value.Trim() }
    return "unknown"
}

function Compare-Version($a, $b) {   # -1, 0, 1 for dotted numbers; anything unreadable counts as older
    try { return ([version]$a).CompareTo([version]$b) } catch { return -1 }
}

try {
    Say "ProfessionHub installer" Cyan
    if ($Repo -like "__*") { throw "This installer was not built with tools/release.ps1 (no GitHub repo set)." }

    $forever = Find-Forever
    $addons = Join-Path $forever "Interface\AddOns"
    $target = Join-Path $addons "ProfessionHub"
    New-Item -ItemType Directory -Force -Path $Home_ | Out-Null
    @{ forever = $forever } | ConvertTo-Json | Set-Content -LiteralPath $Saved -Encoding UTF8
    Say "Game folder: $forever"

    Say "Checking GitHub for the newest version..."
    if ($env:PH_RELEASE_JSON) {                               # testing: a stand-in for GitHub's answer
        $release = Get-Content -LiteralPath $env:PH_RELEASE_JSON -Raw | ConvertFrom-Json
    } else {
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ "User-Agent" = "ProfessionHub-installer" }
    }
    $asset = $release.assets | Where-Object { $_.name -like "ProfessionHub-*.zip" } | Select-Object -First 1
    if (-not $asset) { throw "The newest release ($($release.tag_name)) has no ProfessionHub zip." }
    $newest = $release.tag_name.TrimStart("v")
    $installed = Get-InstalledVersion $target

    if ($installed -and (Compare-Version $installed $newest) -ge 0) {
        Say "ProfessionHub $installed is installed - that is the newest. Nothing to do." Green
    } else {
        Say ($(if ($installed) { "Updating ProfessionHub $installed -> $newest..." } else { "Installing ProfessionHub $newest..." }))
        $tmp = Join-Path $env:TEMP ("ProfessionHub-" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $tmp | Out-Null
        try {
            $zip = Join-Path $tmp "ph.zip"
            Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip -UseBasicParsing -Headers @{ "User-Agent" = "ProfessionHub-installer" }
            Expand-Archive -LiteralPath $zip -DestinationPath (Join-Path $tmp "x")
            $src = Join-Path $tmp "x\ProfessionHub"
            if (-not (Test-Path -LiteralPath (Join-Path $src "ProfessionHub.toc"))) { throw "The download does not contain the addon." }
            New-Item -ItemType Directory -Force -Path $addons | Out-Null
            # Swap safely: copy the new one next to the old, then switch; the old one is deleted only at the end.
            $fresh, $old = "$target.new", "$target.old"
            foreach ($d in $fresh, $old) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force } }
            Copy-Item -LiteralPath $src -Destination $fresh -Recurse
            if (Test-Path -LiteralPath $target) { Rename-Item -LiteralPath $target -NewName "ProfessionHub.old" }
            Rename-Item -LiteralPath $fresh -NewName "ProfessionHub"
            if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
        } finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
        Say "Done: ProfessionHub $newest is installed." Green
        if (Get-Process -Name "Wow*" -ErrorAction SilentlyContinue) {
            Say "The game is running: restart it completely (a /reload is not enough)." Yellow
        } else {
            Say "Start the game; on the character screen check that ProfessionHub is ticked under AddOns."
        }
        Say "Your settings and data are kept (they live in the game's WTF folder, not in the addon)."
    }

    # Keep a copy for later updates, and offer a desktop shortcut (asked once).
    $copy = Join-Path $Home_ "Update ProfessionHub.cmd"
    if ($env:PH_SELF -and ($env:PH_SELF -ne $copy)) { Copy-Item -LiteralPath $env:PH_SELF -Destination $copy -Force }
    $link = Join-Path ([Environment]::GetFolderPath("Desktop")) "Update ProfessionHub.lnk"
    $asked = Join-Path $Home_ "shortcut-asked"
    if (-not $env:PH_NO_SHORTCUT -and -not (Test-Path -LiteralPath $link) -and -not (Test-Path -LiteralPath $asked)) {
        New-Item -ItemType File -Path $asked -Force | Out-Null
        $answer = Read-Host "Put an 'Update ProfessionHub' shortcut on your desktop for later updates? (y/n)"
        if ($answer -match "^[yYtT]") {
            $sh = New-Object -ComObject WScript.Shell
            $lnk = $sh.CreateShortcut($link)
            $lnk.TargetPath = $copy
            $lnk.WorkingDirectory = $Home_
            $lnk.Save()
            Say "Shortcut created. Double-click it whenever the game tells you a newer ProfessionHub exists." Green
        }
    }
} catch {
    Say ("Something went wrong: " + $_.Exception.Message) Red
    Say "Nothing was half-installed: the old version stays if the download failed."
}
