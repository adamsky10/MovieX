# setup-browser.ps1 — Verifica/scarica il Chromium portatile (ungoogled) + uBlock Origin.
# Chiamato da MovieX.bat a ogni avvio: scarica SOLO se il browser manca o se esiste
# una versione piu' nuova online. Non blocca mai l'avvio (in caso di errori avvisa e prosegue).

Add-Type -AssemblyName System.IO.Compression.FileSystem
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$root = $PSScriptRoot
$browserDir = Join-Path $root "browser"
$versionFile = Join-Path $browserDir "version.txt"
New-Item -ItemType Directory -Force -Path $browserDir | Out-Null

function Download-File([string]$url, [string]$out) {
  $wc = New-Object System.Net.WebClient
  $wc.Headers.Add("User-Agent", "MovieX-setup/1.0")
  $wc.DownloadFile($url, $out)
  $wc.Dispose()
}
function Extract-Zip([string]$zip, [string]$dest) {
  if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
  [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $dest)
}

# ---------- Chromium: verifica presenza + versione online ----------
$chromeExe = Get-ChildItem -Path (Join-Path $browserDir "chromium") -Recurse -Filter "chrome.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
$installedTag = ""
if (Test-Path $versionFile) { $installedTag = (Get-Content $versionFile -Raw).Trim() }

$rel = $null
try {
  $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/ungoogled-software/ungoogled-chromium-windows/releases/latest" -Headers @{ "User-Agent" = "MovieX-setup/1.0" } -TimeoutSec 20
} catch { Write-Host "Avviso: impossibile contattare GitHub (offline?). Si prosegue con quello gia' presente." }

$onlineTag = if ($rel) { $rel.tag_name } else { $null }
$needDownload = $false
if (-not $chromeExe) { $needDownload = $true; Write-Host "Chromium non presente: verra' scaricato." }
elseif ($onlineTag -and $installedTag -ne $onlineTag) { $needDownload = $true; Write-Host ("Aggiornamento Chromium: {0} -> {1}" -f $installedTag, $onlineTag) }
elseif ($onlineTag) { Write-Host ("Chromium aggiornato (versione {0})." -f $installedTag) }
else { Write-Host "Chromium presente (verifica online saltata)." }

if ($needDownload) {
  if (-not $onlineTag -or -not $rel) {
    Write-Host "ATTENZIONE: nessuna connessione per scaricare il browser. Si usera' il browser di default."
  } else {
    try {
      $assets = $rel.assets | Where-Object { $_.name -match '\.zip$' -and $_.name -match 'win' }
      $asset = $assets | Where-Object { $_.name -match 'x64' } | Select-Object -First 1
      if (-not $asset) { $asset = $assets | Select-Object -First 1 }
      if ($asset) {
        Write-Host ("Download {0} ({1} MB)... puo' richiedere qualche minuto." -f $asset.name, [Math]::Round($asset.size / 1MB, 1))
        $czip = Join-Path $browserDir "chromium.zip"
        Download-File $asset.browser_download_url $czip
        Write-Host "Estrazione del browser..."
        Extract-Zip $czip (Join-Path $browserDir "chromium")
        Remove-Item $czip
        Set-Content -Path $versionFile -Value $onlineTag
        Write-Host ("Chromium installato: versione {0}." -f $onlineTag)
      }
    } catch { Write-Host ("ERRORE durante il download del browser: " + $_.Exception.Message) }
  }
}

# ---------- uBlock: scarica solo se manca ----------
$ublockDir = Join-Path $browserDir "ublock"
if (Test-Path (Join-Path $ublockDir "manifest.json")) {
  Write-Host "uBlock Origin presente."
} else {
  Write-Host "uBlock Origin non presente: verra' scaricato."
  try {
    $ubrel = Invoke-RestMethod -Uri "https://api.github.com/repos/gorhill/uBlock/releases/latest" -Headers @{ "User-Agent" = "MovieX-setup/1.0" } -TimeoutSec 20
    $ubasset = $ubrel.assets | Where-Object { $_.name -match 'chromium\.zip$' } | Select-Object -First 1
    if ($ubasset) {
      $uzip = Join-Path $browserDir "ublock.zip"
      Download-File $ubasset.browser_download_url $uzip
      $utmp = Join-Path $browserDir "ublock_tmp"
      Extract-Zip $uzip $utmp
      Remove-Item $uzip
      $manifest = Get-ChildItem -Path $utmp -Recurse -Filter "manifest.json" -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($manifest) {
        if (Test-Path $ublockDir) { Remove-Item $ublockDir -Recurse -Force }
        Move-Item -Path $manifest.Directory.FullName -Destination $ublockDir
      }
      Remove-Item $utmp -Recurse -Force -ErrorAction SilentlyContinue
      Write-Host "uBlock Origin installato."
    }
  } catch { Write-Host "Avviso: impossibile scaricare uBlock Origin (offline?)." }
}
