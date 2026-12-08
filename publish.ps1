# Публикация статистики на сайт (GitHub Pages, ветка gh-pages).
# 1. Собирает данные из data\*.js, склеивает отрезки, убирает скрытые программы.
# 2. Заголовки окон (сайты, чаты, файлы) НИКОГДА не уходят открытым текстом — только зашифрованными.
#    В режиме "private" шифруется вообще всё, и без пароля сайт ничего не покажет.
#    Шифрование: PBKDF2-SHA256 (210 000 итераций) -> AES-256-CBC + HMAC-SHA256.
# 3. Кладёт сайт в ветку gh-pages одним коммитом без истории (старые данные не копятся в репозитории).
param([switch]$NoPush)

$ErrorActionPreference = 'Continue'
$root     = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgFile  = Join-Path $root 'publish.json'
$credFile = Join-Path $root 'publish.cred'
$dataDir  = Join-Path $root 'data'
$logFile  = Join-Path $root 'publish.log'
$utf8     = New-Object System.Text.UTF8Encoding $false
function Log([string]$m) { [IO.File]::AppendAllText($logFile, (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m + "`n", $utf8) }

trap { Log ('ошибка: ' + $_); exit 1 }

if (-not (Test-Path $cfgFile) -or -not (Test-Path $credFile)) { Log 'нет publish.json или publish.cred — запусти setup-web.ps1'; exit 1 }
$created = $false
$mx = New-Object System.Threading.Mutex($true, 'Local\PCTimeTracker_Publish', [ref]$created)
if (-not $created) { exit 0 }

$cfg  = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json
# соль постоянная (она не секрет): тогда ключ в браузере остаётся тем же между обновлениями
# и «Запомнить это устройство» работает — пароль вводится один раз
if (-not $cfg.salt) {
  $nb = New-Object byte[] 16; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($nb)
  $cfg | Add-Member -NotePropertyName salt -NotePropertyValue ([Convert]::ToBase64String($nb)) -Force
  $cfg | ConvertTo-Json | Set-Content $cfgFile -Encoding UTF8
}
$SALT = [Convert]::FromBase64String($cfg.salt)
$hide = @($cfg.hide)
$sec  = Get-Content $credFile | ConvertTo-SecureString
$pass = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))

Add-Type -AssemblyName System.Web.Extensions
$js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$js.MaxJsonLength = [int]::MaxValue

# свой JSON-писатель: стандартный сериализатор спотыкается об обёртки PowerShell
function J($o) {
  if ($null -eq $o) { return 'null' }
  if ($o -is [System.Management.Automation.PSObject]) { $o = $o.psobject.BaseObject }
  if ($o -is [string]) { return $js.Serialize($o) }
  if ($o -is [bool]) { if ($o) { return 'true' } else { return 'false' } }
  if ($o -is [ValueType]) { return [string]$o }
  if ($o -is [Collections.IDictionary]) {
    $parts = foreach ($k in $o.Keys) { $js.Serialize([string]$k) + ':' + (J $o[$k]) }
    return '{' + ($parts -join ',') + '}'
  }
  if ($o -is [Collections.IEnumerable]) { $parts = foreach ($x in $o) { J $x }; return '[' + ($parts -join ',') + ']' }
  return $js.Serialize([string]$o)
}

function New-Dict { New-Object 'System.Collections.Generic.Dictionary[string,object]' }

