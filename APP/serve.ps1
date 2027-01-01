# Server statico + proxy API per MovieX.
# Uso:  powershell -ExecutionPolicy Bypass -File serve.ps1 [-Port 8000]
#
# Serve i file della cartella e inoltra le chiamate a /api/* verso
# streaming-community.promo (stessa origine, quindi niente CORS).
param(
  [int]$Port = 8000,
  [string]$Upstream = "https://streaming-community.democrat",
  [switch]$OpenBrowser
)

$root = $PSScriptRoot

# ---------- Adblock ----------
. (Join-Path $PSScriptRoot "adblock.ps1")
Initialize-Adblock
$lastAdblockRefresh = [DateTime]::MinValue
$types = @{
  ".html" = "text/html; charset=utf-8"; ".js" = "text/javascript; charset=utf-8"
  ".css" = "text/css; charset=utf-8"; ".json" = "application/json"
  ".mp4" = "video/mp4"; ".webm" = "video/webm"; ".jpg" = "image/jpeg"; ".jpeg" = "image/jpeg"
  ".png" = "image/png"; ".webp" = "image/webp"; ".svg" = "image/svg+xml"; ".vtt" = "text/vtt"
}

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"

# Dominio attivo (puo' cambiare: il sito ruota l'URL e lo annuncia su Telegram)
$currentUpstream = $Upstream
$currentDomain = ([System.Uri]$Upstream).Host

function Send-Proxy([System.Net.HttpListenerContext]$ctx, [string]$target) {
  $res = $ctx.Response
  $req = [System.Net.HttpWebRequest]::Create($target)
  $req.Method = $ctx.Request.HttpMethod
  $req.UserAgent = $UA
  $req.Accept = "*/*"
  $req.Timeout = 30000
  $req.AllowAutoRedirect = $true
  try { $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate } catch {}
  try { $req.Headers.Add("Accept-Language", "it-IT,it;q=0.9,en;q=0.8") } catch {}
  try { $req.Referer = $currentUpstream + "/" } catch {}

  # Inoltra il body per le richieste POST (es. ping/view)
  if ($ctx.Request.HttpMethod -ne "GET" -and $ctx.Request.HttpMethod -ne "HEAD" -and $ctx.Request.HasEntityBody) {
    $req.ContentType = $ctx.Request.ContentType
    $req.ContentLength = $ctx.Request.ContentLength64
    $in = $ctx.Request.InputStream
    $out = $req.GetRequestStream()
    $buf = New-Object byte[] 65536
    while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $out.Write($buf, 0, $n) }
    $out.Close()
  }

  $resp = $null
  try { $resp = $req.GetResponse() }
  catch [System.Net.WebException] { $resp = $_.Exception.Response }

  if ($null -eq $resp) { $res.StatusCode = 502; return }

  $res.StatusCode = [int]$resp.StatusCode
  $ctype = $resp.ContentType
  if ($ctype -and $ctype -match "json") { $ctype = "application/json; charset=utf-8" }
  elseif ($ctype -and $ctype -notmatch "charset") { $ctype = "$ctype; charset=utf-8" }
  elseif (-not $ctype) { $ctype = "application/octet-stream" }
  $res.ContentType = $ctype
  try { $res.Headers.Add("Cache-Control", "no-store") } catch {}

  $rs = $resp.GetResponseStream()
  $buf = New-Object byte[] 65536
  while (($n = $rs.Read($buf, 0, $buf.Length)) -gt 0) {
    $res.OutputStream.Write($buf, 0, $n)
  }
  $rs.Close(); $resp.Close()
}

