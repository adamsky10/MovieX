# adblock.ps1 — Blocco di domini ads/tracker con lista open-source auto-aggiornante.
# Fonte: HaGeZi Ultimate (https://github.com/hagezi/dns-blocklists) formato wildcard.
# La lista viene scaricata in blocklist.txt e aggiornata automaticamente ogni 24h.

$script:AdblockFile    = Join-Path $PSScriptRoot "blocklist.txt"
$script:AdblockMeta    = Join-Path $PSScriptRoot "blocklist.meta"
$script:BlocklistUrl   = "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/ultimate.txt"
$script:RefreshHours   = 24
$script:AdblockDomains = New-Object 'System.Collections.Generic.HashSet[string]'
$script:AdblockUpdated = $null
$script:AdblockSource  = "HaGeZi Ultimate (wildcard)"

function Download-Blocklist {
  param([string]$OutFile)
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $tmp = "$OutFile.tmp"
    $wc = New-Object System.Net.WebClient
    $wc.Headers.Add("User-Agent", "MovieX-adblock/1.0 (+local)")
    $wc.DownloadFile($script:BlocklistUrl, $tmp)
    $wc.Dispose()
    Move-Item -Force $tmp $OutFile
    return $true
  } catch {
    if (Test-Path "$OutFile.tmp") { Remove-Item "$OutFile.tmp" -ErrorAction SilentlyContinue }
    return $false
  }
}

function Read-Blocklist {
  param([string]$Path)
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  if (-not (Test-Path $Path -PathType Leaf)) { return $set }
  foreach ($line in [IO.File]::ReadLines($Path)) {
    $l = $line.Trim()
    if ($l -eq "" -or $l[0] -eq "#" -or $l[0] -eq "!" -or $l[0] -eq "[") { continue }
    if ($l -match "[/|^]" -or $l -match "^\d") { continue }   # salta pattern URL / formato hosts
    $d = $l.TrimStart("*").TrimStart(".").Trim().ToLowerInvariant()
    if ($d.Length -gt 2 -and $d.Contains(".") -and -not $d.Contains(":")) { [void]$set.Add($d) }
  }
  return $set
}

function Test-AdblockFresh {
  if (-not (Test-Path $script:AdblockFile -PathType Leaf)) { return $false }
  if (-not (Test-Path $script:AdblockMeta -PathType Leaf)) { return $false }
  $stored = (Get-Content $script:AdblockMeta -Raw -ErrorAction SilentlyContinue)
  if (-not $stored -or $stored.Trim() -ne $script:AdblockSource) { return $false }
  $age = (Get-Date).ToUniversalTime() - (Get-Item $script:AdblockFile).LastWriteTimeUtc
  return ($age.TotalHours -lt $script:RefreshHours)
}

function Initialize-Adblock {
  if (-not (Test-AdblockFresh)) {
    Write-Host "Adblock: scarico la lista blocchi (HaGeZi Ultimate)..."
    if (Download-Blocklist -OutFile $script:AdblockFile) {
      Set-Content -Path $script:AdblockMeta -Value $script:AdblockSource -NoNewline -ErrorAction SilentlyContinue
      $script:AdblockUpdated = (Get-Date).ToUniversalTime()
    }
  }
  $script:AdblockDomains = Read-Blocklist -Path $script:AdblockFile
  if ($script:AdblockUpdated -eq $null -and (Test-Path $script:AdblockFile -PathType Leaf)) {
    $script:AdblockUpdated = (Get-Item $script:AdblockFile).LastWriteTimeUtc
  }
  Write-Host ("Adblock: {0} domini bloccati." -f $script:AdblockDomains.Count)
}

function Refresh-Adblock {
  if (-not (Test-AdblockFresh)) {
    if (Download-Blocklist -OutFile $script:AdblockFile) {
      Set-Content -Path $script:AdblockMeta -Value $script:AdblockSource -NoNewline -ErrorAction SilentlyContinue
      $script:AdblockUpdated = (Get-Date).ToUniversalTime()
    }
  }
  $script:AdblockDomains = Read-Blocklist -Path $script:AdblockFile
}

function Test-AdblockHost {
  param([string]$Hostname)
  if ([string]::IsNullOrEmpty($Hostname) -or $script:AdblockDomains.Count -eq 0) { return $false }
  $h = $Hostname.ToLowerInvariant().TrimEnd(".")
  while ($h.Length -gt 0) {
    if ($script:AdblockDomains.Contains($h)) { return $true }
    $dot = $h.IndexOf(".")
    if ($dot -lt 0) { break }
    $h = $h.Substring($dot + 1)
  }
  return $false
}

function Get-AdblockStatus {
  $o = [ordered]@{
    enabled = $true
    ok      = ($script:AdblockDomains.Count -gt 0)
    source  = $script:AdblockSource
    url     = $script:BlocklistUrl
    domains = $script:AdblockDomains.Count
    updated = if ($script:AdblockUpdated) { $script:AdblockUpdated.ToString("o") } else { $null }
  }
  return ($o | ConvertTo-Json -Compress)
}