function Protect-Text([string]$plain) {
  $rng  = [Security.Cryptography.RandomNumberGenerator]::Create()
  $salt = $SALT
  $iv   = New-Object byte[] 16; $rng.GetBytes($iv)
  $it   = 210000
  $kdf  = [Security.Cryptography.Rfc2898DeriveBytes]::new([Text.Encoding]::UTF8.GetBytes($pass), $salt, $it, [Security.Cryptography.HashAlgorithmName]::SHA256)
  $key  = $kdf.GetBytes(64)
  $aes  = [Security.Cryptography.Aes]::Create()
  $aes.Mode = 'CBC'; $aes.Padding = 'PKCS7'
  $aes.Key = [byte[]]$key[0..31]; $aes.IV = $iv
  $pb = [Text.Encoding]::UTF8.GetBytes($plain)
  $ct = $aes.CreateEncryptor().TransformFinalBlock($pb, 0, $pb.Length)
  $ms = New-Object IO.MemoryStream; $ms.Write($iv, 0, 16); $ms.Write($ct, 0, $ct.Length)
  $mac = ([Security.Cryptography.HMACSHA256]::new([byte[]]$key[32..63])).ComputeHash($ms.ToArray())
  $d = New-Dict
  $d['it'] = $it; $d['salt'] = [Convert]::ToBase64String($salt); $d['iv'] = [Convert]::ToBase64String($iv)
  $d['ct'] = [Convert]::ToBase64String($ct); $d['mac'] = [Convert]::ToBase64String($mac)
  return $d
}

# ---------- читаем сырые данные ----------
$sb = New-Object Text.StringBuilder
foreach ($f in Get-ChildItem $dataDir -Filter '????-??.js' | Sort-Object Name) {
  foreach ($m in [regex]::Matches([IO.File]::ReadAllText($f.FullName), '(?m)^([RNV])\((.*)\);\r?$')) {
    [void]$sb.Append('["').Append($m.Groups[1].Value).Append('",').Append($m.Groups[2].Value).Append('],')
  }
}
$rows = $js.DeserializeObject('[' + $sb.ToString().TrimEnd(',') + ']')

$names = New-Dict; $games = New-Dict
$apps = New-Object 'System.Collections.Generic.List[string]'; $appIdx = @{}
$segs = New-Object 'System.Collections.Generic.List[object]'
$voice = New-Object 'System.Collections.Generic.List[object]'
$titles = @{}
$browsers = 'chrome', 'msedge', 'firefox', 'opera', 'browser'
$reGame = '(?i)rust ?labs|rustmaps|battlemetrics|steam|twitch.*rust'
$reSoc  = '(?i)youtube|twitch|netflix|кинопоиск|reddit|tiktok|вконтакте|vk\.com|аниме|music|музык|spotify'
$last = $null

foreach ($r in $rows) {
  if ($r[0] -eq 'N') { $names[[string]$r[1]] = [string]$r[2]; if ($r.Count -gt 3 -and $r[3]) { $games[[string]$r[1]] = 1 }; continue }
  $s = [long]$r[1]; $d = [int]$r[2]; $p = [string]$r[3]; $t = [string]$r[4]
  if ($hide -contains $p) { continue }
  if (-not $appIdx.ContainsKey($p)) { $appIdx[$p] = $apps.Count; $apps.Add($p) }
  if ($r[0] -eq 'V') { $voice.Add([object[]]@($s, $d, $appIdx[$p])); continue }
  $h = ''
  if ($browsers -contains $p) { if ($t -match $reGame) { $h = 'g' } elseif ($t -match $reSoc) { $h = 's' } else { $h = 'w' } }
  $ai = $appIdx[$p]
  if ($last -and $last[2] -eq $ai -and $last[3] -eq $h -and ($s - ($last[0] + $last[1])) -le 30 -and $s -ge $last[0]) {
    $last[1] = [int]([Math]::Max($last[1], $s + $d - $last[0]))
  } else {
    $last = [object[]]@($s, $d, $ai, $h); $segs.Add($last)
  }
  if ($t) {
    $day = [DateTimeOffset]::FromUnixTimeSeconds($s - 18000).ToLocalTime().ToString('yyyy-MM-dd')
    if (-not $titles.ContainsKey($day)) { $titles[$day] = @{} }
    $dd = $titles[$day]
    if (-not $dd.ContainsKey($p)) { $dd[$p] = @{} }
    $dd[$p][$t] = [int]$dd[$p][$t] + $d
  }
}