# ---------- Dettagli titolo (trama + cast) ----------
function Get-UrlText([string]$url, [int]$Timeout = 30000) {
  $req = [System.Net.HttpWebRequest]::Create($url)
  $req.UserAgent = $UA
  $req.Accept = "text/html,application/xhtml+xml"
  $req.Timeout = $Timeout
  $req.AllowAutoRedirect = $true
  try { $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate } catch {}
  $resp = $null
  try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
  if ($null -eq $resp) { return $null }
  $rs = $resp.GetResponseStream()
  $ms = New-Object System.IO.MemoryStream
  $buf = New-Object byte[] 65536
  while (($n = $rs.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
  $rs.Close(); $resp.Close()
  $bytes = $ms.ToArray(); $ms.Dispose()
  return [Text.Encoding]::UTF8.GetString($bytes)
}

# Risolve il percorso di un browser Chromium (Brave/Chrome/Edge) dal registro.
function Get-BrowserAppPath {
  foreach ($name in @("brave.exe", "chrome.exe", "msedge.exe")) {
    foreach ($key in @(
      "HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths\$name",
      "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths\$name",
      "HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\$name"
    )) {
      if (Test-Path $key) {
        $v = (Get-ItemProperty $key -ErrorAction SilentlyContinue).'(default)'
        if ($v -and (Test-Path $v)) { return $v }
      }
    }
  }
  return $null
}

$detailCache = @{}
$detailTtl = [TimeSpan]::FromHours(6)

function Get-TitleDetail([string]$id, [string]$slug) {
  $key = "$id-$slug"
  if ($detailCache.ContainsKey($key)) {
    $entry = $detailCache[$key]
    if (([DateTime]::UtcNow - $entry.at) -lt $detailTtl) { return $entry.json }
  }

  $url = "$currentUpstream/titles/$id-$slug-streaming"
  $html = Get-UrlText $url
  if ([string]::IsNullOrEmpty($html)) { return $null }

  $r = [ordered]@{ ok = $true; id = $id; plot = ""; cast = @(); director = ""; creators = @(); releaseDate = ""; networks = @(); quality = "" }

  # Trama: campo JSON "plot" (il piu' completo), con fallback al paragrafo HTML.
  $mp = [regex]::Match($html, '\\"plot\\":(\\"(.*?)\\"|null)', [System.Text.RegularExpressions.RegexOptions]::Singleline)
  if ($mp.Success -and $mp.Groups[2].Success) {
    try { $r.plot = ('"' + $mp.Groups[2].Value + '"' | ConvertFrom-Json) }
    catch { $r.plot = $mp.Groups[2].Value }
  }
  if (-not $r.plot) {
    $m = [regex]::Match($html, '<p class="tc-plot">(.*?)</p>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($m.Success) {
      $r.plot = [System.Net.WebUtility]::HtmlDecode($m.Groups[1].Value).Trim()
    }
  }
  $r.plot = ($r.plot -replace '\s+', ' ').Trim()
  $r.plot = $r.plot -replace [char]0x2026, "..."   # "…" -> "..."

  $mc = [regex]::Match($html, '\\"cast\\":(\\"([^\\]*)\\"|null)')
  if ($mc.Success -and $mc.Groups[2].Success) {
    $r.cast = @($mc.Groups[2].Value -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ })
  }

  $md = [regex]::Match($html, '\\"director\\":(\\"([^\\]*)\\"|null)')
  if ($md.Success -and $md.Groups[2].Success) { $r.director = $md.Groups[2].Value }

  $mcr = [regex]::Match($html, '\\"creators\\":\[([^\]]*)\]')
  if ($mcr.Success) {
    $r.creators = @([regex]::Matches($mcr.Groups[1].Value, '\\"([^\\"]+)\\"') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ })
  }

  $mrd = [regex]::Match($html, '\\"releaseDate\\":\\"([^\\]*)\\"')
  if ($mrd.Success) { $r.releaseDate = $mrd.Groups[1].Value }

  $mn = [regex]::Match($html, '\\"networks\\":\[([^\]]*)\]')
  if ($mn.Success) {
    $r.networks = @([regex]::Matches($mn.Groups[1].Value, '\\"([^\\"]+)\\"') | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ })
  }

  $mq = [regex]::Match($html, '\\"quality\\":(\\"([^\\]*)\\"|null)')
  if ($mq.Success -and $mq.Groups[2].Success) { $r.quality = $mq.Groups[2].Value }

  $json = ($r | ConvertTo-Json -Compress -Depth 4)
  $detailCache[$key] = @{ at = [DateTime]::UtcNow; json = $json }
  return $json
}

# ---------- Dominio dal canale Telegram ----------
$tgCache = @{}
$tgTtl = [TimeSpan]::FromHours(6)

