# Настройка сайта: пароль шифрования, режим доступа и первая публикация.
# Пароль хранится только на этом ПК, защищённый Windows (DPAPI) — прочитать его можно только под твоей учётной записью.
$root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgFile = Join-Path $root 'publish.json'
if (-not (Test-Path $cfgFile)) { Write-Host 'Не найден publish.json — сначала нужно создать репозиторий.' -ForegroundColor Red; exit 1 }
$cfg = Get-Content $cfgFile -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-Plain($s) { [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)) }

Write-Host ''
Write-Host '=== Сайт «Экранное время» ===' -ForegroundColor Cyan
Write-Host 'Кто должен видеть статистику?'
Write-Host '  1 — все по ссылке видят игры и время, а заголовки окон (сайты, чаты, файлы) зашифрованы паролем'
Write-Host '  2 — всё зашифровано: без пароля сайт не покажет ничего'
$m = Read-Host 'Выбери 1 или 2 [1]'
$cfg.mode = if ($m -eq '2') { 'private' } else { 'public' }

Write-Host ''
Write-Host 'Придумай пароль для шифрования (минимум 8 символов). Его нельзя восстановить — запомни!'
while ($true) {
  $p1 = Read-Host 'Пароль' -AsSecureString
  $p2 = Read-Host 'Ещё раз' -AsSecureString
  $a = Get-Plain $p1; $b = Get-Plain $p2
  if ($a.Length -lt 8) { Write-Host 'Слишком короткий.' -ForegroundColor Yellow; continue }
  if ($a -ne $b) { Write-Host 'Пароли не совпадают.' -ForegroundColor Yellow; continue }
  break
}
$p1 | ConvertFrom-SecureString | Set-Content (Join-Path $root 'publish.cred')
$cfg | ConvertTo-Json | Set-Content $cfgFile -Encoding UTF8

Write-Host ''
Write-Host 'Публикую статистику...' -ForegroundColor Cyan
& (Join-Path $root 'publish.ps1')
Get-Content (Join-Path $root 'publish.log') -Tail 1 -Encoding UTF8
$owner, $name = $cfg.repo -split '/'
Write-Host ''
Write-Host ("Сайт: https://{0}.github.io/{1}/  (после первой публикации GitHub собирает его 1–2 минуты)" -f $owner.ToLower(), $name) -ForegroundColor Green
Write-Host 'Дальше трекер сам обновляет сайт каждые 15 минут, пока ПК включён. Когда ПК выключен — сайт работает и показывает последние данные.'
