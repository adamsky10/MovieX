# make-zip.ps1 — Crea lo zip di distribuzione MovieX.
# Uso: powershell -NoProfile -ExecutionPolicy Bypass -File make-zip.ps1 [-Version "1.0.0"]
# Produce MovieX-v<versione>.zip con dentro la cartella "MovieX" pronta all'uso
# (senza browser, blocklist e file di stato: vengono scaricati al primo avvio).
param([string]$Version = "1.0.0")

$root = Split-Path $PSScriptRoot -Parent          # cartella principale (con MovieX.bat)
$zipOut = Join-Path (Split-Path $root -Parent) ("MovieX-v{0}.zip" -f $Version)
$stage = Join-Path $env:TEMP ("moviex-zip-" + [Guid]::NewGuid().ToString("N"))
$appDir = Join-Path $stage "MovieX"
New-Item -ItemType Directory -Path $appDir -Force | Out-Null

# File da includere: tutto tranne browser/, blocklist, stato e zip
Get-ChildItem -Path $root -Recurse -Force -File | ForEach-Object {
  $rel = $_.FullName.Substring($root.Length).TrimStart("\").Replace("\", "/")
  if ($rel -like "APP/browser/*" -or $rel -eq "APP/blocklist.txt" -or $rel -eq "APP/blocklist.meta" -or $rel -eq ".moviex-version" -or $rel -like "*.zip") { return }
  $dest = Join-Path $appDir $rel
  $destDir = Split-Path $dest -Parent
  if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
  Copy-Item -Path $_.FullName -Destination $dest -Force
}

if (Test-Path $zipOut) { Remove-Item $zipOut -Force }
Compress-Archive -Path (Join-Path $stage "MovieX") -DestinationPath $zipOut -CompressionLevel Optimal
Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ("Zip creato: {0}" -f $zipOut)