function Get-TelegramDomain([switch]$Force) {
  $key = "tg"
  if (-not $Force -and $tgCache.ContainsKey($key) -and (([DateTime]::UtcNow - $tgCache[$key].at) -lt $tgTtl)) {
    return $tgCache[$key].domain
  }
  $domain = $null
  try {
    $html = Get-UrlText "https://t.me/s/streaming_community" 8000
    if ($html) {
      $msgs = [regex]::Matches($html, 'tgme_widget_message_text[^>]*>(.*?)</div>', [System.Text.RegularExpressions.RegexOptions]::Singleline)
      $candidate = $null
      $candidateText = $null
      foreach ($mm in $msgs) {
        $t = $mm.Groups[1].Value -replace '<[^>]+>', ' '
        $t = [System.Net.WebUtility]::HtmlDecode($t)
        if ($t -match 'Nuovo\s*:') {
          $candidate = $mm.Groups[1].Value
          $candidateText = $t
          # Ferma al primo messaggio con un href valido (non t.me/telegram)
          $hms = [regex]::Matches($candidate, 'href="(https?://[^"]+)"', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
          foreach ($hm in $hms) {
            try { $hst = ([System.Uri]$hm.Groups[1].Value).Host.ToLowerInvariant() } catch { $hst = $null }
            if ($hst -and $hst -notin @("t.me", "telegram.me", "telegram.org", "web.telegram.org")) {
              $domain = $hst
              break
            }
          }
          if ($domain) { break }
        }
      }
      if (-not $domain -and $candidate) {
        # 2) Fallback sul testo del messaggio
        if ($candidateText -match 'Nuovo\s*:\s*([^\s]+)') {
          $domain = ($Matches[1] -replace '[\[\]]', '').ToLowerInvariant()
        }
      }
      # Scarta valori senza TLD (es. "streaming-community" senza .promo)
      if ($domain -and ($domain -notmatch '\.' -or $domain -match '/' -or $domain -in @("t.me", "telegram.me", "telegram.org", "web.telegram.org"))) { $domain = $null }
    }
  } catch { $domain = $null }
  $tgCache[$key] = @{ at = [DateTime]::UtcNow; domain = $domain }
  return $domain
}

function Update-DomainFromTelegram {
  $newDomain = Resolve-WorkingDomain
  if ($newDomain -and $newDomain -ne $currentDomain) {
    Write-Host ("Dominio: passo da {0} a {1} (verificato via API)" -f $currentDomain, $newDomain)
    $script:currentDomain = $newDomain
    $script:currentUpstream = "https://" + $newDomain
  }
}

# ---------- Risoluzione dominio con verifica API ----------
# Telegram puo' annunciare domini che non servono piu' l'API (o non ancora).
# Qui il candidato viene TESTATO davvero: solo se l'API risponde "ok" il
# dominio viene adottato. In alternativa si seguono i redirect dei domini
# noti (il sito reindirizza sempre al dominio attivo).
$domainChkCache = @{}
$domainChkTtl = [TimeSpan]::FromMinutes(10)

# Testa https://<host>/api/v1/web/archive e ritorna l'host FINALE (dopo
# eventuali redirect) se l'API risponde ok, altrimenti $null.
function Test-ApiDomain([string]$hostName, [int]$Timeout = 12000) {
  try {
    $url = "https://$hostName/api/v1/web/archive?tipo=Film&count=1&limit=1"
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.UserAgent = $UA
    $req.Accept = "*/*"
    $req.Timeout = $Timeout
    $req.AllowAutoRedirect = $true
    try { $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate } catch {}
    $resp = $null
    try { $resp = $req.GetResponse() } catch [System.Net.WebException] { $resp = $_.Exception.Response }
    if ($null -eq $resp) { return $null }
    $finalHost = $null
    try { $finalHost = $resp.ResponseUri.Host.ToLowerInvariant() } catch {}
    $rs = $resp.GetResponseStream()
    $ms = New-Object System.IO.MemoryStream
    $buf = New-Object byte[] 65536
    while (($n = $rs.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
    $rs.Close(); $resp.Close()
    $body = [Text.Encoding]::UTF8.GetString($ms.ToArray()); $ms.Dispose()
    if ($body -match '"ok"\s*:\s*true') { return $finalHost }
  } catch {}
  return $null
}

# Trova un dominio con API funzionante, in ordine:
# 1) candidato da Telegram (verificato)
# 2) dominio corrente (segue redirect)
# 3) domini noti storici (seguono redirect al dominio attivo)
function Resolve-WorkingDomain([switch]$Force) {
  $key = "chk"
  if (-not $Force -and $domainChkCache.ContainsKey($key) -and (([DateTime]::UtcNow - $domainChkCache[$key].at) -lt $domainChkTtl)) {
    return $domainChkCache[$key].domain
  }
  $found = $null

  $tg = Get-TelegramDomain
  if ($tg) { $found = Test-ApiDomain $tg }

  if (-not $found) { $found = Test-ApiDomain $currentDomain }

  if (-not $found) {
    foreach ($d in @("sc.streaming-community.report", "streaming-community.report", "streaming-community.promo", "streaming-community.toys", "streaming-community.democrat")) {
      $found = Test-ApiDomain $d
      if ($found) { break }
    }
  }

  $domainChkCache[$key] = @{ at = [DateTime]::UtcNow; domain = $found }
  return $found
}

# Controllo dominio all'avvio (Telegram)
try { Update-DomainFromTelegram } catch {}

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
try {
  $listener.Start()
} catch {
  Write-Host ("ERRORE: impossibile aprire la porta {0}. Forse e' gia' in uso." -f $Port) -ForegroundColor Red
  Write-Host "Chiudi la finestra 'MovieX - Server' aperta in precedenza e riprova."
  Read-Host "Premi INVIO per uscire"
  exit 1
}
Write-Host "MovieX in ascolto su http://localhost:$Port/  (proxy -> $currentUpstream, Ctrl+C per fermare)"
if ($OpenBrowser) {
  $appUrl = "http://localhost:$Port/"
  # Usa TASSATIVAMENTE il Chromium portatile integrato. Nessun browser esterno.
  $browserExe = Get-ChildItem -Path (Join-Path $root "browser\chromium") -Recurse -Filter "chrome.exe" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
  if ($browserExe) {
    $ublockDir = Join-Path $root "browser\ublock"
    $profileDir = Join-Path $root "browser\profile"
    $args = @(
      "--user-data-dir=$profileDir",
      "--no-first-run",
      "--no-default-browser-check"
    )
    if (Test-Path (Join-Path $ublockDir "manifest.json")) {
      $args += @("--load-extension=$ublockDir", "--disable-extensions-except=$ublockDir")
    }
    $args += $appUrl
    try { Start-Process -FilePath $browserExe -ArgumentList $args }
    catch { Write-Host ("Errore nell'avvio di Chromium: " + $_.Exception.Message) }
  } else {
    Write-Host "Chromium integrato NON trovato: nessun browser esterno verra' aperto."
    Write-Host "Esegui APP\setup-browser.ps1 (o controlla la connessione) e riavvia."
  }
}

while ($listener.IsListening) {
  $ctx = $listener.GetContext()
  $res = $ctx.Response

  # Aggiornamento periodico della lista adblock e del dominio
  if (([DateTime]::UtcNow - $lastAdblockRefresh).TotalHours -ge 1) {
    $lastAdblockRefresh = [DateTime]::UtcNow
    try { Refresh-Adblock } catch {}
    try { Update-DomainFromTelegram } catch {}
  }

  try {
    $rawPath = $ctx.Request.Url.AbsolutePath

    # ---- Stato adblock ----
    if ($rawPath -eq "/adblock/status") {
      $res.ContentType = "application/json; charset=utf-8"
      $json = Get-AdblockStatus
      $bytes = [Text.Encoding]::UTF8.GetBytes($json)
      $res.ContentLength64 = $bytes.Length
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
      $res.Close()
      continue
    }

    # ---- Dominio corrente (auto-check Telegram + verifica API) ----
    if ($rawPath -eq "/domain") {
      try { Update-DomainFromTelegram } catch {}
      $latest = Get-TelegramDomain
      $verified = Resolve-WorkingDomain
      $version = $null
      $statePath = Join-Path (Split-Path $PSScriptRoot -Parent) ".moviex-version"
      if (Test-Path $statePath) {
        try { $version = ((Get-Content $statePath -Raw) | ConvertFrom-Json).version } catch { $version = $null }
      }
      $o = [ordered]@{ current = $currentDomain; upstream = $currentUpstream; latest = $latest; verified = $verified; ok = ($null -ne $verified); version = $version }
      $json = $o | ConvertTo-Json -Compress
      $res.ContentType = "application/json; charset=utf-8"
      $bytes = [Text.Encoding]::UTF8.GetBytes($json)
      $res.ContentLength64 = $bytes.Length
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
      $res.Close()
      continue
    }

    # ---- Risoluzione in blocco (?ids=id:slug,id:slug) ----
    if ($rawPath -eq "/quality") {
      $ids = $ctx.Request.QueryString["ids"]
      $result = @{}
      if ($ids) {
        foreach ($pair in ($ids -split ",")) {
          $pair = $pair.Trim()
          if (-not $pair) { continue }
          $parts = $pair -split ":", 2
          $tid = $parts[0]
          $tslug = if ($parts.Count -gt 1) { $parts[1] } else { "" }
          $q = $null
          if ($tid -and $tslug) {
            $j = Get-TitleDetail -id $tid -slug $tslug
            if ($j) { $o = $j | ConvertFrom-Json; $q = $o.quality }
          }
          $result[$tid] = $q
        }
      }
      $json = $result | ConvertTo-Json -Compress
      $res.ContentType = "application/json; charset=utf-8"
      $bytes = [Text.Encoding]::UTF8.GetBytes($json)
      $res.ContentLength64 = $bytes.Length
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
      $res.Close()
      continue
    }

    # ---- Apri player in finestra kiosk (senza UI del browser) ----
    if ($rawPath -eq "/play") {
      $did = $ctx.Request.QueryString["id"]
      $dslug = $ctx.Request.QueryString["slug"]
      if ($did -and $dslug) {
        $url = "$currentUpstream/titles/$did-$dslug-streaming/watching"
        # Risolve il browser via registro (Brave/Chrome/Edge), poi percorsi comuni.
        $browser = Get-BrowserAppPath
        if (-not $browser) {
          $browser = @(
            "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
            "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe",
            "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
            "$env:ProgramFiles\BraveSoftware\Brave-Origin\Application\brave.exe",
            "${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe",
            "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe",
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
          ) | Where-Object { Test-Path $_ } | Select-Object -First 1
        }
        $launched = $false
        if ($browser) {
          try { Start-Process -FilePath $browser -ArgumentList @("--app=$url") ; $launched = $true } catch {}
        }
        if (-not $launched) { Start-Process $url }
        $json = '{"ok":true}'
        $res.ContentType = "application/json; charset=utf-8"
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $res.ContentLength64 = $bytes.Length
        $res.OutputStream.Write($bytes, 0, $bytes.Length)
        $res.Close()
        continue
      }
      $res.StatusCode = 400
      $res.Close()
      continue
    }

    # ---- Dettagli titolo (trama + cast) ----
    if ($rawPath -eq "/detail") {
      $did = $ctx.Request.QueryString["id"]
      $dslug = $ctx.Request.QueryString["slug"]
      if ($did -and $dslug) {
        $json = Get-TitleDetail -id $did -slug $dslug
        if ($null -ne $json) {
          $res.ContentType = "application/json; charset=utf-8"
          $bytes = [Text.Encoding]::UTF8.GetBytes($json)
          $res.ContentLength64 = $bytes.Length
          $res.OutputStream.Write($bytes, 0, $bytes.Length)
          $res.Close()
          continue
        }
      }
      $res.StatusCode = 404
      $res.Close()
      continue
    }

    # ---- Proxy API (con blocco ads) ----
    if ($rawPath -match "^/api/") {
      $target = $currentUpstream.TrimEnd("/") + $rawPath
      if ($ctx.Request.Url.Query) { $target += $ctx.Request.Url.Query }
      $targetHost = ([System.Uri]$target).Host
      if (Test-AdblockHost -Hostname $targetHost) {
        $res.StatusCode = 204
        $res.Close()
        continue
      }
      Send-Proxy $ctx $target
      continue
    }

    # ---- File statici ----
    $rel = [Uri]::UnescapeDataString($rawPath.TrimStart("/"))
    if ($rel -eq "") { $rel = "index.html" }
    $path = [IO.Path]::GetFullPath((Join-Path $root $rel))
    if (-not $path.StartsWith($root) -or -not (Test-Path $path -PathType Leaf)) {
      $res.StatusCode = 404
    } else {
      $ext = [IO.Path]::GetExtension($path).ToLower()
      $res.ContentType = if ($types.ContainsKey($ext)) { $types[$ext] } else { "application/octet-stream" }
      $res.Headers.Add("Accept-Ranges", "bytes")
      $len = (Get-Item $path).Length
      $start = 0; $end = $len - 1
      $range = $ctx.Request.Headers["Range"]
      if ($range -match "bytes=(\d*)-(\d*)") {
        if ($Matches[1] -ne "") { $start = [long]$Matches[1] }
        if ($Matches[2] -ne "") { $end = [long]$Matches[2] }
        $res.StatusCode = 206
        $res.Headers.Add("Content-Range", "bytes $start-$end/$len")
      }
      $count = $end - $start + 1
      $res.ContentLength64 = $count
      $fs = [IO.File]::OpenRead($path)
      try {
        $fs.Seek($start, "Begin") | Out-Null
        $buf = New-Object byte[] 65536
        while ($count -gt 0) {
          $n = $fs.Read($buf, 0, [Math]::Min($buf.Length, $count))
          if ($n -le 0) { break }
          $res.OutputStream.Write($buf, 0, $n)
          $count -= $n
        }
      } finally { $fs.Dispose() }
    }
  } catch { } finally { try { $res.Close() } catch { } }
}
