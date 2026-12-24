# update.ps1 — Auto-aggiornamento MovieX da GitHub + avvio.
# All'avvio confronta il commit del repository remoto con quello locale:
# se c'e' una versione nuova scarica lo zip del repository e applica i
# file, poi avvia l'app. Se GitHub non e' raggiungibile avvia comunque
# la versione locale (offline OK).
#
# Config in cima al file: Repo e Branch.

param(
  [string]$Repo = "adamsky10/MovieX",
  [string]$Branch = "main",
  [int]$Port = 8000,
  [switch]$SkipLaunch,
  [string]$ApiBase = "https://api.github.com",
  [string]$ZipBase = "https://codeload.github.com"
)

$ErrorActionPreference = "Continue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$appRoot = $PSScriptRoot                      # cartella APP
$root = Split-Path $appRoot -Parent           # cartella principale (con MovieX.bat)
$stateFile = Join-Path $root ".moviex-version"
$UA = "MovieX-updater/1.0"

# Ultimo commit del ramo (null se GitHub non e' raggiungibile).
function Get-LatestCommit {
  try {
    $url = "$ApiBase/repos/$Repo/commits/$Branch"
    return Invoke-RestMethod -Uri $url -Headers @{ "User-Agent" = $UA } -TimeoutSec 20
  } catch { return $null }
}

# Ultima release pubblicata (null se non esistono release).
function Get-LatestRelease {
  try {
    $url = "$ApiBase/repos/$Repo/releases/latest"
    return Invoke-RestMethod -Uri $url -Headers @{ "User-Agent" = $UA } -TimeoutSec 20
  } catch { return $null }
}

# Stato locale: { sha, at, files }
function Read-StoredState {
  if (-not (Test-Path $stateFile)) { return $null }
  try { return (Get-Content $stateFile -Raw | ConvertFrom-Json) } catch { return $null }
}

# Tronca lo sha a 7 caratteri (tollerante su sha corti)
function Short-Sha([string]$sha) {
  if ($sha.Length -gt 7) { return $sha.Substring(0, 7) }
  return $sha
}

# Scarica lo zip del commit e copia i file sopra la copia locale.
# Ritorna il numero di file copiati. In caso di errore non salva lo stato,
# cosi' il prossimo avvio riprova l'aggiornamento.
function Apply-Update([string]$sha, [string]$version) {
  $tmp = Join-Path $env:TEMP ("moviex-update-" + [Guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Path $tmp | Out-Null
  try {
    $zipPath = Join-Path $tmp "update.zip"
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add("User-Agent", $UA)
    $wc.DownloadFile("$zipBase/$Repo/zip/$sha", $zipPath)
    $wc.Dispose()

    if ((Get-Item $zipPath).Length -gt 200MB) {
      throw "Archivio troppo grande: controlla che APP\browser non sia dentro il repository."
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $extract = Join-Path $tmp "x"
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extract)

    $src = Get-ChildItem -Path $extract -Directory | Select-Object -First 1
    if ($null -eq $src) { $src = Get-Item $extract }

    $srcRoot = $src.FullName.TrimEnd("\")
    $n = 0
    Get-ChildItem -Path $src.FullName -Recurse -File | ForEach-Object {
      $rel = $_.FullName.Substring($srcRoot.Length).TrimStart("\", "/").Replace("\", "/")
      # Il .bat e' un launcher fisso (non va sostituito mentre cmd lo esegue)
      # e browser/ e' gestito da setup-browser.ps1: saltali sempre.
      if ($rel -eq "MovieX.bat" -or $rel -eq ".moviex-version" -or $rel -like "APP/browser/*") { return }
      $dest = Join-Path $root $rel
      $destDir = Split-Path $dest -Parent
      if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
      Copy-Item -Path $_.FullName -Destination $dest -Force -ErrorAction Stop
      $n++
    }

    @{ sha = $sha; at = (Get-Date).ToString("o"); files = $n; version = $version } | ConvertTo-Json -Compress | Set-Content -Path $stateFile -Encoding UTF8
    return $n
  } finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Write-Host "=============================================="
Write-Host "  MovieX - catalogo streaming"
Write-Host "=============================================="
Write-Host ""

Write-Host ("Controllo aggiornamenti (GitHub: {0})..." -f $Repo)
$latest = Get-LatestCommit
$release = Get-LatestRelease
$stored = Read-StoredState
$version = if ($release) { $release.tag_name } else { $null }

if ($null -eq $latest) {
  Write-Host "Impossibile contattare GitHub: avvio la versione locale."
} elseif ($stored -and ($stored.sha -eq $latest.sha)) {
  if ($version) { Write-Host ("MovieX e' aggiornato alla versione {0} (ultimo controllo: {1})." -f $version, $stored.at) }
  else { Write-Host ("MovieX e' aggiornato (ultimo controllo: {0})." -f $stored.at) }
  if ($version -and $stored.version -ne $version) {
    @{ sha = $stored.sha; at = $stored.at; files = $stored.files; version = $version } | ConvertTo-Json -Compress | Set-Content -Path $stateFile -Encoding UTF8
  }
} else {
  $old = if ($stored) { Short-Sha $stored.sha } else { "nessuna (prima installazione)" }
  $msg = if ($latest.commit.message) { ($latest.commit.message -split "`n")[0] } else { "" }
  $verTxt = if ($version) { "  [versione {0}]" -f $version } else { "" }
  Write-Host ("Aggiornamento disponibile: {0} -> {1}  ({2}){3}" -f $old, (Short-Sha $latest.sha), $msg, $verTxt)
  try {
    $n = Apply-Update $latest.sha $version
    Write-Host ("Aggiornamento completato: {0} file aggiornati." -f $n)
  } catch {
    Write-Host ("Errore durante l'aggiornamento ({0}): avvio la versione locale." -f $_.Exception.Message)
  }
}
Write-Host ""

if (-not $SkipLaunch) {
  $setup = Join-Path $appRoot "setup-browser.ps1"
  $serve = Join-Path $appRoot "serve.ps1"
  if (-not (Test-Path $serve)) {
    Write-Host "ERRORE: serve.ps1 non trovato. Riavvia per scaricare l'app."
    if ($Host.Name -eq "ConsoleHost") { Read-Host "Premi INVIO per uscire" }
    exit 1
  }
  Write-Host "Verifica del browser integrato (Chromium + uBlock)..."
  if (Test-Path $setup) { & $setup }
  Write-Host ""
  Write-Host "Avvio del server e del browser..."
  Write-Host "(per fermare tutto: chiudi questa finestra)"
  Write-Host ""
  & $serve -Port $Port -OpenBrowser
}
