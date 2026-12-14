# Checks the ProfessionHub addon: TOC interface, TOC file list vs disk, optional luacheck.
# Usage: powershell -NoProfile -File tools/check.ps1 [-Addon ProfessionHub]
param([string]$Addon = (Join-Path $PSScriptRoot '..\ProfessionHub'))

$ErrorActionPreference = 'Stop'
$addonDir = (Resolve-Path $Addon).Path
$name = Split-Path $addonDir -Leaf
$toc = Join-Path $addonDir "$name.toc"
$errors = 0; $warnings = 0
function Fail($m) { Write-Host "ERROR  $m"; $script:errors++ }
function Warn($m) { Write-Host "WARN   $m"; $script:warnings++ }

if (-not (Test-Path $toc)) { Fail "missing $name.toc"; exit 1 }
$lines = Get-Content $toc

if (-not ($lines -match '^## Interface:\s*16001\s*$')) { Fail "TOC lacks '## Interface: 16001'" }
foreach ($key in 'Title', 'Version', 'SavedVariables') {
    if (-not ($lines -match "^## ${key}:")) { Warn "TOC lacks '## ${key}:'" }
}

# Every listed file must exist (case-sensitive match, as some clients are picky).
$listed = @{}
foreach ($l in $lines) {
    $f = $l.Trim()
    if ($f -eq '' -or $f.StartsWith('#')) { continue }
    $listed[$f.Replace('/', '\').ToLower()] = $true
    $path = Join-Path $addonDir $f
    if (-not (Test-Path $path)) { Fail "TOC lists missing file: $f" }
    else {
        $real = (Get-Item $path).FullName.Substring($addonDir.Length + 1)
        if ($real -cne $f.Replace('/', '\')) { Warn "case differs: TOC '$f', disk '$real'" }
    }
}

# Lua files on disk that the TOC never loads.
Get-ChildItem $addonDir -Recurse -Filter *.lua | ForEach-Object {
    $rel = $_.FullName.Substring($addonDir.Length + 1)
    if (-not $listed.ContainsKey($rel.ToLower())) { Warn "not in TOC: $rel" }
}

if (Get-Command luacheck -ErrorAction SilentlyContinue) {
    Write-Host "running luacheck..."
    & luacheck $addonDir --no-color --codes -q --std lua51 --globals ProfessionHubDB ProfessionHubCharDB SLASH_PROFESSIONHUB1 SLASH_PROFESSIONHUB2 --allow-defined-top --no-max-line-length --read-globals SlashCmdList
    if ($LASTEXITCODE -ge 2) { $errors++ }
} else {
    Write-Host "luacheck not installed: skipped Lua lint"
}

Write-Host "done: $errors error(s), $warnings warning(s)"
exit ([int]($errors -gt 0))
