# Builds a release of ProfessionHub for GitHub (decided 2026-12-14: public repo, installer with updates):
#   dist\release\ProfessionHub-<version>.zip   the addon (upload it to the GitHub release)
#   dist\release\Install-ProfessionHub.cmd      the installer with the repo filled in (post it in Discord)
# The version comes from ProfessionHub.toc (## Version). The repo comes from tools\release.json: { "repo": "owner/name" }.
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$cfgPath = Join-Path $PSScriptRoot "release.json"
if (-not (Test-Path $cfgPath)) { throw "Create tools\release.json with { `"repo`": `"your-github-name/ProfessionHub`" } first." }
$repo = (Get-Content $cfgPath -Raw | ConvertFrom-Json).repo
if ($repo -notmatch "^[\w.-]+/[\w.-]+$") { throw "tools\release.json: repo must look like owner/name" }

$toc = Join-Path $root "ProfessionHub\ProfessionHub.toc"
$version = ((Select-String -Path $toc -Pattern "^## Version:\s*(.+)$").Matches[0].Groups[1].Value).Trim()
$out = Join-Path $root "dist\release"
New-Item -ItemType Directory -Force -Path $out | Out-Null
Get-ChildItem $out -Filter "ProfessionHub-*.zip" | Remove-Item

# The zip holds the ProfessionHub folder at its top, as the installer and manual installs expect. Entries are added
# one by one with "/" separators: Windows PowerShell's CreateFromDirectory writes "\", which other unzip tools misread.
$zip = Join-Path $out "ProfessionHub-$version.zip"
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$src = Join-Path $root "ProfessionHub"
$archive = [System.IO.Compression.ZipFile]::Open($zip, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in Get-ChildItem $src -Recurse -File) {
        $rel = "ProfessionHub/" + $file.FullName.Substring($src.Length + 1).Replace("\", "/")
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $rel)
    }
} finally { $archive.Dispose() }

$installer = Get-Content (Join-Path $root "installer\Install-ProfessionHub.cmd") -Raw
$installer = $installer.Replace('$Repo = "__REPO__"', '$Repo = "' + $repo + '"')
[IO.File]::WriteAllText((Join-Path $out "Install-ProfessionHub.cmd"), $installer)

Write-Host "Built ProfessionHub $version for $repo in dist\release:"
Get-ChildItem $out | ForEach-Object { Write-Host ("  {0}  ({1:N0} KB)" -f $_.Name, ($_.Length / 1KB)) }
Write-Host ""
Write-Host "Publish: https://github.com/$repo/releases/new  -> tag v$version, title ProfessionHub $version,"
Write-Host "attach ProfessionHub-$version.zip, Publish release. Installers already out there pick it up."
