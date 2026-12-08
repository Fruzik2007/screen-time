# PC Time Tracker — фоновый сборщик.
# Каждые 5 секунд смотрит, какое окно активно, и пишет отрезки времени в data\ГГГГ-ММ.js
# Если ты не трогаешь мышь/клавиатуру дольше IDLE_SEC, время не считается.

$ErrorActionPreference = 'SilentlyContinue'
$TICK_SEC = 5      # как часто проверять активное окно
$IDLE_SEC = 300    # через сколько секунд бездействия считать, что тебя нет за ПК
$MAX_SEG  = 60     # максимальная длина одного отрезка (чтобы данные писались хотя бы раз в минуту)

$root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$dataDir = Join-Path $root 'data'
New-Item -ItemType Directory -Force $dataDir | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding $false

# Только один экземпляр трекера
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PCTimeTracker_Mutex', [ref]$created)
if (-not $created) { exit }

Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class TTW {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [StructLayout(LayoutKind.Sequential)] struct LII { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LII p);
  public static double IdleSec() {
    LII l = new LII(); l.cbSize = (uint)Marshal.SizeOf(l);
    if (!GetLastInputInfo(ref l)) return 0;
    return ((uint)Environment.TickCount - l.dwTime) / 1000.0;
  }
  public static string Title(IntPtr h) { var sb = new StringBuilder(512); GetWindowText(h, sb, 512); return sb.ToString(); }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SHDefExtractIcon(string f, int idx, uint flags, out IntPtr large, out IntPtr small, uint size);
  [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
}
"@

function Esc([string]$s) { ConvertTo-Json -InputObject $s -Compress }

Add-Type -AssemblyName System.Drawing
$iconDir = Join-Path $dataDir 'icons'
New-Item -ItemType Directory -Force $iconDir | Out-Null

function Write-Index {
  $m = Get-ChildItem $dataDir -Filter '????-??.js' | Sort-Object Name | ForEach-Object { '"' + $_.BaseName + '"' }
  $i = Get-ChildItem $iconDir -Filter '*.js' | ForEach-Object { Esc $_.BaseName }
  [IO.File]::WriteAllText((Join-Path $dataDir 'index.js'), 'M([' + ($m -join ',') + ']);IC([' + ($i -join ',') + ']);', $utf8)
}

# Достаёт настоящую иконку программы из её .exe (64x64) и сохраняет в data\icons
function Save-Icon([string]$proc, [string]$path) {
  if (-not $path -or $proc -like 'uwp:*') { return }
  $f = Join-Path $iconDir ($proc + '.js')
  if (Test-Path $f) { return }
  try {
    $large = [IntPtr]::Zero; $small = [IntPtr]::Zero
    $bmp = $null
    if ([TTW]::SHDefExtractIcon($path, 0, 0, [ref]$large, [ref]$small, (64 -bor (16 -shl 16))) -eq 0 -and $large -ne [IntPtr]::Zero) {
      $bmp = [System.Drawing.Icon]::FromHandle($large).ToBitmap()
    } else {
      $bmp = [System.Drawing.Icon]::ExtractAssociatedIcon($path).ToBitmap()
    }
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    [IO.File]::WriteAllText($f, ('I({0},"data:image/png;base64,{1}");' -f (Esc $proc), [Convert]::ToBase64String($ms.ToArray())), $utf8)
    if ($large -ne [IntPtr]::Zero) { [void][TTW]::DestroyIcon($large) }
    if ($small -ne [IntPtr]::Zero) { [void][TTW]::DestroyIcon($small) }
    Write-Index
  } catch {}
}

function Write-Line([string]$line) {
  $file = Join-Path $dataDir ((Get-Date).ToString('yyyy-MM') + '.js')
  $isNew = -not (Test-Path $file)
  [IO.File]::AppendAllText($file, $line + "`n", $utf8)
  if ($isNew) { Write-Index }
}

$names = @{}
$cur = $null

function Flush {
  if (-not $script:cur) { return }
  $c = $script:cur
  $dur = [int]($c.last - $c.start + $TICK_SEC)
  Write-Line ('R({0},{1},{2},{3});' -f $c.start, $dur, (Esc $c.proc), (Esc $c.title))
  $script:cur = $null
}

Write-Index

# раз в 15 минут — отправка статистики на сайт (если сайт настроен через setup-web.ps1)
$PUBLISH_SEC = 15 * 60
$nextPublish = 0
$publisher = Join-Path $root 'publish.ps1'

while ($true) {
  $now  = [DateTimeOffset]::Now.ToUnixTimeSeconds()
  if ($now -ge $nextPublish) {
    $nextPublish = $now + $PUBLISH_SEC
    if ((Test-Path (Join-Path $root 'publish.cred')) -and (Test-Path $publisher)) {
      Flush
      Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $publisher + '"')
    }
  }
  $proc = $null
  $title = ''

  if ([TTW]::IdleSec() -lt $IDLE_SEC) {
    $h = [TTW]::GetForegroundWindow()
    $wpid = [uint32]0
    [void][TTW]::GetWindowThreadProcessId($h, [ref]$wpid)
    $p = Get-Process -Id $wpid
    if ($p) {
      $proc  = $p.ProcessName
      $title = [TTW]::Title($h)
      if ($proc -eq 'ApplicationFrameHost' -and $title) { $proc = 'uwp:' + $title }  # приложения из Microsoft Store
      if ($proc -in @('LockApp', 'Idle')) { $proc = $null }
      elseif (-not $names.ContainsKey($proc)) {
        $desc = $p.MainModule.FileVersionInfo.FileDescription
        if (-not $desc) { $desc = $proc }
        $names[$proc] = $desc
        $path = $p.Path
        # игры из Steam / Epic / Riot и т.п. помечаем как игры
        $isGame = [int]($path -match '(?i)steamapps\\common|Epic Games|Riot Games|GOG Galaxy\\Games|\\Games\\')
        Write-Line ('N({0},{1},{2});' -f (Esc $proc), (Esc $desc), $isGame)
        Save-Icon $proc $path
      }
    }
  }

  if ($cur -and ($proc -ne $cur.proc -or $title -ne $cur.title -or
                 ($now - $cur.start) -ge $MAX_SEG -or ($now - $cur.last) -gt 3 * $TICK_SEC)) {
    Flush
  }
  if ($proc) {
    if (-not $cur) { $cur = @{ proc = $proc; title = $title; start = $now; last = $now } }
    else { $cur.last = $now }
  }

  Start-Sleep -Seconds $TICK_SEC
}
