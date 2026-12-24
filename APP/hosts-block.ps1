# hosts-block.ps1 — Blocco ads/tracker a livello di sistema (file hosts di Windows).
# Uso:  powershell -ExecutionPolicy Bypass -File hosts-block.ps1           (applica)
#       powershell -ExecutionPolicy Bypass -File hosts-block.ps1 -Remove   (rimuovi)
#
# Aggiunge al file hosts una lista di domini ads (Peter Lowe's + supplemento
# popup/overlay). Funziona per TUTTI i browser, incluso il player kiosk.

param([switch]$Remove)

$hostsFile   = "$env:SystemRoot\System32\drivers\etc\hosts"
$markerStart = "# --- MovieX AdBlock START ---"
$markerEnd   = "# --- MovieX AdBlock END ---"

# Verifica privilegi di amministratore (serve per modificare il file hosts)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  Write-Host "Richiesto privilegio di amministratore. Riavvio elevato (conferma la finestra UAC)..."
  $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
  if ($Remove) { $arg += " -Remove" }
  Start-Process powershell -Verb RunAs -ArgumentList $arg
  exit
}

function Remove-Block {
  if (-not (Test-Path $hostsFile)) { return }
  $lines = [IO.File]::ReadAllLines($hostsFile)
  $out = New-Object System.Collections.Generic.List[string]
  $inside = $false
  foreach ($l in $lines) {
    if ($l.Trim() -eq $markerStart) { $inside = $true; continue }
    if ($l.Trim() -eq $markerEnd) { $inside = $false; continue }
    if (-not $inside) { $out.Add($l) }
  }
  [IO.File]::WriteAllLines($hostsFile, $out)
}

if ($Remove) {
  Remove-Block
  Write-Host "Blocco rimosso dal file hosts."
  try { ipconfig /flushdns 2>$null | Out-Null } catch {}
  Write-Host "Fatto."
  exit 0
}

# --- Scarica la lista ads ---
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Write-Host "Scarico la lista ads (Peter Lowe's)..."
$listUrl = "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext"
$wc = New-Object System.Net.WebClient
$wc.Headers.Add("User-Agent", "MovieX-adblock/1.0 (+local)")
$content = $wc.DownloadString($listUrl)
$wc.Dispose()

$domains = New-Object 'System.Collections.Generic.HashSet[string]'
foreach ($line in ($content -split "`r?`n")) {
  $l = $line.Trim()
  if ($l -eq "" -or $l[0] -eq "#") { continue }
  $parts = $l -split "\s+"
  if ($parts.Count -ge 2 -and $parts[1] -match "\.") { [void]$domains.Add($parts[1].ToLowerInvariant()) }
}

# Supplemento: reti popup/overlay aggressive (spesso usate dai siti streaming)
$extra = @(
  "popads.net", "www.popads.net", "popcash.net", "propellerads.com", "exoclick.com",
  "adsterra.com", "juicyads.com", "adcash.com", "trafficjunky.com", "hilltopads.net",
  "adtrk.io", "admaven.com", "trafficstars.com", "tsyndicate.com", "onclasrv.com",
  "doubleclick.net", "googleadservices.com", "googlesyndication.com", "adservice.google.com"
)
foreach ($d in $extra) { [void]$domains.Add($d) }

Write-Host ("Domini da bloccare: {0}" -f $domains.Count)

# --- Applica ---
Remove-Block
$entries = $domains | Sort-Object | ForEach-Object { "0.0.0.0 $_" }
$block = @($markerStart) + $entries + @($markerEnd)
$current = if (Test-Path $hostsFile) { [IO.File]::ReadAllLines($hostsFile) | Where-Object { $_.Trim() -ne "" } } else { @() }
[IO.File]::WriteAllLines($hostsFile, $current + $block)

Write-Host "Blocco applicato al file hosts."
try { ipconfig /flushdns 2>$null | Out-Null } catch {}
Write-Host "DNS svuotato. Le pubblicita' sono ora bloccate a livello di sistema."