# заголовки: по дням, по программам, топ-15
$tOut = New-Dict
foreach ($day in $titles.Keys) {
  $dOut = New-Dict
  foreach ($p in $titles[$day].Keys) {
    $lst = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in ($titles[$day][$p].GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 15)) {
      $lst.Add([object[]]@([string]$e.Key, [int]$e.Value))
    }
    $dOut[$p] = $lst.ToArray()
  }
  $tOut[$day] = $dOut
}

$icons = New-Dict
foreach ($f in Get-ChildItem (Join-Path $dataDir 'icons') -Filter '*.js' -ErrorAction SilentlyContinue) {
  if ($appIdx.ContainsKey($f.BaseName)) {
    $m = [regex]::Match([IO.File]::ReadAllText($f.FullName), '"(data:image/png;base64,[^"]+)"')
    if ($m.Success) { $icons[$f.BaseName] = $m.Groups[1].Value }
  }
}
$usedNames = New-Dict; foreach ($p in $apps) { if ($names.ContainsKey($p)) { $usedNames[$p] = $names[$p] } }
$usedGames = New-Dict; foreach ($p in $apps) { if ($games.ContainsKey($p)) { $usedGames[$p] = 1 } }

$body = New-Dict
$body['apps'] = $apps.ToArray(); $body['names'] = $usedNames; $body['games'] = $usedGames
$body['icons'] = $icons; $body['segs'] = $segs.ToArray(); $body['voice'] = $voice.ToArray()

$out = New-Dict
$out['v'] = 1
$out['updated'] = [DateTimeOffset]::Now.ToUnixTimeSeconds()
$out['tz'] = [int][TimeZoneInfo]::Local.GetUtcOffset((Get-Date)).TotalMinutes
if ($cfg.mode -eq 'private') {
  $out['mode'] = 'private'
  $body['titles'] = $tOut
  $out['enc'] = Protect-Text (J $body)
} else {
  $out['mode'] = 'public'
  foreach ($k in $body.Keys) { $out[$k] = $body[$k] }
  $priv = New-Dict; $priv['titles'] = $tOut
  $out['priv'] = Protect-Text (J $priv)
}

# ---------- собираем сайт ----------
$site = Join-Path $root 'site-out'
New-Item -ItemType Directory -Force $site | Out-Null
Get-ChildItem $site -Force | Remove-Item -Recurse -Force   # и старый .git тоже: каждый раз коммит с нуля
Copy-Item (Join-Path $root 'dashboard.html') (Join-Path $site 'index.html')
# иконки, манифест и офлайн-режим — чтобы сайт ставился на телефон как приложение
$web = Join-Path $root 'web'
if (Test-Path $web) { Copy-Item (Join-Path $web '*') $site -Force }
[IO.File]::WriteAllText((Join-Path $site 'stats.json'), (J $out), $utf8)
[IO.File]::WriteAllText((Join-Path $site '.nojekyll'), '', $utf8)
[IO.File]::WriteAllText((Join-Path $site 'robots.txt'), "User-agent: *`nDisallow: /`n", $utf8)

if ($NoPush) { Log ('собрано без отправки: ' + $segs.Count + ' отрезков'); exit 0 }

# ---------- отправляем: один коммит без истории, время в UTC, без имени и почты ----------
Push-Location $site
try {
  $env:GIT_AUTHOR_DATE = $env:GIT_COMMITTER_DATE = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss+0000')
  git init -q -b gh-pages 2>&1 | Out-Null
  git add -A 2>&1 | Out-Null
  git -c user.name='stats' -c user.email='stats@users.noreply.github.com' commit -q -m 'update stats' 2>&1 | Out-Null
  $res = git push -q -f ('https://github.com/' + $cfg.repo + '.git') gh-pages 2>&1
  if ($LASTEXITCODE -eq 0) { Log ('опубликовано: ' + $segs.Count + ' отрезков') } else { Log ('ошибка push: ' + ($res -join ' ')) }
} finally { Pop-Location }
