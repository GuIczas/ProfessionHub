# Installs the Discord board updater so it runs hidden whenever you log in to Windows.
#   powershell -ExecutionPolicy Bypass -File setup-autostart.ps1            install (or update) and start it now
#   powershell -ExecutionPolicy Bypass -File setup-autostart.ps1 -Remove    stop it and remove it from startup
# It copies professionhub_discord.py, config.json and state.json to "Documents\ProfessionHub Discord" (so it keeps
# working wherever this folder is), puts a shortcut in your Startup folder and runs it with pythonw (no window).
# What it does is written to companion.log in that folder.
param([switch]$Remove)
$ErrorActionPreference = "Stop"

$here = $PSScriptRoot
$target = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "ProfessionHub Discord"
$startup = [Environment]::GetFolderPath("Startup")
$link = Join-Path $startup "ProfessionHub Discord.lnk"
$script = Join-Path $target "professionhub_discord.py"

function Stop-Updater {
    Get-CimInstance Win32_Process -Filter "Name = 'pythonw.exe'" |
        Where-Object { $_.CommandLine -like "*professionhub_discord.py*" } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host "Stopped the running updater ($($_.ProcessId))." }
}

if ($Remove) {
    Stop-Updater
    if (Test-Path $link) { Remove-Item $link; Write-Host "Removed it from Windows startup." }
    Write-Host "Its files stay in $target (delete the folder if you don't need them)."
    return
}

$py = Get-Command pythonw.exe -ErrorAction SilentlyContinue
if (-not $py) { throw "pythonw.exe not found: install Python 3.9+ from python.org and tick 'Add python.exe to PATH'." }
if (-not (Test-Path (Join-Path $here "config.json"))) { throw "Make config.json first (copy config.example.json and add your webhook URL)." }

Stop-Updater
New-Item -ItemType Directory -Force -Path $target | Out-Null
Copy-Item (Join-Path $here "professionhub_discord.py") $target -Force
Copy-Item (Join-Path $here "config.json") $target -Force
# state.json remembers which Discord messages it posted: copied once, so the board is edited instead of posted again
if ((Test-Path (Join-Path $here "state.json")) -and -not (Test-Path (Join-Path $target "state.json"))) {
    Copy-Item (Join-Path $here "state.json") $target
}

$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($link)
$lnk.TargetPath = $py.Source
$lnk.Arguments = '"' + $script + '"'
$lnk.WorkingDirectory = $target
$lnk.Description = "ProfessionHub Discord board updater"
$lnk.Save()

Start-Process -FilePath $py.Source -ArgumentList ('"' + $script + '"') -WorkingDirectory $target
Write-Host "Installed in $target"
Write-Host "Starts hidden at every Windows login, and is running now. Log: $target\companion.log"
Write-Host "Remove it: powershell -ExecutionPolicy Bypass -File setup-autostart.ps1 -Remove"
