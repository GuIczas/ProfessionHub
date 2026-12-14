# Mirrors ProfessionHub/ into the game's AddOns folder and says whether /reload is enough.
# Usage: powershell -NoProfile -File tools/deploy.ps1
param(
    [string]$Source = (Join-Path $PSScriptRoot '..\ProfessionHub'),
    [string]$AddOns = 'C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns'
)

$ErrorActionPreference = 'Stop'
$src = (Resolve-Path $Source).Path
$name = Split-Path $src -Leaf
$dst = Join-Path $AddOns $name
$tocDst = Join-Path $dst "$name.toc"

$firstInstall = -not (Test-Path $tocDst)
$oldToc = if ($firstInstall) { $null } else { (Get-FileHash $tocDst).Hash }

# /MIR also deletes files removed from the source; only inside $dst.
robocopy $src $dst /MIR /NJH /NJS /NP /NDL | Out-Host
if ($LASTEXITCODE -ge 8) { Write-Host "deploy FAILED (robocopy exit $LASTEXITCODE)"; exit 1 }

$tocChanged = $firstInstall -or ((Get-FileHash $tocDst).Hash -ne $oldToc)
if ($tocChanged) {
    Write-Host "DEPLOYED. TOC is new or changed: restart the game client (a /reload does not pick up TOC changes)."
} else {
    Write-Host "DEPLOYED. Type /reload in game."
}
exit 0
